import Foundation

/// whisper.cpp en local. Carga el modelo bajo demanda, lo "calienta" para que el primer dictado
/// sea rápido, se reinicia solo si falla y libera la memoria tras X minutos sin usarse.
///
/// Seguridad:
/// - Escucha solo en 127.0.0.1, en un puerto libre elegido al azar en cada arranque.
/// - Antes de mandarle audio se comprueba que quien escucha en ese puerto es NUESTRO proceso hijo
///   (y que ningún otro proceso del usuario se ha colgado del mismo puerto con SO_REUSEPORT).
/// - Un vigilante (/bin/sh, sin nada descargado) mata el motor si Dicta muere o se cuelga, para que
///   no quede un whisper-server huérfano ocupando ~800 MB. Al arrancar se limpian huérfanos de
///   sesiones anteriores, solo si son claramente nuestros (mismo usuario, padre muerto, marca de Dicta).
/// - Nada sale de la máquina: la sesión HTTP solo habla con 127.0.0.1 y sin proxies.
final class WhisperServer {
    enum State: Equatable { case off, loading, ready, failed(String) }
    private(set) var state: State = .off { didSet { if state != oldValue { onChange?(state) } } }
    var onChange: ((State) -> Void)?

    private var proc: Process?
    private var guardProc: Process?
    private var port = 0
    private var loadedModel = ""
    private var crashes = 0
    private var generation = 0          // invalida arranques/sondeos de una sesión anterior
    private var inflight = 0            // transcripciones en curso (no liberar memoria a mitad)
    private var waiters: [(Bool) -> Void] = []
    private var idleTimer: Timer?
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 120
        c.timeoutIntervalForResource = 330
        c.httpMaximumConnectionsPerHost = 2
        c.connectionProxyDictionary = [:]          // nunca por un proxy: es todo local
        c.urlCache = nil
        c.httpCookieStorage = nil
        return URLSession(configuration: c)
    }()

    var ready: Bool { state == .ready }
    var pid: Int32? { proc?.processIdentifier }

    /// Arranca (si hace falta) y llama a `cb` cuando esté listo (siempre en el hilo principal).
    func whenReady(_ cb: @escaping (Bool) -> Void) {
        if state == .ready { cb(true); return }
        waiters.append(cb)
        start()
    }

    func start() {
        guard proc == nil, state != .loading else { return }
        guard let bin = serverBinary() else { fail("Falta whisper-server. Instálalo con: brew install whisper-cpp"); return }
        guard let model = currentModelPath() else { fail("No hay ningún modelo descargado. Descarga uno en Ajustes."); return }
        guard modelLooksValid(model) else {
            fail("El modelo \((model as NSString).lastPathComponent) está dañado o incompleto. Bórralo y vuelve a descargarlo.")
            return
        }
        state = .loading
        generation += 1
        let gen = generation
        // Limpiar huérfanos y buscar puerto fuera del hilo principal.
        DispatchQueue.global(qos: .userInitiated).async {
            killOrphanServers()
            let port = freeLoopbackPort()
            DispatchQueue.main.async { self.launch(bin: bin, model: model, port: port, gen: gen) }
        }
    }

    private func launch(bin: String, model: String, port: Int, gen: Int) {
        guard gen == generation, state == .loading, proc == nil else { return }
        guard port > 0 else { fail("No encuentro un puerto libre en 127.0.0.1"); return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.currentDirectoryURL = supportDir
        p.arguments = ["-m", model, "--host", "127.0.0.1", "--port", "\(port)", "-l", "es",
                       "-t", "\(whisperThreads())",
                       // marca de Dicta (inofensiva: solo se usa con --convert) para reconocer huérfanos nuestros
                       "--tmp-dir", supportDir.path]
        FileManager.default.createFile(atPath: serverLog.path, contents: nil, attributes: [.posixPermissions: 0o600])
        if let fh = try? FileHandle(forWritingTo: serverLog) { p.standardOutput = fh; p.standardError = fh }
        p.standardInput = FileHandle.nullDevice
        p.qualityOfService = .userInteractive
        p.terminationHandler = { [weak self] ended in DispatchQueue.main.async { self?.died(ended) } }
        do { try p.run() } catch { fail("No pude arrancar el motor (whisper-server)"); return }
        proc = p
        self.port = port
        loadedModel = model
        startGuard(child: p.processIdentifier)
        poll(tries: 240, gen: gen)   // hasta 60 s para cargar el modelo
    }

    /// Para el motor. Las esperas pendientes fallan (salvo en un reinicio interno).
    func stop() { stop(keepWaiters: false) }

    private func stop(keepWaiters: Bool) {
        generation += 1
        idleTimer?.invalidate(); idleTimer = nil
        if let p = proc {
            proc = nil
            terminate(p)
        }
        stopGuard()
        state = .off
        if !keepWaiters { flush(false) }
    }

    func restartIfModelChanged() {
        guard proc != nil || state == .loading, let m = currentModelPath(), m != loadedModel else { return }
        stop(keepWaiters: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.start() }
    }

    /// Reinicia el temporizador de "liberar memoria".
    func touch() {
        idleTimer?.invalidate(); idleTimer = nil
        let mins = D.integer(forKey: K.unload)
        guard mins > 0, proc != nil else { return }
        idleTimer = Timer.scheduledTimer(withTimeInterval: Double(mins) * 60, repeats: false) { [weak self] _ in
            guard let s = self else { return }
            if s.inflight > 0 { s.touch() } else { s.stop() }
        }
    }

    private func fail(_ msg: String) {
        state = .failed(msg)
        flush(false)
    }

    private func died(_ ended: Process) {
        guard ended === proc else { return }      // un proceso viejo que ya habíamos parado
        proc = nil
        stopGuard()
        idleTimer?.invalidate(); idleTimer = nil
        let log = tail(of: serverLog)
        if log.contains("failed to load model") || log.contains("failed to initialize whisper context") {
            fail("El modelo está dañado o no es compatible. Bórralo y vuelve a descargarlo.")
            return
        }
        crashes += 1
        if crashes <= 5 {
            // Se reintenta solo; las esperas pendientes siguen esperando al nuevo arranque.
            state = .failed("El motor se cerró; reiniciando…")
            let bindFail = log.contains("couldn't bind") || log.contains("Address already in use")
            DispatchQueue.main.asyncAfter(deadline: .now() + (bindFail ? 0.2 : 2)) {
                if self.proc == nil, self.state != .loading { self.start() }
            }
        } else {
            fail("El motor se ha cerrado varias veces. Mira el registro del motor en Ajustes.")
        }
    }

    private func flush(_ ok: Bool) {
        let w = waiters; waiters = []
        w.forEach { $0(ok) }
    }

    private func poll(tries: Int, gen: Int) {
        guard gen == generation, proc != nil else { return }
        guard tries > 0 else {
            stop(keepWaiters: true)
            fail("El modelo tarda demasiado en cargar")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard gen == self.generation, let p = self.proc else { return }
            self.ping { ok in
                guard gen == self.generation else { return }
                guard ok else { self.poll(tries: tries - 1, gen: gen); return }
                let pid = p.processIdentifier, port = self.port
                DispatchQueue.global(qos: .userInitiated).async {
                    let mine = pidListens(pid, port: port)
                    let intruder = otherListener(port: port, excluding: pid)
                    DispatchQueue.main.async {
                        guard gen == self.generation else { return }
                        guard mine else { self.poll(tries: tries - 1, gen: gen); return }   // aún no es el nuestro
                        if intruder != nil {
                            // Otro programa se ha colgado de nuestro puerto: no le mandamos ni un byte.
                            self.stop(keepWaiters: true)
                            self.crashes += 1
                            if self.crashes <= 5 { self.start() }
                            else { self.fail("Otro programa está interceptando el puerto del motor") }
                            return
                        }
                        self.warmUp(gen: gen) {
                            guard gen == self.generation else { return }
                            self.crashes = 0
                            self.state = .ready
                            self.touch()
                            self.flush(true)
                        }
                    }
                }
            }
        }
    }

    private func ping(_ cb: @escaping (Bool) -> Void) {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!)
        r.timeoutInterval = 1
        session.dataTask(with: r) { _, resp, _ in
            DispatchQueue.main.async { cb((resp as? HTTPURLResponse) != nil) }
        }.resume()
    }

    /// Primera pasada en vacío: compila los shaders de Metal para que tu primer dictado vaya a tope.
    private func warmUp(gen: Int, _ done: @escaping () -> Void) {
        var s = [Float](repeating: 0, count: 16000)
        for i in 0..<s.count { s[i] = 0.01 * sin(Float(i) * 0.05) }
        send(wavData(s), language: "es", prompt: "") { _ in DispatchQueue.main.async { done() } }
    }

    // MARK: Transcribir

    /// `done` se llama una sola vez, en el hilo principal.
    func transcribe(_ wav: Data, language: String, prompt: String, done: @escaping (Result<String, Error>) -> Void) {
        inflight += 1
        touch()
        attempt(wav, language: language, prompt: prompt, retry: true) { [weak self] res in
            if let s = self { s.inflight = max(0, s.inflight - 1); s.touch() }
            done(res)
        }
    }

    private func attempt(_ wav: Data, language: String, prompt: String, retry: Bool,
                         done: @escaping (Result<String, Error>) -> Void) {
        whenReady { [weak self] ok in
            guard let s = self else { return }
            guard ok else {
                let msg: String
                if case .failed(let m) = s.state { msg = m } else { msg = "El motor no está disponible" }
                done(.failure(dictaError(msg))); return
            }
            guard let pid = s.pid else { done(.failure(dictaError("El motor no está disponible"))); return }
            let port = s.port
            DispatchQueue.global(qos: .userInitiated).async {
                // Comprobación barata en cada envío: el puerto sigue siendo de nuestro proceso.
                guard pidListens(pid, port: port) else {
                    DispatchQueue.main.async {
                        if retry { s.stop(keepWaiters: true); s.attempt(wav, language: language, prompt: prompt, retry: false, done: done) }
                        else { done(.failure(dictaError("El motor no responde"))) }
                    }
                    return
                }
                s.send(wav, language: language, prompt: prompt) { res in
                    DispatchQueue.main.async {
                        guard case .failure(let e) = res, retry else { done(res); return }
                        // Un reintento: si el motor se colgó, se reinicia; si murió, ya se está reiniciando.
                        let timedOut = (e as? URLError)?.code == .timedOut
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            if timedOut || (s.proc != nil && s.proc?.isRunning == false) { s.stop(keepWaiters: true) }
                            s.attempt(wav, language: language, prompt: prompt, retry: false, done: done)
                        }
                    }
                }
            }
        }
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

        // Tiempo máximo según lo que dura el audio (16 kHz, 16 bits): 30 s + 1,5× la duración, hasta 5 min.
        let audioSecs = Double(max(0, wav.count - 44)) / 32000
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/inference")!)
        r.httpMethod = "POST"
        r.timeoutInterval = min(300, 30 + audioSecs * 1.5)
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        r.httpBody = body
        session.dataTask(with: r) { data, resp, err in
            if let err = err { done(.failure(err)); return }
            if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
                done(.failure(dictaError("El motor devolvió un error (\(h.statusCode))"))); return
            }
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = obj["text"] as? String else {
                done(.failure(dictaError("Respuesta rara del motor"))); return
            }
            done(.success(text))
        }.resume()
    }

    // MARK: Vigilante (evita huérfanos si Dicta muere de golpe)

    private func startGuard(child: Int32) {
        stopGuard()
        let me = getpid()
        let g = Process()
        g.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Mientras Dicta ($1) viva, espera. Si el motor ($2) muere, termina. Si muere Dicta, mata el motor
        // (solo si ese pid sigue siendo un whisper-server: nunca un proceso ajeno que reutilice el pid).
        g.arguments = ["-c", """
        while kill -0 "$1" 2>/dev/null; do kill -0 "$2" 2>/dev/null || exit 0; sleep 3; done
        case "$(/bin/ps -o comm= -p "$2" 2>/dev/null)" in
          *whisper-server*) kill "$2" 2>/dev/null; sleep 3; kill -0 "$2" 2>/dev/null && kill -9 "$2" 2>/dev/null ;;
        esac
        """, "dicta-guard", "\(me)", "\(child)"]
        g.standardInput = FileHandle.nullDevice
        g.standardOutput = FileHandle.nullDevice
        g.standardError = FileHandle.nullDevice
        g.qualityOfService = .background
        if (try? g.run()) != nil { guardProc = g }
    }

    private func stopGuard() {
        if let g = guardProc, g.isRunning { g.terminate() }
        guardProc = nil
    }

    /// SIGTERM y, si a los 3 s sigue vivo, SIGKILL. Sin bloquear el hilo principal.
    private func terminate(_ p: Process) {
        guard p.isRunning else { return }
        let pid = p.processIdentifier
        p.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
            if p.isRunning { kill(pid, SIGKILL) }
        }
    }
}

