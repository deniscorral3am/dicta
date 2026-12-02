import Foundation
import AppKit

// MARK: - Ajustes (UserDefaults)

enum K {
    static let enabled = "enabled", hotkey = "hotkey", sounds = "sounds", volume = "volume"
    static let language = "language", mic = "micUID", unload = "unloadMinutes", model = "model"
    static let bubblePos = "bubblePos", bubbleFX = "bubbleFX", bubbleFY = "bubbleFY"
    static let bubbleIdle = "bubbleIdle", bubbleScale = "bubbleScale", clickBubble = "clickBubble"
    static let smartSpacing = "smartSpacing", dropPeriod = "dropPeriod", voiceCmds = "voiceCmds"
    static let autostart = "autostart", firstRun = "firstRunDone"
    static let words = "statWords", count = "statCount", secs = "statSecs"
    /// Privacidad: guardar o no lo dictado, y cuántos días conservarlo (0 = sin límite de días).
    static let saveHistory = "saveHistory", historyDays = "historyDays"
}

let D = UserDefaults.standard

func registerDefaults() {
    D.register(defaults: [
        K.enabled: true, K.hotkey: "fn", K.sounds: true, K.volume: 0.35,
        K.language: "es", K.mic: "", K.unload: 20, K.model: "ggml-large-v3-turbo-q5_0.bin",
        K.bubblePos: "bottom", K.bubbleFX: 0.5, K.bubbleFY: 0.03, K.bubbleIdle: true,
        K.bubbleScale: 1.0, K.clickBubble: true,
        K.smartSpacing: true, K.dropPeriod: false, K.voiceCmds: true, K.autostart: true,
        K.saveHistory: true, K.historyDays: 90,
    ])
}

// MARK: - Rutas

let home = FileManager.default.homeDirectoryForCurrentUser
let supportDir = home.appendingPathComponent("Library/Application Support/Dicta")
let vocabFile = supportDir.appendingPathComponent("diccionario.txt")
let replFile = supportDir.appendingPathComponent("reemplazos.txt")
let historyFile = supportDir.appendingPathComponent("historial.json")
let serverLog = supportDir.appendingPathComponent("servidor.log")
let modelsDir = home.appendingPathComponent(".cache/whisper")
let launchAgent = home.appendingPathComponent("Library/LaunchAgents/com.nix.dicta.plist")
/// Puerto preferido. El motor arranca en un puerto libre al azar de 127.0.0.1 (ver Server.swift);
/// esta constante solo queda por compatibilidad.
let PORT = 8178

/// Escribe de forma atómica y deja el archivo solo legible por el usuario (0600).
@discardableResult
func writePrivate(_ data: Data, to url: URL) -> Bool {
    do {
        try data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return true
    } catch { return false }
}

/// Carpeta de datos 0700 y todo lo que hay dentro 0600 (lo dictado es privado).
func lockDownSupportDir() {
    let fm = FileManager.default
    try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: supportDir.path)
    for f in (try? fm.contentsOfDirectory(atPath: supportDir.path)) ?? [] {
        let p = supportDir.appendingPathComponent(f).path
        var dir: ObjCBool = false
        if fm.fileExists(atPath: p, isDirectory: &dir), !dir.boolValue {
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: p)
        }
    }
}

