import Cocoa
import ApplicationServices
import Carbon

// MARK: - Limpieza del texto

private let hallucinations = ["subtítulos realizados por", "subtitulos realizados por", "amara.org", "gracias por ver",
                              "suscríbete", "thanks for watching", "[blank_audio]", "(música)", "[música]", "♪",
                              "subtítulos por la comunidad", "¡gracias!"]

private func regex(_ p: String) -> NSRegularExpression? { try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) }

private func replaceAll(_ s: String, _ pattern: String, _ with: String) -> String {
    guard let r = regex(pattern) else { return s }
    return r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: with)
}

func loadReplacements() -> [(String, String)] {
    guard let txt = try? String(contentsOf: replFile, encoding: .utf8) else { return [] }
    var out: [(String, String)] = []
    for raw in txt.components(separatedBy: .newlines) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") { continue }
        for sep in ["→", "->", "=>", "="] {
            let parts = line.components(separatedBy: sep)
            if parts.count >= 2 {
                let a = parts[0].trimmingCharacters(in: .whitespaces)
                let b = parts.dropFirst().joined(separator: sep).trimmingCharacters(in: .whitespaces)
                if !a.isEmpty { out.append((a, b)) }
                break
            }
        }
    }
    return out
}

func capitalizeFirst(_ s: String) -> String {
    guard let f = s.first else { return s }
    return f.uppercased() + s.dropFirst()
}

func clean(_ raw: String) -> String {
    var t = raw.replacingOccurrences(of: "\n", with: " ")
    t = replaceAll(t, "\\s{2,}", " ").trimmingCharacters(in: .whitespacesAndNewlines)
    let low = t.lowercased()
    if t.count < 80 && hallucinations.contains(where: { low.contains($0) }) { return "" }
    if t.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)).isEmpty { return "" }

    // muletillas
    t = replaceAll(t, "(^|\\s)(eh+|em+|ehm+|mm+|uhm+)[,.]?(?=\\s|$)", "$1")
    t = replaceAll(t, "\\s{2,}", " ")

    // comandos de voz
    if D.bool(forKey: K.voiceCmds) {
        t = replaceAll(t, ",?\\s*\\b(nuevo párrafo|nuevo parrafo)\\b[,.]?\\s*", "\n\n")
        t = replaceAll(t, "[,.]?\\s*\\b(punto y aparte)\\b[,.]?\\s*", ".\n")
        t = replaceAll(t, ",?\\s*\\b(nueva línea|nueva linea|salto de línea|salto de linea)\\b[,.]?\\s*", "\n")
        t = replaceAll(t, "\\s*\\b(abre interrogación)\\b\\s*", " ¿")
        t = replaceAll(t, "\\s*\\b(cierra interrogación)\\b\\s*", "? ")
        // mayúscula después de salto de línea
        var out = ""
        var cap = false
        for ch in t {
            if cap && ch.isLetter { out += ch.uppercased(); cap = false; continue }
            if ch == "\n" { cap = true } else if !ch.isWhitespace && !"¿¡".contains(ch) { cap = false }
            out.append(ch)
        }
        t = out
    }

    // reemplazos del usuario (palabra completa, sin importar mayúsculas)
    for (a, b) in loadReplacements() {
        let p = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: a) + "(?![\\p{L}\\p{N}])"
        t = replaceAll(t, p, NSRegularExpression.escapedTemplate(for: b))
    }

    // quitar el punto final en mensajes cortos (estilo chat)
    if D.bool(forKey: K.dropPeriod), t.hasSuffix("."), !t.hasSuffix("..."),
       t.dropLast().filter({ ".!?".contains($0) }).isEmpty, t.split(separator: " ").count <= 15 {
        t.removeLast()
    }
    return t.trimmingCharacters(in: .whitespaces)
}

// MARK: - Espaciado inteligente (mira qué hay antes del cursor)

