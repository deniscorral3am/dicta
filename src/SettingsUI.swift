import SwiftUI
import AVFoundation
import IOKit

let accent = LinearGradient(colors: [Color(red: 0.42, green: 0.36, blue: 1.0), Color(red: 0.85, green: 0.35, blue: 0.95)],
                            startPoint: .topLeading, endPoint: .bottomTrailing)

enum Tab: String, CaseIterable, Identifiable {
    case inicio = "Inicio", atajo = "Tecla y sonidos", burbuja = "Burbuja", voz = "Voz y modelo",
         texto = "Texto", diccionario = "Diccionario", historial = "Historial", sistema = "Sistema"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .inicio: return "house.fill"
        case .atajo: return "keyboard.fill"
        case .burbuja: return "capsule.fill"
        case .voz: return "waveform"
        case .texto: return "text.alignleft"
        case .diccionario: return "character.book.closed.fill"
        case .historial: return "clock.arrow.circlepath"
        case .sistema: return "gearshape.fill"
        }
    }
}

// MARK: - Piezas

struct Card<Content: View>: View {
    var title: String? = nil
    var subtitle: String? = nil
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let t = title {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t).font(.system(size: 13, weight: .semibold))
                    if let s = subtitle { Text(s).font(.system(size: 11.5)).foregroundStyle(.secondary) }
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.primary.opacity(0.07)))
    }
}

struct Row<Trailing: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13))
                if let d = detail { Text(d).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 16)
            trailing
        }
    }
}

struct KeyCap: View {
    let label: String
    var selected = false
    var body: some View {
        Text(label)
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .frame(minWidth: 44, minHeight: 36)
            .padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? AnyShapeStyle(accent) : AnyShapeStyle(Color.primary.opacity(0.07))))
            .foregroundStyle(selected ? Color.white : Color.primary)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(0.15), radius: 0, x: 0, y: 2)
    }
}

struct StatusLine: View {
    let ok: Bool
    let title: String
    let detail: String
    var action: String? = nil
    var run: (() -> Void)? = nil
    var waiting = false                    // amarillo: no es un fallo, solo está en camino
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill" : (waiting ? "clock.fill" : "exclamationmark.circle.fill"))
                .foregroundStyle(ok ? .green : (waiting ? .yellow : .orange)).font(.system(size: 17))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if !ok, let a = action, let r = run { Button(a, action: r).controlSize(.small) }
        }
    }
}

struct Tip: View {
    let icon: String
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(.orange).font(.system(size: 12)).padding(.top, 1)
            Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.08)))
    }
}

func openPrivacyPane(_ pane: String) {
    if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(u) }
}

