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

final class Recorder {
    private var engine: AVAudioEngine?
    private var engineUID = ""
    private var converter: AVAudioConverter?
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private var samples: [Float] = []
    private var peak: Float = 0
    private let lock = NSLock()
    private(set) var running = false
    private var stale = false
    var onLevel: ((Float) -> Void)?

    init() {
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            self?.stale = true
        }
    }

    /// Prepara el motor de audio sin abrir el micro (arranque más rápido al pulsar Fn).
    func prewarm() { _ = makeEngine() }

    private func makeEngine() -> AVAudioEngine {
        let uid = D.string(forKey: K.mic) ?? ""
        if let e = engine, !stale, uid == engineUID { return e }
        let e = AVAudioEngine()
        if !uid.isEmpty, let dev = inputDevices().first(where: { $0.uid == uid }), let au = e.inputNode.audioUnit {
            var id = dev.id
            AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        engine = e; engineUID = uid; stale = false
        return e
    }

    func start() throws {
        lock.lock(); samples.removeAll(keepingCapacity: true); samples.reserveCapacity(16000 * 30); peak = 0; lock.unlock()
        var e = makeEngine()
        var fmt = e.inputNode.outputFormat(forBus: 0)
        if fmt.sampleRate == 0 || fmt.channelCount == 0 {          // dispositivo desaparecido → motor nuevo
            stale = true; e = makeEngine(); fmt = e.inputNode.outputFormat(forBus: 0)
        }
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else {
            throw NSError(domain: "Dicta", code: 1, userInfo: [NSLocalizedDescriptionKey: "No encuentro ningún micrófono"])
        }
        converter = AVAudioConverter(from: fmt, to: target)
        e.inputNode.removeTap(onBus: 0)
        e.inputNode.installTap(onBus: 0, bufferSize: 512, format: fmt) { [weak self] buf, _ in self?.process(buf) }
        e.prepare()
        do { try e.start() } catch {
            stale = true
            throw error
        }
        running = true
    }

    private func process(_ buf: AVAudioPCMBuffer) {
        guard let conv = converter else { return }
        let cap = AVAudioFrameCount(Double(buf.frameLength) * 16000 / buf.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else { return }
        var fed = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return buf
        }
        let n = Int(out.frameLength)
        guard n > 0, let p = out.floatChannelData?[0] else { return }
        var sum: Float = 0
        for i in 0..<n { sum += p[i] * p[i] }
        let rms = sqrt(sum / Float(n))
        lock.lock()
        samples.append(contentsOf: UnsafeBufferPointer(start: p, count: n))
        if rms > peak { peak = rms }
        lock.unlock()
        onLevel?(rms)
    }

    func stop() -> (samples: [Float], peak: Float) {
        if running, let e = engine {
            e.inputNode.removeTap(onBus: 0)
            e.stop()
            running = false
        }
        lock.lock(); defer { lock.unlock() }
        return (samples, peak)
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
