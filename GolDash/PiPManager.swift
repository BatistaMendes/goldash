import AVKit
import UIKit
import SwiftUI

/// Desenha os dados do carro como um "vídeo" e mostra numa janela
/// Picture-in-Picture, que fica por cima de outros apps (ex.: Google Maps).
@MainActor
final class PiPManager: NSObject, ObservableObject {
    let displayLayer = AVSampleBufferDisplayLayer()
    @Published var isActive = false
    @Published var possible = false

    private var controller: AVPictureInPictureController?
    private var timer: Timer?
    private var observation: NSKeyValueObservation?
    private weak var obd: OBD?

    private let W = 600
    private let H = 200

    func setup(obd: OBD) {
        guard controller == nil else { return }
        self.obd = obd
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try? session.setActive(true)
        displayLayer.videoGravity = .resizeAspect

        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: displayLayer,
                                                                 playbackDelegate: self)
        let c = AVPictureInPictureController(contentSource: source)
        c.delegate = self
        c.canStartPictureInPictureAutomaticallyFromInline = true
        c.requiresLinearPlayback = true
        controller = c
        observation = c.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] ctl, _ in
            let v = ctl.isPictureInPicturePossible
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.possible = v } }
        }

        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pushFrame() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        pushFrame()
    }

    func toggle() {
        guard let c = controller else { return }
        if c.isPictureInPictureActive { c.stopPictureInPicture() } else { c.startPictureInPicture() }
    }

    // MARK: - Frames

    private func pushFrame() {
        guard let pb = makePixelBuffer() else { return }
        draw(into: pb)
        guard let sb = makeSampleBuffer(pb) else { return }
        if displayLayer.status == .failed { displayLayer.flush() }
        displayLayer.enqueue(sb)
    }

    private func makePixelBuffer() -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, W, H, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
        return pb
    }

    private func fmt(_ v: Double?, _ d: Int = 0) -> String {
        guard let v, v.isFinite else { return "--" }
        return String(format: "%.\(d)f", v)
    }

    private func draw(into pb: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: W, height: H,
                                  bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        ctx.translateBy(x: 0, y: CGFloat(H))
        ctx.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }

        UIColor(red: 0.04, green: 0.06, blue: 0.08, alpha: 1).setFill()
        UIRectFill(CGRect(x: 0, y: 0, width: W, height: H))

        let o = obd
        let temp = o?.temp
        let tempColor: UIColor = temp == nil ? .white
            : temp! >= (o?.tempLimit ?? 105) ? .systemRed
            : temp! < 70 ? .systemBlue : .systemGreen
        let rpm = o?.rpm ?? 0
        let rpmColor: UIColor = rpm > 5500 ? .systemRed : rpm > 4000 ? .systemOrange : .white
        let k = o?.kml
        let kmlText = k == nil ? "--" : k! >= 99 ? "∞" : String(format: "%.1f", k!)

        let cells: [(String, String, UIColor)] = [
            (fmt(o?.speed), "KM/H", .white),
            (fmt(o?.rpm), "RPM", rpmColor),
            (fmt(temp), "ÁGUA °C", tempColor),
            (kmlText, "KM/L", .white),
        ]
        let cw = CGFloat(W) / CGFloat(cells.count)
        for (i, c) in cells.enumerated() {
            let x = CGFloat(i) * cw
            drawCentered(c.0, in: CGRect(x: x, y: 22, width: cw, height: 70),
                         font: .monospacedDigitSystemFont(ofSize: 58, weight: .bold), color: c.2)
            drawCentered(c.1, in: CGRect(x: x, y: 96, width: cw, height: 26),
                         font: .systemFont(ofSize: 20, weight: .semibold), color: .lightGray)
        }

        let volt = o?.volt
        let line = "Carga \(fmt(o?.load))%   •   Borb. \(fmt(o?.tps))%   •   Bat. \(fmt(volt, 1))V"
        let voltWarn = (volt ?? 13) < 12
        drawCentered(line, in: CGRect(x: 0, y: 145, width: CGFloat(W), height: 34),
                     font: .monospacedDigitSystemFont(ofSize: 24, weight: .medium),
                     color: voltWarn ? .systemRed : UIColor(white: 0.85, alpha: 1))

        if !(o?.connected ?? false) {
            UIColor.systemOrange.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: W, height: 6))
        }
    }

    private func drawCentered(_ s: String, in r: CGRect, font: UIFont, color: UIColor) {
        let attr = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
        let size = attr.size()
        attr.draw(at: CGPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2))
    }

    private func makeSampleBuffer(_ pb: CVPixelBuffer) -> CMSampleBuffer? {
        var fmtDesc: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb,
                                                     formatDescriptionOut: &fmtDesc)
        guard let fmtDesc else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb,
                                                 formatDescription: fmtDesc, sampleTiming: &timing,
                                                 sampleBufferOut: &sb)
        if let sb, let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true),
           CFArrayGetCount(arr) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(arr, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sb
    }
}

extension PiPManager: AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) {}

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { false }

    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController,
                                                didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                                completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.isActive = true } }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.isActive = false } }
    }
}

/// Mostra a camada de vídeo dentro do app (prévia da janela flutuante).
struct PiPLayerView: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer

    final class Host: UIView {
        var hosted: CALayer?
        override func layoutSubviews() {
            super.layoutSubviews()
            hosted?.frame = bounds
        }
    }

    func makeUIView(context: Context) -> Host {
        let v = Host()
        v.hosted = layer
        v.layer.addSublayer(layer)
        v.backgroundColor = .black
        return v
    }

    func updateUIView(_ v: Host, context: Context) {}
}
