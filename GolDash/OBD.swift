import Foundation
import CoreBluetooth
import UIKit

/// Comunicação com adaptador ELM327 via Bluetooth LE.
@MainActor
final class OBD: NSObject, ObservableObject {
    // Estado
    @Published var devices: [CBPeripheral] = []
    @Published var status = "Iniciando Bluetooth…"
    @Published var connected = false
    @Published var scanning = false
    @Published var dtcText = ""
    @Published var log: [String] = []

    // Leituras
    @Published var rpm: Double?
    @Published var speed: Double?
    @Published var temp: Double?
    @Published var load: Double?
    @Published var tps: Double?
    @Published var volt: Double?
    @Published var iat: Double?
    @Published var map: Double?

    // Ajustes
    @Published var fuel: String = UserDefaults.standard.string(forKey: "fuel") ?? "gas" {
        didSet { UserDefaults.standard.set(fuel, forKey: "fuel") }
    }
    let displacement = 1.0   // Gol G5 1.0 (troque para 1.6 se for o caso)
    let tempLimit = 105.0

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var tx: CBCharacteristic?
    private var rx: CBCharacteristic?
    private var buf = ""
    private var pending: CheckedContinuation<String, Never>?
    private var pendingID = 0
    private var pollTask: Task<Void, Never>?
    private var unsupported = Set<String>()
    private var sessionStarted = false

    private static let ignoredServices: Set<String> = ["1800", "1801", "180A", "180F"]

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func addLog(_ s: String) {
        log.append(s)
        if log.count > 150 { log.removeFirst() }
    }

    // MARK: - Conexão

    func startScan() {
        guard central.state == .poweredOn else { status = "Bluetooth desligado ou sem permissão"; return }
        devices = []
        scanning = true
        central.scanForPeripherals(withServices: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            MainActor.assumeIsolated { self?.stopScan() }
        }
    }

    func stopScan() {
        central.stopScan()
        scanning = false
    }

    func connect(_ p: CBPeripheral) {
        stopScan()
        peripheral = p
        p.delegate = self
        status = "Conectando em \(p.name ?? "adaptador")…"
        central.connect(p)
    }

    func disconnect() {
        if let p = peripheral { central.cancelPeripheralConnection(p) }
    }

