import Foundation

/// whisper.cpp en local. Carga el modelo bajo demanda, lo "calienta" para que el primer dictado
/// sea rápido, se reinicia solo si falla y libera la memoria tras X minutos sin usarse.
final class WhisperServer {
    enum State: Equatable { case off, loading, ready, failed(String) }
    private(set) var state: State = .off { didSet { if state != oldValue { onChange?(state) } } }
    var onChange: ((State) -> Void)?

    private var proc: Process?
    private var loadedModel = ""
    private var intentional = false
    private var crashes = 0
    private var waiters: [(Bool) -> Void] = []
    private var idleTimer: Timer?
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 120
        c.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: c)
    }()

    var ready: Bool { state == .ready }
    var pid: Int32? { proc?.processIdentifier }

    /// Arranca (si hace falta) y llama a `cb` cuando esté listo.
    func whenReady(_ cb: @escaping (Bool) -> Void) {
        if state == .ready { cb(true); return }
        waiters.append(cb)
        start()
    }

    func start() {
        guard proc == nil, state != .loading else { return }
        guard let bin = serverBinary() else { state = .failed("Falta whisper-server (brew install whisper-cpp)"); flush(false); return }
        guard let model = currentModelPath() else { state = .failed("No hay ningún modelo descargado"); flush(false); return }
        state = .loading
        killStray()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        let threads = max(4, sysctlInt("hw.perflevel0.physicalcpu") ?? 4)
        p.arguments = ["-m", model, "--host", "127.0.0.1", "--port", "\(PORT)", "-l", "es", "-t", "\(threads)"]
        FileManager.default.createFile(atPath: serverLog.path, contents: nil)
        if let fh = try? FileHandle(forWritingTo: serverLog) { p.standardOutput = fh; p.standardError = fh }
        p.qualityOfService = .userInteractive
        p.terminationHandler = { [weak self] _ in DispatchQueue.main.async { self?.died() } }
        do { try p.run() } catch { state = .failed("No pude arrancar el motor"); flush(false); return }
        proc = p
        loadedModel = model
        intentional = false
        poll(tries: 160)
    }

    func stop() {
        intentional = true
        idleTimer?.invalidate(); idleTimer = nil
        proc?.terminate(); proc = nil
        state = .off
    }

    func restartIfModelChanged() {
        guard proc != nil, let m = currentModelPath(), m != loadedModel else { return }
        stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.start() }
    }

    /// Reinicia el temporizador de "liberar memoria".
    func touch() {
        idleTimer?.invalidate()
        let mins = D.integer(forKey: K.unload)
        guard mins > 0 else { return }
        idleTimer = Timer.scheduledTimer(withTimeInterval: Double(mins) * 60, repeats: false) { [weak self] _ in
            self?.stop()
        }
    }

    private func died() {
        proc = nil
        if intentional { state = .off; return }
        crashes += 1
        state = .failed("El motor se cerró")
        flush(false)
        if crashes <= 5 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.start() }
        }
    }

    private func flush(_ ok: Bool) {
        let w = waiters; waiters = []
        w.forEach { $0(ok) }
    }

    private func poll(tries: Int) {
        guard tries > 0, proc != nil else {
            if proc != nil { state = .failed("El modelo tarda demasiado en cargar"); flush(false) }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            self.ping { ok in
                if ok {
                    self.warmUp {
                        self.crashes = 0
                        self.state = .ready
                        self.touch()
                        self.flush(true)
                    }
                } else { self.poll(tries: tries - 1) }
            }
        }
    }

    private func ping(_ cb: @escaping (Bool) -> Void) {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(PORT)/")!)
        r.timeoutInterval = 1
        session.dataTask(with: r) { _, resp, _ in
            DispatchQueue.main.async { cb((resp as? HTTPURLResponse) != nil) }
        }.resume()
    }

    /// Primera pasada en vacío: compila los shaders de Metal para que tu primer dictado vaya a tope.
    private func warmUp(_ done: @escaping () -> Void) {
        var s = [Float](repeating: 0, count: 16000)
        for i in 0..<s.count { s[i] = 0.01 * sin(Float(i) * 0.05) }
        send(wavData(s), language: "es", prompt: "") { _ in DispatchQueue.main.async { done() } }
    }

    private func killStray() {
        // Un servidor de una sesión anterior ocupando el puerto
        let k = Process()
        k.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        k.arguments = ["-f", "whisper-server.*--port \(PORT)"]
        try? k.run(); k.waitUntilExit()
    }

    func transcribe(_ wav: Data, language: String, prompt: String, done: @escaping (Result<String, Error>) -> Void) {
        touch()
        send(wav, language: language, prompt: prompt, done: done)
    }

    private func send(_ wav: Data, language: String, prompt: String, done: @escaping (Result<String, Error>) -> Void) {
        let boundary = "dicta-\(UUID().uuidString)"
        var body = Data(capacity: wav.count + 1024)
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wav); body.append("\r\n".data(using: .utf8)!)
        field("response_format", "json")
        field("temperature", "0.0")
        field("temperature_inc", "0.2")
        field("language", language)
        if !prompt.isEmpty { field("prompt", prompt) }
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(PORT)/inference")!)
        r.httpMethod = "POST"
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        r.httpBody = body
        session.dataTask(with: r) { data, _, err in
            if let err = err { done(.failure(err)); return }
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = obj["text"] as? String else {
                done(.failure(NSError(domain: "Dicta", code: 2, userInfo: [NSLocalizedDescriptionKey: "Respuesta rara del motor"])))
                return
            }
            done(.success(text))
        }.resume()
    }
}

func sysctlInt(_ name: String) -> Int? {
    var v: Int32 = 0
    var size = MemoryLayout<Int32>.size
    return sysctlbyname(name, &v, &size, nil, 0) == 0 ? Int(v) : nil
}

func processRSSMB(_ pid: Int32) -> Int {
    var info = proc_taskinfo()
    let r = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, Int32(MemoryLayout<proc_taskinfo>.size))
    return r > 0 ? Int(info.pti_resident_size / 1_048_576) : 0
}