/// ¿Hay un teclado con tecla Fn (el del portátil o uno de Apple)? Lee el registro de IOKit: sin permisos y sin sondeo.
func hasFnKeyboard() -> Bool {
    var it: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDDevice"), &it) == KERN_SUCCESS else { return true }
    defer { IOObjectRelease(it) }
    var sawKeyboard = false
    while case let dev = IOIteratorNext(it), dev != 0 {
        defer { IOObjectRelease(dev) }
        func num(_ k: String) -> Int? { (IORegistryEntryCreateCFProperty(dev, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue }
        func str(_ k: String) -> String { (IORegistryEntryCreateCFProperty(dev, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String) ?? "" }
        guard num("PrimaryUsagePage") == 1, num("PrimaryUsage") == 6 else { continue }
        sawKeyboard = true
        if num("Built-In") == 1 || num("VendorID") == 0x05AC || str("Transport") == "SPI" || str("Transport") == "FIFO" { return true }
    }
    return !sawKeyboard          // si no vemos ningún teclado, no molestamos con el aviso
}

struct Stat: View {
    let value: String
    let label: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.system(size: 24, weight: .bold, design: .rounded))
                .foregroundStyle(accent)
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
    }
}

// MARK: - Ventana

struct SettingsView: View {
    let app: App
    @ObservedObject var live: Live
    @ObservedObject var history: History
    @ObservedObject var dl: Downloader
    @State var tab: Tab = .inicio

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(tab.rawValue).font(.system(size: 22, weight: .bold))
                    content
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: 800, height: 560)
    }

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(accent).frame(width: 34, height: 34)
                    Image(systemName: "mic.fill").foregroundStyle(.white).font(.system(size: 16, weight: .semibold))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("Dicta").font(.system(size: 15, weight: .bold))
                    HStack(spacing: 5) {
                        Circle().fill(statusColor).frame(width: 7, height: 7)
                        Text(statusText).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.bottom, 14).padding(.top, 6)

            ForEach(Tab.allCases) { t in
                Button { tab = t } label: {
                    HStack(spacing: 9) {
                        Image(systemName: t.icon).frame(width: 18)
                        Text(t.rawValue)
                        Spacer()
                    }
                    .font(.system(size: 13, weight: tab == t ? .semibold : .regular))
                    .padding(.vertical, 7).padding(.horizontal, 10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(tab == t ? Color.primary.opacity(0.09) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Text("100 % en tu Mac · sin internet · gratis").font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 210)
        .background(.ultraThinMaterial)
    }

    var statusColor: Color {
        if !D.bool(forKey: K.enabled) { return .gray }
        if !live.ax || !live.mic { return .orange }
        return live.ready ? .green : .yellow
    }
    var statusText: String {
        if !D.bool(forKey: K.enabled) { return "Desactivado" }
        if !live.ax || !live.mic { return "Faltan permisos" }
        return live.ready ? "Listo" : live.server
    }

    @ViewBuilder var content: some View {
        switch tab {
        case .inicio: InicioTab(app: app, live: live, dl: dl)
        case .atajo: AtajoTab()
        case .burbuja: BurbujaTab(app: app)
        case .voz: VozTab(app: app, live: live, dl: dl)
        case .texto: TextoTab()
        case .diccionario: DiccionarioTab()
        case .historial: HistorialTab(history: history)
        case .sistema: SistemaTab(app: app, live: live)
        }
    }
}

// MARK: - Pestañas

struct InicioTab: View {
    let app: App
    @ObservedObject var live: Live
    @ObservedObject var dl: Downloader
    @AppStorage(K.enabled) var enabled = true
    @AppStorage(K.words) var words = 0
    @AppStorage(K.count) var count = 0
    @AppStorage(K.secs) var secs = 0.0
    @AppStorage(K.hotkey) var hotkey = "fn"
    @AppStorage(K.model) var model = "ggml-large-v3-turbo-q5_0.bin"
    @State var fnKeyboard = true
    @State var micState = AVCaptureDevice.authorizationStatus(for: .audio)
    @State var hasMic = true
    @State var trusted = AXIsProcessTrusted()
    @State var axClicked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                ZStack {
                    Circle().fill(enabled ? AnyShapeStyle(accent) : AnyShapeStyle(Color.gray.opacity(0.3))).frame(width: 58, height: 58)
                    Image(systemName: enabled ? "mic.fill" : "mic.slash.fill").font(.system(size: 24, weight: .semibold)).foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(headline).font(.system(size: 17, weight: .semibold))
                    Text(enabled ? "Mantén \(hotkeyName(hotkey)), habla y suelta. Doble toque = manos libres."
                                 : "Actívalo para dictar con \(hotkeyName(hotkey)).")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { enabled }, set: { _ in app.toggleEnabled() }))
                    .toggleStyle(.switch).controlSize(.large).labelsHidden()
            }
            .padding(18)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(0.045)))

            Card(title: allOK ? "Todo listo" : "Antes de empezar",
                 subtitle: allOK ? nil : "Completa lo que está en naranja. Se actualiza solo al volver aquí.") {
                // 1. Accesibilidad
                StatusLine(ok: live.ax, title: "Accesibilidad", detail: axDetail,
                           action: "Abrir ajustes") { axClicked = true; app.openAX() }
                if !live.ax && (trusted || axClicked) {
                    Tip(icon: "arrow.triangle.2.circlepath",
                        text: "¿Ya está activado y no funciona? En Accesibilidad selecciona Dicta, quítala con «−», vuelve a añadirla con «+» y abre Dicta de nuevo.")
                    HStack {
                        Spacer()
                        Button("Mostrar Dicta en el Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                            .controlSize(.small)
                    }
                }
                Divider()
                // 2. Micrófono
                StatusLine(ok: micOK, title: "Micrófono", detail: micDetail,
                           action: micState == .notDetermined ? "Dar permiso" : "Abrir ajustes") {
                    if micState == .notDetermined {
                        AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { refresh() } }
                    } else { openPrivacyPane("Privacy_Microphone") }
                }
                Divider()
                // 3. Modelo de voz
                if let p = dl.progress[model] ?? dl.progress.values.first {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(.yellow).font(.system(size: 17))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Modelo de voz").font(.system(size: 13, weight: .medium))
                            ProgressView(value: p)
                        }
                        Text("\(Int(p * 100)) %").font(.system(size: 11)).monospacedDigit().frame(width: 36)
                    }
                } else {
                    StatusLine(ok: modelOK, title: "Modelo de voz", detail: modelDetail, action: "Descargar") {
                        if let m = knownModels.first(where: { $0.file == model }) ?? knownModels.first { dl.start(m) }
                    }
                }
                Divider()
                // 4. Motor
                StatusLine(ok: engineOK, title: "Motor de voz", detail: engineDetail,
                           action: engineAction, run: engineRun, waiting: engineWaiting)
                Divider()
                // 5. Tecla
                StatusLine(ok: live.fnOK || hotkey != "fn", title: "Tecla Fn libre", detail: "Que Fn no abra los emojis ni el dictado de Apple",
                           action: "Arreglar") { fixFnUsage(); app.refreshLive() }
                if hotkey == "fn" && !fnKeyboard {
                    Tip(icon: "keyboard",
                        text: "Parece que tu teclado no tiene tecla Fn. Usa ⌥ Opción derecha para dictar.")
                    HStack {
                        Spacer()
                        Button("Usar ⌥ derecha") { hotkey = "ropt" }.controlSize(.small)
                    }
                }
            }

            HStack(spacing: 12) {
                Stat(value: "\(words)", label: "palabras dictadas")
                Stat(value: "\(count)", label: "dictados")
                Stat(value: savedTime, label: "tiempo ahorrado")
                Stat(value: live.lastMs > 0 ? String(format: "%.1f s", Double(live.lastMs) / 1000) : "—", label: "último en transcribir")
            }
        }
        .onAppear { refresh(); fnKeyboard = hasFnKeyboard() }
        // al volver de Ajustes del Sistema (sin sondeo: solo cuando Dicta vuelve al frente)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh(); fnKeyboard = hasFnKeyboard()
        }
        .onChange(of: live.ax) { _ in trusted = AXIsProcessTrusted() }
        .onChange(of: live.mic) { _ in micState = AVCaptureDevice.authorizationStatus(for: .audio) }
    }

    func refresh() {
        trusted = AXIsProcessTrusted()
        micState = AVCaptureDevice.authorizationStatus(for: .audio)
        hasMic = defaultInputDevice() != 0
        app.refreshLive()
    }

    var headline: String {
        if !enabled { return "Dicta está desactivado" }
        return allOK ? "Dicta está listo" : "Dicta casi está listo"
    }
    var allOK: Bool { live.ax && micOK && modelOK && serverBinary() != nil && (live.fnOK || hotkey != "fn") }

    var axDetail: String {
        if live.ax { return "Detecta la tecla y escribe el texto" }
        if trusted { return "Activado, pero no responde: reabre Dicta" }
        return "Actívalo para Dicta en Ajustes del Sistema"
    }

    var micOK: Bool { micState == .authorized && hasMic }
    var micDetail: String {
        switch micState {
        case .authorized: return hasMic ? "Solo se abre mientras dictas" : "No hay ningún micrófono conectado"
        case .notDetermined: return "Dicta necesita oírte"
        default: return "Denegado: actívalo para Dicta en Ajustes del Sistema"
        }
    }

    var modelOK: Bool { currentModelPath() != nil }
    var modelDetail: String {
        if let p = currentModelPath() { return (p as NSString).lastPathComponent }
        if let e = dl.errors[model] ?? dl.errors.values.first { return e }
        return "Falta descargarlo (una sola vez)"
    }

    var engineOK: Bool { live.ready || (serverBinary() != nil && modelOK && !engineFailed && !engineWaiting) }
    var engineFailed: Bool { if case .failed = app.server.state { return true }; return false }
    var engineWaiting: Bool { app.server.state == .loading }
    var engineDetail: String {
        if serverBinary() == nil { return "Falta whisper-server. En Terminal: brew install whisper-cpp" }
        if live.ready { return "Cargado · \(live.ramMB) MB de memoria" }
        return live.server
    }
    var engineAction: String? {
        if serverBinary() == nil { return "Copiar comando" }
        return modelOK ? "Arrancar" : nil
    }
    var engineRun: (() -> Void)? {
        if serverBinary() == nil {
            return { NSPasteboard.general.clearContents(); NSPasteboard.general.setString("brew install whisper-cpp", forType: .string) }
        }
        return { app.server.start(); app.refreshLive() }
    }

    var savedTime: String {
        // escribir a mano ≈ 40 palabras/min; hablando lo hiciste en `secs`
        let typing = Double(words) / 40 * 60
        let saved = max(0, typing - secs)
        if saved < 60 { return "\(Int(saved)) s" }
        if saved < 3600 { return "\(Int(saved / 60)) min" }
        return String(format: "%.1f h", saved / 3600)
    }
}