    private func cleanup(_ msg: String) {
        pollTask?.cancel(); pollTask = nil
        if let c = pending { pending = nil; c.resume(returning: "") }
        connected = false; sessionStarted = false
        tx = nil; rx = nil; buf = ""
        status = msg
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: - Comandos

    func send(_ cmd: String, timeout: Double = 3) async -> String {
        guard let p = peripheral, let tx else { return "" }
        return await withCheckedContinuation { cont in
            pendingID += 1
            let id = pendingID
            pending = cont
            buf = ""
            let type: CBCharacteristicWriteType = tx.properties.contains(.write) ? .withResponse : .withoutResponse
            p.writeValue(Data((cmd + "\r").utf8), for: tx, type: type)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.pendingID == id, let c = self.pending else { return }
                    self.pending = nil
                    self.buf = ""
                    c.resume(returning: "TIMEOUT")
                }
            }
        }
    }

    private func startSession() {
        guard !sessionStarted else { return }
        sessionStarted = true
        connected = true
        UIApplication.shared.isIdleTimerDisabled = true
        pollTask = Task { [weak self] in
            guard let self else { return }
            await self.initElm()
            await self.loop()
        }
    }

    private func initElm() async {
        status = "Inicializando ELM327…"
        for c in ["ATZ", "ATE0", "ATL0", "ATS0", "ATH0", "ATAT1", "ATSP0"] {
            let r = await send(c, timeout: 4)
            addLog("\(c) → \(r)")
        }
        status = "Procurando protocolo (ignição ligada)…"
        let r = await send("0100", timeout: 15)
        addLog("0100 → \(r)")
        let p = await send("ATDPN")
        addLog("Protocolo: \(p)")
        status = r.replacingOccurrences(of: " ", with: "").contains("4100")
            ? "Conectado ✓" : "Carro não respondeu. Ignição ligada?"
    }

    private typealias PID = (cmd: String, field: ReferenceWritableKeyPath<OBD, Double?>, bytes: Int, f: ([Int]) -> Double)
    private let pids: [PID] = [
        ("010C", \.rpm, 2, { Double($0[0] * 256 + $0[1]) / 4 }),
        ("010D", \.speed, 1, { Double($0[0]) }),
        ("010B", \.map, 1, { Double($0[0]) }),
        ("0104", \.load, 1, { Double($0[0]) * 100 / 255 }),
        ("0111", \.tps, 1, { Double($0[0]) * 100 / 255 }),
        ("010C", \.rpm, 2, { Double($0[0] * 256 + $0[1]) / 4 }),
        ("010D", \.speed, 1, { Double($0[0]) }),
        ("0105", \.temp, 1, { Double($0[0]) - 40 }),
        ("010F", \.iat, 1, { Double($0[0]) - 40 }),
    ]

    private func loop() async {
        var cycle = 0
        while connected && !Task.isCancelled {
            for pid in pids {
                if !connected || Task.isCancelled { return }
                if unsupported.contains(pid.cmd) { continue }
                let r = await send(pid.cmd)
                if let b = Self.parse(r, cmd: pid.cmd), b.count >= pid.bytes {
                    self[keyPath: pid.field] = pid.f(b)
                } else if r.contains("NO DATA") || r.contains("?") {
                    unsupported.insert(pid.cmd)
                    addLog("\(pid.cmd) não suportado")
                }
            }
            if cycle % 5 == 0 {
                let v = await send("ATRV")
                let num = v.filter { "0123456789.".contains($0) }
                if let d = Double(num) { volt = d }
            }
            cycle += 1
        }
    }

    static func parse(_ resp: String, cmd: String) -> [Int]? {
        let key = "4" + cmd.dropFirst()
        for line in resp.uppercased().components(separatedBy: CharacterSet.newlines) {
            let clean = line.filter { "0123456789ABCDEF".contains($0) }
            guard let range = clean.range(of: key) else { continue }
            let hex = Array(clean[range.upperBound...])
            var out: [Int] = []
            var i = 0
            while i + 1 < hex.count {
                if let v = Int(String(hex[i...i+1]), radix: 16) { out.append(v) }
                i += 2
            }
            return out
        }
        return nil
    }

    // MARK: - Falhas

    static func decodeDTC(_ h: String) -> String {
        let chars = Array(h)
        let first = Int(String(chars[0]), radix: 16) ?? 0
        let letter = ["P", "C", "B", "U"][first >> 2]
        return letter + String(first & 3) + String(chars[1...])
    }

    func readDTC() async {
        guard connected else { dtcText = "Conecte o adaptador primeiro."; return }
        dtcText = "Lendo…"
        let r = await send("03", timeout: 8)
        addLog("03 → \(r)")
        var hex = ""
        for var line in r.uppercased().components(separatedBy: CharacterSet.newlines) {
            if let colon = line.firstIndex(of: ":") { line = String(line[line.index(after: colon)...]) }
            line = line.filter { "0123456789ABCDEF".contains($0) }
            if let rg = line.range(of: "43") { line = String(line[rg.upperBound...]) }
            hex += line
        }
        if hex.count % 4 == 2 { hex = String(hex.dropFirst(2)) } // CAN: primeiro byte = quantidade
        var codes: [String] = []
        let arr = Array(hex)
        var i = 0
        while i + 3 < arr.count {
            let c = String(arr[i...i+3])
            if c != "0000" { codes.append(Self.decodeDTC(c)) }
            i += 4
        }
        dtcText = codes.isEmpty ? "Nenhuma falha registrada ✓"
            : "Falhas: " + codes.joined(separator: ", ") + "\nPesquise \"\(codes[0]) gol g5\" para ver o significado."
    }

    func clearDTC() async {
        guard connected else { dtcText = "Conecte o adaptador primeiro."; return }
        let r = await send("04", timeout: 8)
        addLog("04 → \(r)")
        dtcText = r.contains("44") ? "Falhas apagadas ✓" : "Resposta: \(r)"
    }

    // MARK: - Consumo estimado (speed-density)

    var kml: Double? {
        guard let map, let rpm, let iat, let speed, rpm > 300 else { return nil }
        if let tps, tps < 3, rpm > 1300, speed > 10 { return 99 } // freio-motor: corte de injeção
        guard speed >= 3 else { return nil }
        let ve = 0.85
        let volPerSec = displacement / 1000 * rpm / 120 * ve
        let airKgS = map * 1000 * volPerSec / (287.05 * (iat + 273.15))
        let (afr, dens): (Double, Double) = fuel == "eth" ? (9.0, 0.789) : fuel == "mix" ? (11.0, 0.767) : (13.2, 0.745)
        let lph = airKgS / afr / dens * 3600
        return min(speed / lph, 99)
    }
}

// MARK: - Delegates Bluetooth

extension OBD: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ c: CBCentralManager) {
        let on = c.state == .poweredOn
        MainActor.assumeIsolated {
            self.status = on ? "Pronto. Toque em Conectar." : "Bluetooth indisponível"
        }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        MainActor.assumeIsolated {
            guard p.name != nil, !self.devices.contains(where: { $0.identifier == p.identifier }) else { return }
            self.devices.append(p)
        }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        MainActor.assumeIsolated {
            self.status = "Procurando serviço OBD…"
            p.discoverServices(nil)
        }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { self.cleanup("Falha ao conectar") }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { self.cleanup("Adaptador desconectado") }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            for s in p.services ?? [] where !Self.ignoredServices.contains(s.uuid.uuidString) {
                p.discoverCharacteristics(nil, for: s)
            }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard self.rx == nil || self.tx == nil else { return }
            var r: CBCharacteristic?, t: CBCharacteristic?
            for c in s.characteristics ?? [] {
                if r == nil, c.properties.contains(.notify) || c.properties.contains(.indicate) { r = c }
                if t == nil, c.properties.contains(.write) || c.properties.contains(.writeWithoutResponse) { t = c }
            }
            guard let r, let t else { return }
            self.rx = r; self.tx = t
            self.addLog("Serviço OBD: \(s.uuid.uuidString)")
            p.setNotifyValue(true, for: r)
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            if c.isNotifying { self.startSession() }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        let text = c.value.flatMap { String(data: $0, encoding: .ascii) } ?? ""
        MainActor.assumeIsolated {
            self.buf += text
            guard self.buf.contains(">"), let cont = self.pending else { return }
            let resp = self.buf.components(separatedBy: ">")[0]
                .replacingOccurrences(of: "\r", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            self.buf = ""
            self.pending = nil
            cont.resume(returning: resp)
        }
    }
}