/// Los 2 caracteres antes del cursor en la app activa. nil si la app no lo permite.
/// Se puede llamar desde cualquier hilo (main.swift lo llama fuera del principal).
func textBeforeCursor() -> String? {
    let sys = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(sys, 0.25)   // una app colgada no nos tiene esperando 6 s
    var focused: CFTypeRef?
    guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
          let f = focused, CFGetTypeID(f) == AXUIElementGetTypeID() else { return nil }
    let el = f as! AXUIElement
    AXUIElementSetMessagingTimeout(el, 0.25)
    var rangeRef: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
          let rr = rangeRef, CFGetTypeID(rr) == AXValueGetTypeID() else { return nil }
    var range = CFRange()
    guard AXValueGetValue(rr as! AXValue, .cfRange, &range) else { return nil }
    if range.location <= 0 { return "" }
    let start = max(0, range.location - 2)
    var r = CFRange(location: start, length: range.location - start)
    if let v = AXValueCreate(.cfRange, &r) {
        var str: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(el, kAXStringForRangeParameterizedAttribute as CFString, v, &str) == .success,
           let s = str as? String { return s }
    }
    var val: CFTypeRef?
    if AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &val) == .success, let s = val as? String {
        let ns = s as NSString
        guard range.location <= ns.length else { return nil }
        return ns.substring(with: NSRange(location: start, length: range.location - start))
    }
    return nil
}

func smartJoin(_ text: String, before: String?) -> String {
    guard D.bool(forKey: K.smartSpacing), let before = before, !text.isEmpty else { return text }
    var t = text
    let last = before.last
    let sentenceStart = before.isEmpty || last == "\n" ||
        (before.trimmingCharacters(in: .whitespaces).last.map { ".!?¿¡:".contains($0) } ?? false)
    if !sentenceStart, let f = t.first, f.isUppercase {
        // baja la mayúscula solo si es una palabra normal (no siglas ni nombres del diccionario)
        let firstWord = String(t.prefix { $0.isLetter })
        let vocab = ((try? String(contentsOf: vocabFile, encoding: .utf8)) ?? "").lowercased()
        let isAcronym = firstWord.count > 1 && firstWord == firstWord.uppercased()
        if !isAcronym && firstWord.count > 0 && !vocab.contains(firstWord.lowercased()) && firstWord != "Yo" {
            t = f.lowercased() + t.dropFirst()
        }
    }
    if let l = last, !l.isWhitespace, !"([{¿¡\"'".contains(l), let f = t.first, !",.;:!?)".contains(f) {
        t = " " + t
    }
    return t
}

// MARK: - Pegado (respeta lo que tenías copiado)

/// Marca que llevan los eventos de teclado que fabrica Dicta: el tap los ignora
/// (si no, el ⌘V sintético cancelaría un dictado que acabas de empezar).
let dictaSyntheticMark: Int64 = 0x4449_4354   // "DICT"

enum PasteResult { case pasted, secureField }

/// Lo que había en tu portapapeles antes del primer pegado aún sin restaurar.
/// Si dos dictados se pegan seguidos, el segundo no "guarda" el texto del primero como si fuera tuyo.
private var pendingSaved: [NSPasteboardItem]?
private var pendingChange = -1
private var pasteGeneration = 0

private func snapshot(_ pb: NSPasteboard) -> [NSPasteboardItem] {
    (pb.pasteboardItems ?? []).compactMap { item in
        let copy = NSPasteboardItem()
        var any = false
        for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t); any = true } }
        return any ? copy : nil
    }
}

/// ¿El foco está en un campo de contraseña?
/// OJO: no se mira IsSecureEventInputEnabled() global: 1Password, la entrada segura del Terminal y otras apps
/// la dejan activa y Dicta no pegaría nunca. Solo cuenta el elemento enfocado.
func secureInputActive() -> Bool {
    let sys = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(sys, 0.2)
    var focused: CFTypeRef?
    guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
          let f = focused, CFGetTypeID(f) == AXUIElementGetTypeID() else { return false }
    let el = f as! AXUIElement
    AXUIElementSetMessagingTimeout(el, 0.2)
    let secure = kAXSecureTextFieldSubrole as String
    var sub: CFTypeRef?
    if AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &sub) == .success,
       let s = sub as? String, s == secure { return true }
    var role: CFTypeRef?
    if AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &role) == .success,
       let r = role as? String, r == secure { return true }     // algunas apps lo ponen como rol
    return false
}