func hotkeyName(_ k: String) -> String {
    switch k {
    case "ropt": return "⌥ derecha"
    case "rcmd": return "⌘ derecha"
    case "rctrl": return "⌃ derecha"
    default: return "Fn"
    }
}

struct AtajoTab: View {
    @AppStorage(K.hotkey) var hotkey = "fn"
    @AppStorage(K.sounds) var sounds = true
    @AppStorage(K.volume) var volume = 0.35

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Card(title: "Tecla para dictar", subtitle: "La que mantienes pulsada mientras hablas") {
                HStack(spacing: 12) {
                    ForEach([("fn", "fn 🌐"), ("ropt", "⌥ dcha"), ("rcmd", "⌘ dcha"), ("rctrl", "⌃ dcha")], id: \.0) { k in
                        Button { hotkey = k.0 } label: { KeyCap(label: k.1, selected: hotkey == k.0) }.buttonStyle(.plain)
                    }
                }
                Text("Usa una tecla «derecha» si tu teclado externo no tiene Fn.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Card(title: "Cómo se usa") {
                VStack(alignment: .leading, spacing: 10) {
                    howRow("hand.point.down.fill", "Mantener", "Mantén la tecla, habla y suelta: se escribe donde esté el cursor.")
                    howRow("hand.tap.fill", "Doble toque", "Manos libres: habla todo lo que quieras y toca otra vez para terminar.")
                    howRow("cursorarrow.click", "Clic en la burbuja", "Empieza o termina el dictado con el ratón.")
                    howRow("escape", "Esc", "Cancela sin escribir nada.")
                }
            }
            Card(title: "Sonidos") {
                Row(title: "Sonido al empezar y terminar") { Toggle("", isOn: $sounds).toggleStyle(.switch).labelsHidden() }
                Row(title: "Volumen") {
                    HStack {
                        Slider(value: $volume, in: 0.05...1).frame(width: 180)
                        Button("Probar") { playSound("Tink") }.controlSize(.small)
                    }
                }.disabled(!sounds).opacity(sounds ? 1 : 0.5)
            }
        }
    }

    func howRow(_ icon: String, _ t: String, _ d: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(accent).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(t).font(.system(size: 13, weight: .medium))
                Text(d).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        }
    }
}