// MARK: - Utilidades

private func dictaError(_ msg: String) -> NSError {
    NSError(domain: "Dicta", code: 2, userInfo: [NSLocalizedDescriptionKey: msg])
}

private func tail(of url: URL, bytes: Int = 16_384) -> String {
    guard let fh = try? FileHandle(forReadingFrom: url) else { return "" }
    defer { try? fh.close() }
    let end = (try? fh.seekToEnd()) ?? 0
    try? fh.seek(toOffset: end > UInt64(bytes) ? end - UInt64(bytes) : 0)
    return String(decoding: (try? fh.readToEnd()) ?? Data(), as: UTF8.self)
}

/// Hilos para whisper: los núcleos de rendimiento (en Intel, los físicos), entre 2 y 8.
/// En Apple Silicon el trabajo pesado va por Metal; más hilos solo calientan.
func whisperThreads() -> Int {
    let n = sysctlInt("hw.perflevel0.physicalcpu") ?? sysctlInt("hw.physicalcpu") ?? 4
    return min(8, max(2, n))
}

/// Pide al sistema un puerto TCP libre en 127.0.0.1 (bind al puerto 0) y lo suelta.
func freeLoopbackPort() -> Int {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return 0 }
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = 0
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    let ok = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, len) == 0 && getsockname(fd, $0, &len) == 0
        }
    }
    return ok ? Int(UInt16(bigEndian: addr.sin_port)) : 0
}