func ensureFiles() {
    let fm = FileManager.default
    try? fm.createDirectory(at: supportDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try? fm.createDirectory(at: modelsDir, withIntermediateDirectories: true)
    if !fm.fileExists(atPath: vocabFile.path) {
        writePrivate(Data("Claude, ChatGPT, WhatsApp, Instagram, YouTube, Google, email, online".utf8), to: vocabFile)
    }
    if !fm.fileExists(atPath: replFile.path) {
        writePrivate(Data("""
        # Una línea por reemplazo:  lo que entiende → lo que quieres que escriba
        # Ejemplos:
        # chat gepeté → ChatGPT
        # mi correo → hola@ejemplo.com
        """.utf8), to: replFile)
    }
    lockDownSupportDir()
}

// MARK: - Modelos

struct ModelInfo: Identifiable {
    var id: String { file }
    let file: String, name: String, detail: String, url: String
    /// Tamaño exacto en bytes del archivo publicado (0 = desconocido).
    var bytes: Int64 = 0
}

let knownModels: [ModelInfo] = [
    ModelInfo(file: "ggml-large-v3-turbo-q5_0.bin", name: "Turbo", detail: "Recomendado · muy preciso y rápido · 570 MB",
              url: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin", bytes: 574_041_195),
    ModelInfo(file: "ggml-large-v3-turbo-q8_0.bin", name: "Turbo máxima calidad", detail: "Un poco más preciso, más memoria · 875 MB",
              url: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q8_0.bin", bytes: 874_188_075),
    ModelInfo(file: "ggml-small.bin", name: "Ligero", detail: "Menos memoria, menos preciso · 490 MB",
              url: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin", bytes: 487_601_967),
]

func modelPath(_ file: String) -> String? {
    for d in [modelsDir, supportDir] {
        let p = d.appendingPathComponent(file).path
        if FileManager.default.fileExists(atPath: p) { return p }
    }
    return nil
}

/// Comprobación barata de que un modelo no está truncado ni es otra cosa:
/// cabecera GGML ("lmgg") y, si es uno de los conocidos, el tamaño exacto.
func modelLooksValid(_ path: String) -> Bool {
    guard let fh = FileHandle(forReadingAtPath: path) else { return false }
    defer { try? fh.close() }
    let magic = (try? fh.read(upToCount: 4)) ?? Data()
    guard magic == Data([0x6c, 0x6d, 0x67, 0x67]) else { return false }
    let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
    if let m = knownModels.first(where: { $0.file == (path as NSString).lastPathComponent }), m.bytes > 0 {
        return size == m.bytes
    }
    return size > 10_000_000
}

/// Solo se descargan modelos por HTTPS desde huggingface.co.
func isTrustedModelURL(_ u: URL?) -> Bool {
    guard let u = u, u.scheme?.lowercased() == "https", let h = u.host?.lowercased() else { return false }
    return h == "huggingface.co"
}

/// Para el descargador: mueve lo descargado a `<modelo>.part`, comprueba tamaño y cabecera y,
/// solo si está bien, lo renombra al nombre final. Nunca se ejecuta nada descargado.
/// Devuelve nil si todo fue bien o un mensaje de error en castellano.
func installDownloadedModel(_ file: String, from tmp: URL) -> String? {
    let fm = FileManager.default
    guard let m = knownModels.first(where: { $0.file == file }) else { return "Modelo desconocido" }
    try? fm.createDirectory(at: modelsDir, withIntermediateDirectories: true)
    let part = modelsDir.appendingPathComponent(file + ".part")
    let dest = modelsDir.appendingPathComponent(file)
    try? fm.removeItem(at: part)
    do { try fm.moveItem(at: tmp, to: part) } catch { return "No pude guardar el modelo descargado" }
    let size = (try? fm.attributesOfItem(atPath: part.path)[.size] as? Int64) ?? 0
    if m.bytes > 0 && size != m.bytes {
        try? fm.removeItem(at: part)
        return "La descarga llegó incompleta (\(size / 1_048_576) de \(m.bytes / 1_048_576) MB). Vuelve a intentarlo."
    }
    let fh = FileHandle(forReadingAtPath: part.path)
    let magic = (try? fh?.read(upToCount: 4)) ?? nil
    try? fh?.close()
    guard magic == Data([0x6c, 0x6d, 0x67, 0x67]), size > 10_000_000 else {
        try? fm.removeItem(at: part)
        return "El archivo descargado no es un modelo válido"
    }
    try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: part.path)
    if fm.fileExists(atPath: dest.path) {
        do { _ = try fm.replaceItemAt(dest, withItemAt: part) } catch { try? fm.removeItem(at: part); return "No pude reemplazar el modelo" }
    } else {
        do { try fm.moveItem(at: part, to: dest) } catch { try? fm.removeItem(at: part); return "No pude guardar el modelo" }
    }
    return nil
}

func currentModelPath() -> String? {
    if let p = modelPath(D.string(forKey: K.model) ?? "") { return p }
    for m in knownModels { if let p = modelPath(m.file) { return p } }
    return nil
}

func serverBinary() -> String? {
    for p in ["/opt/homebrew/bin/whisper-server", "/usr/local/bin/whisper-server"]
    where FileManager.default.isExecutableFile(atPath: p) { return p }
    return nil
}

// MARK: - Historial

struct Entry: Codable, Identifiable, Hashable {
    var id = UUID()
    let date: Date
    let text: String
    let secs: Double
    let ms: Int
}

final class History: ObservableObject {
    static let maxItems = 500
    static let maxFileBytes = 5 * 1_048_576
    @Published var items: [Entry] = []
    private let io = DispatchQueue(label: "dicta.history", qos: .utility)   // en serie: nunca se pisan dos guardados

    init() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: historyFile.path) else { return }
        let size = (try? fm.attributesOfItem(atPath: historyFile.path)[.size] as? Int) ?? 0
        if size <= History.maxFileBytes, let d = try? Data(contentsOf: historyFile),
           let it = try? JSONDecoder().decode([Entry].self, from: d) {
            items = it
            if prune() { save() }
        } else {
            // JSON dañado o desmesurado: se aparta (no se borra) y se empieza de cero sin cerrar la app.
            let bad = supportDir.appendingPathComponent("historial.danado-\(Int(Date().timeIntervalSince1970)).json")
            try? fm.moveItem(at: historyFile, to: bad)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: bad.path)
        }
    }

    func add(_ e: Entry) {
        guard D.bool(forKey: K.saveHistory) else { return }
        items.insert(e, at: 0)
        prune()
        save()
    }
    func clear() { items.removeAll(); save() }
    func remove(_ e: Entry) { items.removeAll { $0.id == e.id }; save() }

    /// Aplica los límites (500 entradas y los días configurados). Devuelve true si quitó algo.
    @discardableResult
    func prune() -> Bool {
        let n = items.count
        let days = D.integer(forKey: K.historyDays)
        if days > 0 {
            let limit = Date().addingTimeInterval(-Double(days) * 86_400)
            items.removeAll { $0.date < limit }
        }
        if items.count > History.maxItems { items.removeLast(items.count - History.maxItems) }
        return items.count != n
    }

    private func save() {
        let snap = items
        io.async {
            if snap.isEmpty { try? FileManager.default.removeItem(at: historyFile); return }
            if let d = try? JSONEncoder().encode(snap) { writePrivate(d, to: historyFile) }
        }
    }
}