struct BurbujaTab: View {
    let app: App
    @AppStorage(K.bubblePos) var pos = "bottom"
    @AppStorage(K.bubbleIdle) var idle = true
    @AppStorage(K.bubbleScale) var scale = 1.0
    @AppStorage(K.clickBubble) var click = true

    let presets: [(String, String, Alignment)] = [
        ("topLeft", "Arriba izq.", .topLeading), ("top", "Arriba", .top), ("topRight", "Arriba dcha.", .topTrailing),
        ("bottomLeft", "Abajo izq.", .bottomLeading), ("bottom", "Abajo", .bottom), ("bottomRight", "Abajo dcha.", .bottomTrailing),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Card(title: "Posición", subtitle: "Elige un sitio o arrastra la burbuja con el ratón donde quieras") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                    ForEach(presets, id: \.0) { p in
                        Button { pos = p.0; app.overlay.place(); app.overlay.flash("Aquí estoy") } label: {
                            VStack(spacing: 6) {
                                ZStack(alignment: p.2) {
                                    RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06))
                                    Capsule().fill(pos == p.0 ? AnyShapeStyle(accent) : AnyShapeStyle(Color.primary.opacity(0.35)))
                                        .frame(width: 26, height: 7).padding(7)
                                }
                                .frame(height: 54)
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(pos == p.0 ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: pos == p.0 ? 2 : 1))
                                Text(p.1).font(.system(size: 11))
                            }
                        }.buttonStyle(.plain)
                    }
                }
                HStack {
                    Image(systemName: pos == "custom" ? "checkmark.circle.fill" : "hand.draw")
                        .foregroundStyle(pos == "custom" ? AnyShapeStyle(.green) : AnyShapeStyle(accent))
                    Text(pos == "custom" ? "Usando la posición donde la arrastraste" : "Truco: arrastra la burbuja y se queda ahí")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Restablecer") { pos = "bottom"; app.overlay.place() }.controlSize(.small)
                }
            }
            Card(title: "Aspecto") {
                Row(title: "Mostrar la burbuja en reposo", detail: "Pildorita con 3 puntos = Dicta activado") {
                    Toggle("", isOn: $idle).toggleStyle(.switch).labelsHidden()
                }
                Divider()
                Row(title: "Tamaño") {
                    Slider(value: $scale, in: 0.75...1.5, step: 0.05).frame(width: 200)
                }
                Divider()
                Row(title: "Clic en la burbuja para dictar") { Toggle("", isOn: $click).toggleStyle(.switch).labelsHidden() }
                HStack { Spacer(); Button("Ver animación") { app.overlay.demo() } }
            }
        }
    }
}

