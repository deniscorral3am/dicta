import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox

// MARK: - Micrófonos disponibles

struct InputDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

private func prop<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ def: T) -> T {
    var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var v = def
    var size = UInt32(MemoryLayout<T>.size)
    _ = withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, $0) }
    return v
}

func inputDevices() -> [InputDevice] {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
    var out: [InputDevice] = []
    for id in ids {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var s: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &s) == noErr, s > 0 else { continue }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(s), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &s, raw) == noErr else { continue }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        let channels = list.reduce(0) { $0 + Int($1.mNumberChannels) }
        guard channels > 0 else { continue }
        let name = prop(id, kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, "" as CFString) as String
        let uid = prop(id, kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, "" as CFString) as String
        out.append(InputDevice(id: id, uid: uid, name: name))
    }
    return out
}

// MARK: - Grabación (16 kHz mono, nivel en vivo)

func defaultInputDevice() -> AudioDeviceID {
    prop(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal, AudioDeviceID(0))
}

/// Graba del micro a 16 kHz mono.
///
/// - Todo lo que toca CoreAudio (crear el motor, arrancarlo, pararlo) va en una cola propia:
///   con AirPods/Bluetooth arrancar el micro tarda 1-2 s y el hilo principal nunca espera.
/// - Privacidad: el micro (y el punto naranja) solo está abierto entre `start()` y `stop()`.
///   `prewarm()` solo crea el motor, NO abre el micro.
/// - Si cambias de micro en caliente (AVAudioEngineConfigurationChange) sigue grabando con el nuevo.
/// - Límite de `maxSeconds`: al llegar, cierra el micro y avisa con `onLimit` (el audio se conserva).
final class Recorder {
    var onLevel: ((Float) -> Void)?                 // desde el hilo de audio
    var onError: ((String) -> Void)?                // en el hilo principal, si el micro falla al arrancar
    var onLimit: (() -> Void)?                      // en el hilo principal, al llegar a maxSeconds
    var maxSeconds: Double = 300                    // 5 min ≈ 19 MB

    private let q = DispatchQueue(label: "dicta.audio", qos: .userInitiated)
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!

    // solo en `q`
    private var engine: AVAudioEngine?
    private var engineUID = ""
    private var engineDefault: AudioDeviceID = 0
    private var stale = false
    private var ioRunning = false

    // compartido (lock)
    private let lock = NSLock()
    private var samples: [Float] = []
    private var peak: Float = 0
    private var session = 0
    private var accepting = false

    var running: Bool { lock.lock(); defer { lock.unlock() }; return accepting }

