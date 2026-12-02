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
}

let D = UserDefaults.standard

func registerDefaults() {
    D.register(defaults: [
        K.enabled: true, K.hotkey: "fn", K.sounds: true, K.volume: 0.35,
        K.language: "es", K.mic: "", K.unload: 20, K.model: "ggml-large-v3-turbo-q5_0.bin",
        K.bubblePos: "bottom", K.bubbleFX: 0.5, K.bubbleFY: 0.03, K.bubbleIdle: true,
        K.bubbleScale: 1.0, K.clickBubble: true,
        K.smartSpacing: true, K.dropPeriod: false, K.voiceCmds: true, K.autostart: true,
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
let PORT = 8178

func ensureFiles() {
    let fm = FileManager.default
    try? fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
    try? fm.createDirectory(at: modelsDir, withIntermediateDirectories: true)
    if !fm.fileExists(atPath: vocabFile.path) {
        try? "Setty, Sell Your AI, AXIS, n8n, Claude, Claude Code, Zernio, Open Reply, Evolution, Easypanel, closer, setter, leads, reels, onboarding"
            .write(to: vocabFile, atomically: true, encoding: .utf8)
    }
    if !fm.fileExists(atPath: replFile.path) {
        try? """
        # Una línea por reemplazo:  lo que entiende → lo que quieres que escriba
        # Ejemplos:
        # cell your ai → Sell Your AI
        # mi correo → hola@ejemplo.com
        """.write(to: replFile, atomically: true, encoding: .utf8)
    }
}

// MARK: - Modelos

struct ModelInfo: Identifiable {
    var id: String { file }
    let file: String, name: String, detail: String, url: String
}

let knownModels: [ModelInfo] = [
    ModelInfo(file: "ggml-large-v3-turbo-q5_0.bin", name: "Turbo", detail: "Recomendado · muy preciso y rápido · 570 MB",
              url: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin"),
    ModelInfo(file: "ggml-large-v3-turbo-q8_0.bin", name: "Turbo máxima calidad", detail: "Un poco más preciso, más memoria · 875 MB",
              url: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q8_0.bin"),
    ModelInfo(file: "ggml-small.bin", name: "Ligero", detail: "Menos memoria, menos preciso · 490 MB",
              url: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin"),
]

func modelPath(_ file: String) -> String? {
    for d in [modelsDir, supportDir] {
        let p = d.appendingPathComponent(file).path
        if FileManager.default.fileExists(atPath: p) { return p }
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
    @Published var items: [Entry] = []
    init() {
        if let d = try? Data(contentsOf: historyFile), let it = try? JSONDecoder().decode([Entry].self, from: d) { items = it }
    }
    func add(_ e: Entry) {
        items.insert(e, at: 0)
        if items.count > 500 { items.removeLast(items.count - 500) }
        save()
    }
    func clear() { items.removeAll(); save() }
    func remove(_ e: Entry) { items.removeAll { $0.id == e.id }; save() }
    private func save() {
        let snap = items
        DispatchQueue.global(qos: .utility).async {
            if let d = try? JSONEncoder().encode(snap) { try? d.write(to: historyFile, options: .atomic) }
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

func fixFnUsage() {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
    p.arguments = ["write", "com.apple.HIToolbox", "AppleFnUsageType", "-int", "0"]
    try? p.run(); p.waitUntilExit()
}