private func allPids() -> [pid_t] {
    let n = proc_listallpids(nil, 0)
    guard n > 0 else { return [] }
    var pids = [pid_t](repeating: 0, count: Int(n) + 64)
    let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    return got > 0 ? Array(pids.prefix(Int(got))) : []
}

private func bsdInfo(_ pid: pid_t) -> proc_bsdinfo? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
}

private func execPath(_ pid: pid_t) -> String {
    var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    let n = proc_pidpath(pid, &buf, UInt32(buf.count))
    return n > 0 ? String(cString: buf) : ""
}

/// Argumentos de un proceso (KERN_PROCARGS2). Solo funciona con procesos del mismo usuario.
private func processArgs(_ pid: pid_t) -> [String] {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
    var buf = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return [] }
    let argc = Int(buf.withUnsafeBytes { $0.load(as: Int32.self) })
    var i = 4
    while i < size && buf[i] != 0 { i += 1 }      // ruta del ejecutable
    while i < size && buf[i] == 0 { i += 1 }
    var args: [String] = []
    while args.count < argc && i < size {
        let s = i
        while i < size && buf[i] != 0 { i += 1 }
        args.append(String(decoding: buf[s..<i], as: UTF8.self))
        i += 1
    }
    return args
}

/// Mata whisper-server huérfanos que son claramente de Dicta: mismo usuario, su padre ya murió
/// (los ha adoptado launchd) y llevan la marca `--tmp-dir <carpeta de Dicta>` (o, de versiones
/// anteriores, `--port 8178` con un modelo de las carpetas de Dicta). Nunca toca procesos de otros
/// usuarios ni un whisper-server que el usuario haya lanzado a mano.
func killOrphanServers() {
    let uid = getuid()
    for pid in allPids() where pid > 1 {
        guard let bi = bsdInfo(pid), bi.pbi_uid == uid, bi.pbi_ppid == 1 else { continue }
        guard (execPath(pid) as NSString).lastPathComponent == "whisper-server" else { continue }
        let a = processArgs(pid)
        func value(_ flag: String) -> String? {
            guard let i = a.firstIndex(of: flag), i + 1 < a.count else { return nil }
            return a[i + 1]
        }
        let marked = value("--tmp-dir") == supportDir.path
        let legacy = value("--port") == "8178" && value("--host") == "127.0.0.1" &&
            (value("-m").map { $0.hasPrefix(modelsDir.path + "/") || $0.hasPrefix(supportDir.path + "/") } ?? false)
        guard marked || legacy else { continue }
        kill(pid, SIGTERM)
        for _ in 0..<20 where kill(pid, 0) == 0 { usleep(100_000) }
        if kill(pid, 0) == 0, (execPath(pid) as NSString).lastPathComponent == "whisper-server" { kill(pid, SIGKILL) }
    }
}