    init() {
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil) { [weak self] n in
            guard let s = self else { return }
            s.q.async { s.configChanged(n.object as AnyObject?) }
        }
    }

    /// Crea el motor de audio sin abrir el micro (el primer dictado arranca antes). No enciende el punto naranja.
    func prewarm() { q.async { [weak self] in _ = self?.makeEngine() } }

    // MARK: motor (en q)

    private func makeEngine() -> AVAudioEngine {
        var uid = D.string(forKey: K.mic) ?? ""
        let devs = inputDevices()
        let chosen = uid.isEmpty ? nil : devs.first(where: { $0.uid == uid })
        if chosen == nil { uid = "" }                               // el micro elegido no está → el del sistema
        let def = defaultInputDevice()
        if let e = engine, !stale, uid == engineUID, (!uid.isEmpty || def == engineDefault) { return e }
        if let old = engine { old.inputNode.removeTap(onBus: 0); old.stop() }
        let e = AVAudioEngine()
        if let dev = chosen, let au = e.inputNode.audioUnit {
            var id = dev.id
            AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        engine = e; engineUID = uid; engineDefault = def; stale = false
        return e
    }

    private func configChanged(_ obj: AnyObject?) {
        guard let e = engine, obj === e else { return }
        stale = true
        lock.lock(); let rec = accepting; let sid = session; lock.unlock()
        guard rec, ioRunning else { return }
        // cambio de micro en mitad del dictado: motor nuevo y seguimos grabando
        e.inputNode.removeTap(onBus: 0); e.stop(); ioRunning = false
        do { try startIO(sid) } catch { fail(sid, "Se perdió el micrófono") }
    }

    private func startIO(_ sid: Int) throws {
        var e = makeEngine()
        var fmt = e.inputNode.outputFormat(forBus: 0)
        if fmt.sampleRate == 0 || fmt.channelCount == 0 {          // dispositivo desaparecido → motor nuevo
            stale = true; e = makeEngine(); fmt = e.inputNode.outputFormat(forBus: 0)
        }
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else {
            throw NSError(domain: "Dicta", code: 1, userInfo: [NSLocalizedDescriptionKey: "No encuentro ningún micrófono"])
        }
        let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: fmt.sampleRate, channels: 1, interleaved: false)!
        let manualMix = fmt.commonFormat == .pcmFormatFloat32 && !fmt.isInterleaved
        guard let conv = AVAudioConverter(from: manualMix ? mono : fmt, to: target) else {
            throw NSError(domain: "Dicta", code: 2, userInfo: [NSLocalizedDescriptionKey: "Formato de micrófono no compatible"])
        }
        conv.downmix = true
        conv.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        e.inputNode.removeTap(onBus: 0)
        e.inputNode.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buf, _ in
            self?.process(buf, sid: sid, conv: conv, mono: manualMix ? mono : nil)
        }
        e.prepare()
        do { try e.start() } catch {
            e.inputNode.removeTap(onBus: 0)
            stale = true
            throw error
        }
        ioRunning = true
    }

    private func stopIO() {
        guard let e = engine else { return }
        e.inputNode.removeTap(onBus: 0)
        if ioRunning || e.isRunning { e.stop() }                  // stop (no pause): libera el micro y apaga el punto naranja
        ioRunning = false
    }

    private func fail(_ sid: Int, _ msg: String) {
        lock.lock(); let current = sid == session; if current { accepting = false }; lock.unlock()
        stopIO()
        guard current else { return }
        DispatchQueue.main.async { [weak self] in self?.onError?(msg) }
    }

    // MARK: API

    /// Empieza a grabar. No bloquea: el micro se abre en segundo plano.
    /// Lanza error al momento si no hay permiso o no hay ningún micrófono.
    func start() throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .denied, .restricted:
            throw NSError(domain: "Dicta", code: 3, userInfo: [NSLocalizedDescriptionKey: "Sin permiso de micrófono"])
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            throw NSError(domain: "Dicta", code: 4, userInfo: [NSLocalizedDescriptionKey: "Permite el micrófono y vuelve a probar"])
        default: break
        }
        if defaultInputDevice() == 0 {
            throw NSError(domain: "Dicta", code: 1, userInfo: [NSLocalizedDescriptionKey: "No encuentro ningún micrófono"])
        }
        lock.lock()
        session += 1
        let sid = session
        samples.removeAll(keepingCapacity: true)
        if samples.capacity > 16000 * 60 { samples = [] }           // no retener RAM de un dictado muy largo
        samples.reserveCapacity(16000 * 30)
        peak = 0
        accepting = true
        lock.unlock()
        q.async { [weak self] in
            guard let s = self else { return }
            s.lock.lock(); let current = sid == s.session && s.accepting; s.lock.unlock()
            guard current else { return }                           // ya se soltó la tecla antes de arrancar
            s.stopIO()
            do { try s.startIO(sid) } catch { s.fail(sid, (error as NSError).localizedDescription) }
            // si se soltó la tecla mientras arrancaba, cerrar ya
            s.lock.lock(); let still = sid == s.session && s.accepting; s.lock.unlock()
            if !still { s.stopIO() }
        }
    }

    private func process(_ buf: AVAudioPCMBuffer, sid: Int, conv: AVAudioConverter, mono: AVAudioFormat?) {
        lock.lock(); let ok = accepting && sid == session; lock.unlock()
        guard ok, buf.frameLength > 0 else { return }
        var input = buf
        if let mf = mono, let src = buf.floatChannelData {
            // mezcla a mono a la frecuencia original (sirve para estéreo y para interfaces de varios canales)
            let n = Int(buf.frameLength), ch = Int(buf.format.channelCount)
            guard let m = AVAudioPCMBuffer(pcmFormat: mf, frameCapacity: buf.frameLength), let d = m.floatChannelData?[0] else { return }
            m.frameLength = buf.frameLength
            if ch == 1 {
                d.update(from: src[0], count: n)
            } else {
                let g = 1 / Float(ch)
                for i in 0..<n {
                    var acc: Float = 0
                    for c in 0..<ch { acc += src[c][i] }
                    d[i] = acc * g
                }
            }
            input = m
        }
        let cap = AVAudioFrameCount(Double(input.frameLength) * 16000 / input.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else { return }
        var fed = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return input
        }
        let n = Int(out.frameLength)
        guard err == nil, n > 0, let p = out.floatChannelData?[0] else { return }
        var sum: Float = 0
        for i in 0..<n { sum += p[i] * p[i] }
        let rms = sqrt(sum / Float(n))
        let limit = Int(maxSeconds * 16000)
        var hitLimit = false
        lock.lock()
        if accepting && sid == session {
            let room = max(0, limit - samples.count)
            samples.append(contentsOf: UnsafeBufferPointer(start: p, count: min(n, room)))
            if rms > peak { peak = rms }
            if samples.count >= limit { accepting = false; hitLimit = true }
        }
        lock.unlock()
        onLevel?(rms)
        if hitLimit {
            q.async { [weak self] in self?.stopIO() }                // cierra el micro aunque nadie suelte la tecla
            DispatchQueue.main.async { [weak self] in self?.onLimit?() }
        }
    }

    /// Para de grabar y devuelve el audio (16 kHz mono). No bloquea: el micro se cierra en segundo plano.
    func stop() -> (samples: [Float], peak: Float) {
        lock.lock()
        accepting = false
        session += 1                                                // descarta buffers que lleguen tarde
        let out = (samples, peak)
        samples.removeAll(keepingCapacity: false)                   // devuelve la RAM
        peak = 0
        lock.unlock()
        q.async { [weak self] in self?.stopIO() }
        return out
    }
}