// MARK: - Estado en vivo (para la ventana de ajustes)

final class Live: ObservableObject {
    @Published var ax = false
    @Published var mic = false
    @Published var fnOK = true
    @Published var server = "Apagado"
    @Published var ready = false
    @Published var lastMs = 0
    @Published var ramMB = 0
    @Published var recording = false
}

// MARK: - Arranque automático (LaunchAgent: vuelve a abrirse si se cierra por un fallo)

func setAutostart(_ on: Bool) {
    let fm = FileManager.default
    if on {
        guard let exe = Bundle.main.executablePath else { return }
        let plist: [String: Any] = [
            "Label": "com.nix.dicta",
            "ProgramArguments": [exe, "--login"],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
            "ThrottleInterval": 10,
        ]
        try? fm.createDirectory(at: launchAgent.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            let old = try? Data(contentsOf: launchAgent)
            if old != d { try? d.write(to: launchAgent) }
        }
    } else {
        try? fm.removeItem(at: launchAgent)
    }
}

func fnUsageOK() -> Bool {
    let v = UserDefaults(suiteName: "com.apple.HIToolbox")?.object(forKey: "AppleFnUsageType") as? Int
    return v == 0
}

/// Igual que `defaults write com.apple.HIToolbox AppleFnUsageType -int 0`, pero sin lanzar
/// un proceso ni bloquear el hilo principal esperando a que termine.
func fixFnUsage() {
    let domain = "com.apple.HIToolbox" as CFString
    CFPreferencesSetValue("AppleFnUsageType" as CFString, 0 as CFNumber, domain,
                          kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
}