/// ¿Tiene `pid` un socket TCP escuchando en `port`?
func pidListens(_ pid: pid_t, port: Int) -> Bool {
    let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
    guard bytes > 0 else { return false }
    let stride = MemoryLayout<proc_fdinfo>.stride
    var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 16)
    let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
    guard got > 0 else { return false }
    let sz = Int32(MemoryLayout<socket_fdinfo>.size)
    for fd in fds.prefix(Int(got) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
        var si = socket_fdinfo()
        guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &si, sz) == sz,
              si.psi.soi_kind == Int32(SOCKINFO_TCP) else { continue }
        let tcp = si.psi.soi_proto.pri_tcp
        let lport = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)))
        if lport == port && tcp.tcpsi_state == Int32(TSI_S_LISTEN) { return true }
    }
    return false
}

/// Busca otro proceso del mismo usuario escuchando en `port` (p. ej. con SO_REUSEPORT para
/// robar las conexiones). Los de otros usuarios no pueden: macOS lo impide entre usuarios distintos.
func otherListener(port: Int, excluding: pid_t) -> pid_t? {
    let uid = getuid()
    for pid in allPids() where pid != excluding && pid > 0 {
        guard let bi = bsdInfo(pid), bi.pbi_uid == uid else { continue }
        if pidListens(pid, port: port) { return pid }
    }
    return nil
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