struct VozTab: View {
    let app: App
    @ObservedObject var live: Live
    @ObservedObject var dl: Downloader
    @AppStorage(K.language) var lang = "es"
    @AppStorage(K.mic) var mic = ""
    @AppStorage(K.model) var model = "ggml-large-v3-turbo-q5_0.bin"
    @AppStorage(K.unload) var unload = 20
    @State var devices: [InputDevice] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Card(title: "Idioma y micrófono") {
                Row(title: "Idioma en el que hablas", detail: "«Automático» detecta mezcla de idiomas, pero es algo más lento") {
                    Picker("", selection: $lang) {
                        Text("Español").tag("es"); Text("Inglés").tag("en"); Text("Portugués").tag("pt")
                        Text("Italiano").tag("it"); Text("Francés").tag("fr"); Text("Catalán").tag("ca"); Text("Automático").tag("auto")
                    }.labelsHidden().frame(width: 170)
                }
                Divider()
                Row(title: "Micrófono") {
                    Picker("", selection: $mic) {
                        Text("El del sistema").tag("")
                        ForEach(devices) { d in Text(d.name).tag(d.uid) }
                    }.labelsHidden().frame(width: 220)
                }
            }
            Card(title: "Modelo de voz", subtitle: "Todo se procesa en tu Mac. Los modelos se descargan una sola vez.") {
                ForEach(knownModels) { m in
                    let installed = modelPath(m.file) != nil
                    HStack(spacing: 12) {
                        Image(systemName: model == m.file && installed ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(model == m.file && installed ? AnyShapeStyle(accent) : AnyShapeStyle(Color.secondary))
                            .font(.system(size: 16))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m.name).font(.system(size: 13, weight: .medium))
                            Text(m.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                            if let e = dl.errors[m.file] { Text(e).font(.system(size: 11)).foregroundStyle(.orange) }
                        }
                        Spacer()
                        if let p = dl.progress[m.file] {
                            ProgressView(value: p).frame(width: 110)
                            Text("\(Int(p * 100)) %").font(.system(size: 11)).monospacedDigit().frame(width: 36)
                        } else if installed {
                            if model != m.file { Button("Usar") { model = m.file; app.server.restartIfModelChanged() }.controlSize(.small) }
                            else { Text("En uso").font(.system(size: 11)).foregroundStyle(.secondary) }
                        } else {
                            Button("Descargar") { dl.start(m) }.controlSize(.small)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { if installed { model = m.file; app.server.restartIfModelChanged() } }
                    if m.id != knownModels.last?.id { Divider() }
                }
            }
            Card(title: "Memoria") {
                Row(title: "Liberar memoria si no dictas en…",
                    detail: "Al volver a dictar, el modelo se carga mientras hablas (≈2 s). Ahora usa \(live.ramMB) MB.") {
                    Picker("", selection: $unload) {
                        Text("Nunca").tag(0); Text("5 min").tag(5); Text("20 min").tag(20); Text("1 hora").tag(60)
                    }.labelsHidden().frame(width: 110)
                }
            }
        }
        .onAppear { devices = inputDevices() }
    }
}

