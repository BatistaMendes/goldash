import SwiftUI

@main
struct GolDashApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

struct ContentView: View {
    @StateObject private var obd = OBD()
    @StateObject private var pip = PiPManager()
    @State private var showDevices = false
    @State private var confirmClear = false

    private func fmt(_ v: Double?, _ d: Int = 0) -> String {
        guard let v, v.isFinite else { return "--" }
        return String(format: "%.\(d)f", v)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Text(obd.status)
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button(obd.connected ? "Desconectar" : "Conectar ao OBD2") {
                        if obd.connected { obd.disconnect() } else { obd.startScan(); showDevices = true }
                    }
                    .buttonStyle(.borderedProminent).frame(maxWidth: .infinity)

                    // Prévia da janela flutuante
                    PiPLayerView(layer: pip.displayLayer)
                        .aspectRatio(3, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 12))

                    Button(pip.isActive ? "Fechar janela flutuante" : "Abrir janela flutuante") { pip.toggle() }
                        .buttonStyle(.bordered).frame(maxWidth: .infinity)
                        .disabled(!pip.possible && !pip.isActive)

                    Text("Abra a janela flutuante e depois o Google Maps: ela fica por cima. Arraste para o canto que quiser, ou belisque para mudar o tamanho. Ao sair do app ela também abre sozinha.")
                        .font(.caption).foregroundStyle(.secondary)

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        card("Velocidade", fmt(obd.speed), "km/h")
                        card("Rotação", fmt(obd.rpm), "RPM")
                        card("Água", fmt(obd.temp), "°C",
                             color: (obd.temp ?? 0) >= obd.tempLimit ? .red : .primary)
                        card("Consumo*", obd.kml.map { $0 >= 99 ? "∞" : String(format: "%.1f", $0) } ?? "--", "km/L")
                        card("Carga", fmt(obd.load), "%")
                        card("Borboleta", fmt(obd.tps), "%")
                        card("Bateria", fmt(obd.volt, 1), "V", color: (obd.volt ?? 13) < 12 ? .red : .primary)
                        card("Ar admissão", fmt(obd.iat), "°C")
                    }

                    Picker("Combustível", selection: $obd.fuel) {
                        Text("Gasolina").tag("gas")
                        Text("Etanol").tag("eth")
                        Text("Mistura").tag("mix")
                    }
                    .pickerStyle(.segmented)

                    HStack {
                        Button("Ler falhas") { Task { await obd.readDTC() } }
                        Button("Apagar falhas", role: .destructive) { confirmClear = true }
                    }
                    .buttonStyle(.bordered)

                    if !obd.dtcText.isEmpty {
                        Text(obd.dtcText).font(.callout.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    DisclosureGroup("Log de comunicação") {
                        Text(obd.log.joined(separator: "\n"))
                            .font(.caption2.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }

                    Text("* Consumo estimado pela pressão do coletor. Use como referência.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                .padding()
            }
            .navigationTitle("GolDash")
            .sheet(isPresented: $showDevices) {
                NavigationStack {
                    List {
                        if obd.scanning { HStack { ProgressView(); Text("Procurando…") } }
                        ForEach(obd.devices, id: \.identifier) { p in
                            Button(p.name ?? "Sem nome") { obd.connect(p); showDevices = false }
                        }
                    }
                    .navigationTitle("Escolha o adaptador")
                    .toolbar { Button("Fechar") { obd.stopScan(); showDevices = false } }
                }
                .presentationDetents([.medium])
            }
            .confirmationDialog("Apagar falhas e a luz da injeção? Faça com o motor desligado e a ignição ligada.",
                                isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Apagar", role: .destructive) { Task { await obd.clearDTC() } }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { pip.setup(obd: obd) }
    }

    private func card(_ title: String, _ value: String, _ unit: String, color: Color = .primary) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 34, weight: .bold).monospacedDigit()).foregroundStyle(color)
            Text("\(title) · \(unit)").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 10)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }
}
