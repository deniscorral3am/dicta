import Cocoa
import ApplicationServices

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
func textBeforeCursor() -> String? {
    let sys = AXUIElementCreateSystemWide()
    var focused: CFTypeRef?
    guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
          let f = focused, CFGetTypeID(f) == AXUIElementGetTypeID() else { return nil }
    let el = f as! AXUIElement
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

func paste(_ text: String) {
    let pb = NSPasteboard.general
    let saved: [NSPasteboardItem] = (pb.pasteboardItems ?? []).compactMap { item in
        let copy = NSPasteboardItem()
        var any = false
        for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t); any = true } }
        return any ? copy : nil
    }
    pb.clearContents()
    pb.setString(text, forType: .string)
    // marca para gestores de portapapeles: no guardar en su historial
    pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
    let changeAfterSet = pb.changeCount

    let src = CGEventSource(stateID: .combinedSessionState)
    let down = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true)
    let up = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false)
    down?.flags = .maskCommand; up?.flags = .maskCommand
    down?.post(tap: .cghidEventTap); up?.post(tap: .cghidEventTap)

    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
        guard pb.changeCount == changeAfterSet else { return }   // el usuario copió algo entretanto
        pb.clearContents()
        if !saved.isEmpty { pb.writeObjects(saved) }
    }
}