struct TextoTab: View {
    @AppStorage(K.smartSpacing) var smart = true
    @AppStorage(K.voiceCmds) var cmds = true
    @AppStorage(K.dropPeriod) var drop = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Card(title: "Formato automático") {
                Row(title: "Espacios y mayúsculas inteligentes",
                    detail: "Mira lo que hay antes del cursor: añade el espacio y pone minúscula si sigues una frase") {
                    Toggle("", isOn: $smart).toggleStyle(.switch).labelsHidden()
                }
                Divider()
                Row(title: "Quitar el punto final en mensajes cortos", detail: "Más natural para WhatsApp y chats") {
                    Toggle("", isOn: $drop).toggleStyle(.switch).labelsHidden()
                }
                Divider()
                Row(title: "Quitar muletillas", detail: "«eh», «em», «mmm»… siempre activo") { Image(systemName: "checkmark").foregroundStyle(.green) }
            }
            Card(title: "Comandos de voz", subtitle: "Dilos mientras dictas") {
                Toggle("Activar comandos de voz", isOn: $cmds)
                VStack(alignment: .leading, spacing: 6) {
                    cmd("«nueva línea»", "salto de línea")
                    cmd("«punto y aparte»", "punto + salto de línea")
                    cmd("«nuevo párrafo»", "línea en blanco")
                    cmd("«abre / cierra interrogación»", "¿ … ?")
                }.opacity(cmds ? 1 : 0.4)
            }
        }
    }
    func cmd(_ a: String, _ b: String) -> some View {
        HStack { Text(a).font(.system(size: 12, weight: .medium)); Image(systemName: "arrow.right").font(.system(size: 10)).foregroundStyle(.secondary); Text(b).font(.system(size: 12)).foregroundStyle(.secondary) }
    }
}

struct DiccionarioTab: View {
    @State var vocab = ""
    @State var repl = ""
    @State var saved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Card(title: "Palabras que debe conocer", subtitle: "Nombres, marcas y términos difíciles, separados por comas") {
                TextEditor(text: $vocab).font(.system(size: 13)).frame(height: 90)
                    .scrollContentBackground(.hidden).padding(6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            }
            Card(title: "Reemplazos", subtitle: "Una línea por reemplazo:  lo que dices → lo que escribe") {
                TextEditor(text: $repl).font(.system(size: 12.5, design: .monospaced)).frame(height: 150)
                    .scrollContentBackground(.hidden).padding(6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            }
            HStack {
                if saved { Label("Guardado", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.system(size: 12)) }
                Spacer()
                Button("Guardar") {
                    try? vocab.write(to: vocabFile, atomically: true, encoding: .utf8)
                    try? repl.write(to: replFile, atomically: true, encoding: .utf8)
                    withAnimation { saved = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { withAnimation { saved = false } }
                }.keyboardShortcut("s").buttonStyle(.borderedProminent)
            }
        }
        .onAppear {
            vocab = (try? String(contentsOf: vocabFile, encoding: .utf8)) ?? ""
            repl = (try? String(contentsOf: replFile, encoding: .utf8)) ?? ""
        }
    }
}

struct HistorialTab: View {
    @ObservedObject var history: History
    @State var q = ""
    @State var copied: UUID?
    @AppStorage(K.saveHistory) var save = true
    @AppStorage(K.historyDays) var days = 90

    var filtered: [Entry] { q.isEmpty ? history.items : history.items.filter { $0.text.localizedCaseInsensitiveContains(q) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Card {
                Row(title: "Guardar historial", detail: "Solo en tu Mac. Si lo apagas, no se guarda nada de lo que dictas") {
                    Toggle("", isOn: $save).toggleStyle(.switch).labelsHidden()
                }
                Divider()
                Row(title: "Borrar tras") {
                    Picker("", selection: $days) {
                        Text("7 días").tag(7); Text("30 días").tag(30); Text("90 días").tag(90); Text("Nunca").tag(0)
                    }.labelsHidden().frame(width: 110)
                }.disabled(!save).opacity(save ? 1 : 0.5)
            }
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Buscar en lo que has dictado", text: $q).textFieldStyle(.plain)
                Spacer()
                if !history.items.isEmpty { Button("Borrar todo", role: .destructive) { history.clear() }.controlSize(.small) }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))