// MARK: - Recorte de silencios + normalización (menos audio = transcripción más rápida y sin inventos)

func trimAndNormalize(_ s: [Float], peak: Float) -> [Float] {
    let frame = 320 // 20 ms
    guard s.count > frame * 4 else { return s }
    let thr = max(0.006, peak * 0.07)
    var energies: [Float] = []
    energies.reserveCapacity(s.count / frame + 1)
    var i = 0
    while i < s.count {
        let end = min(i + frame, s.count)
        var sum: Float = 0
        for j in i..<end { sum += s[j] * s[j] }
        energies.append(sqrt(sum / Float(end - i)))
        i = end
    }
    guard let first = energies.firstIndex(where: { $0 > thr }),
          let last = energies.lastIndex(where: { $0 > thr }) else { return s }
    let pad = 12 // 240 ms
    let a = max(0, (first - pad) * frame)
    let b = min(s.count, (last + pad + 1) * frame)
    var out = Array(s[a..<b])
    // normaliza a ~-3 dBFS si viene muy bajo
    var mx: Float = 0
    for v in out { mx = max(mx, abs(v)) }
    if mx > 0.0001 && mx < 0.5 {
        let g = min(8, 0.7 / mx)
        for k in 0..<out.count { out[k] *= g }
    }
    return out
}

func wavData(_ s: [Float], rate: Int = 16000) -> Data {
    var d = Data(capacity: 44 + s.count * 2)
    func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
    func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
    let bytes = UInt32(s.count * 2)
    d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes)
    d.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(1)
    u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
    d.append(contentsOf: Array("data".utf8)); u32(bytes)
    var pcm = [Int16](repeating: 0, count: s.count)
    for i in 0..<s.count { pcm[i] = Int16(max(-1, min(1, s[i])) * 32767) }
    pcm.withUnsafeBufferPointer { d.append(Data(buffer: $0)) }
    return d
}