/// Tecla que escribe `ch` con ⌘ pulsado en la distribución actual (AZERTY, Dvorak, Dvorak-QWERTY⌘, ruso…).
/// Debe llamarse en el hilo principal (Text Input Sources).
func keyCode(for ch: Character) -> CGKeyCode? {
    let target = String(ch).lowercased()
    func search(_ srcU: Unmanaged<TISInputSource>?) -> CGKeyCode? {
        guard let src = srcU?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        let kbType = UInt32(LMGetKbdType())
        // Primero con ⌘ (así funcionan las distribuciones "… - QWERTY ⌘"), luego sin modificadores.
        for mods in [UInt32((cmdKey >> 8) & 0xFF), 0] {
            for code in 0..<128 {
                var dead: UInt32 = 0
                var len = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let st = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), mods, kbType,
                                        OptionBits(1 << kUCKeyTranslateNoDeadKeysBit), &dead, 4, &len, &chars)
                if st == noErr, len == 1, String(utf16CodeUnits: chars, count: 1).lowercased() == target {
                    return CGKeyCode(code)
                }
            }
        }
        return nil
    }
    return search(TISCopyCurrentKeyboardLayoutInputSource()) ?? search(TISCopyCurrentASCIICapableKeyboardLayoutInputSource())
}

/// Pega `text` donde esté el cursor con un ⌘V sintético y luego te devuelve tu portapapeles.
/// En campos de contraseña no pega: deja el texto copiado (oculto a los gestores de portapapeles).
@discardableResult
func paste(_ text: String) -> PasteResult {
    let pb = NSPasteboard.general
    let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    if secureInputActive() {
        // No escribimos nada en un campo seguro. Si ya teníamos tu portapapeles guardado, se da por perdido
        // el restaurado (lo nuevo que copias ahora manda).
        pasteGeneration += 1
        pendingSaved = nil; pendingChange = -1
        pb.clearContents()
        pb.setString(text, forType: .string)
        pb.setData(Data(), forType: transient)
        pb.setData(Data(), forType: concealed)
        return .secureField
    }

    // Tu portapapeles: si aún hay un restaurado pendiente y nadie ha copiado nada, el bueno es ese.
    let saved: [NSPasteboardItem]
    if let p = pendingSaved, pb.changeCount == pendingChange { saved = p } else { saved = snapshot(pb) }

    pb.clearContents()
    pb.setString(text, forType: .string)
    // marca para gestores de portapapeles: no guardar en su historial
    pb.setData(Data(), forType: transient)
    let changeAfterSet = pb.changeCount
    pendingSaved = saved; pendingChange = changeAfterSet
    pasteGeneration += 1
    let gen = pasteGeneration

    // Fuente privada + flags SOLO ⌘: si Fn u Opción siguen pulsadas físicamente no se cuelan
    // y el ⌘V no se convierte en otro atajo. Se publica a nivel de sesión (no HID) para que el
    // sistema no le sume el estado real de las modificadoras.
    let v = keyCode(for: "v") ?? 9
    let src = CGEventSource(stateID: .privateState)
    if let down = CGEvent(keyboardEventSource: src, virtualKey: v, keyDown: true),
       let up = CGEvent(keyboardEventSource: src, virtualKey: v, keyDown: false) {
        for e in [down, up] {
            e.flags = .maskCommand
            e.setIntegerValueField(.eventSourceUserData, value: dictaSyntheticMark)
        }
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
    }

    // Hay apps lentas (Electron, Java) que leen el portapapeles tarde: margen de 0,8 s.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
        guard gen == pasteGeneration else { return }              // otro pegado posterior se encarga
        pendingSaved = nil; pendingChange = -1
        guard pb.changeCount == changeAfterSet else { return }   // el usuario copió algo entretanto
        pb.clearContents()
        if !saved.isEmpty { pb.writeObjects(saved) }
    }
    return .pasted
}