            if filtered.isEmpty {
                Text(history.items.isEmpty ? "Aún no has dictado nada." : "Sin resultados.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(40)
            }
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(filtered.prefix(200)) { e in
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(e.text).font(.system(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            Text("\(e.date.formatted(date: .abbreviated, time: .shortened)) · \(String(format: "%.0f", e.secs)) s de voz · \(String(format: "%.1f", Double(e.ms) / 1000)) s en transcribir")
                                .font(.system(size: 10.5)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(e.text, forType: .string)
                            copied = e.id
                        } label: { Image(systemName: copied == e.id ? "checkmark" : "doc.on.doc") }
                            .buttonStyle(.borderless).help("Copiar")
                        Button { history.remove(e) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("Borrar")
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                }
            }
        }
    }
}

struct SistemaTab: View {
    let app: App
    @ObservedObject var live: Live
    @AppStorage(K.autostart) var autostart = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Card(title: "Arranque") {
                Row(title: "Abrir Dicta al encender el Mac", detail: "Y se vuelve a abrir solo si alguna vez se cierra por un fallo") {
                    Toggle("", isOn: $autostart).toggleStyle(.switch).labelsHidden()
                }
            }
            Card(title: "Motor de voz") {
                Row(title: "Estado", detail: live.ready ? "Cargado · \(live.ramMB) MB" : live.server) {
                    HStack {
                        Button("Reiniciar") { app.server.stop(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { app.server.start() } }.controlSize(.small)
                        Button("Liberar memoria ahora") { app.server.stop() }.controlSize(.small)
                    }
                }
            }
            Card(title: "Archivos") {
                HStack {
                    Button("Carpeta de Dicta") { NSWorkspace.shared.open(supportDir) }
                    Button("Registro del motor") { NSWorkspace.shared.open(serverLog) }
                    Button("Modelos") { NSWorkspace.shared.open(modelsDir) }
                }.controlSize(.small)
            }
            Card(title: "Acerca de") {
                Text("Dicta \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") · dictado por voz con whisper.cpp + Metal, todo en local. Tu voz nunca sale del Mac.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Button("Salir de Dicta") { NSApp.terminate(nil) }.controlSize(.small)
            }
        }
    }
}

// MARK: - Descargas de modelos

final class Downloader: NSObject, ObservableObject, URLSessionDownloadDelegate {
    @Published var progress: [String: Double] = [:]
    @Published var errors: [String: String] = [:]          // error de la última descarga, por archivo
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
    var onFinished: ((String) -> Void)?

    func start(_ m: ModelInfo) {
        guard progress[m.file] == nil else { return }
        guard let u = URL(string: m.url), isTrustedModelURL(u) else { errors[m.file] = "Enlace de descarga no fiable"; return }
        errors[m.file] = nil
        let t = session.downloadTask(with: u)
        t.taskDescription = m.file
        progress[m.file] = 0
        t.resume()
    }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite e: Int64) {
        guard let f = t.taskDescription, e > 0 else { return }
        progress[f] = Double(w) / Double(e)
    }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let f = t.taskDescription else { return }
        // hay que instalarlo aquí mismo: el archivo temporal se borra al salir de este método
        if let http = t.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            progress[f] = nil; errors[f] = "La descarga falló (error \(http.statusCode))"; return
        }
        let err = installDownloadedModel(f, from: location)
        progress[f] = nil
        if let e = err { errors[f] = e; return }
        errors[f] = nil
        onFinished?(f)
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let e = error, let f = task.taskDescription {
            progress[f] = nil
            if (e as NSError).code != NSURLErrorCancelled { errors[f] = "La descarga falló: revisa tu conexión" }
        }
    }
}

func playSound(_ name: String) {
    guard D.bool(forKey: K.sounds), let s = NSSound(named: name)?.copy() as? NSSound else { return }
    s.volume = Float(D.double(forKey: K.volume))
    s.play()
}
