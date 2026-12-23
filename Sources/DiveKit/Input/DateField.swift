import AppKit
import ApplicationServices

/// A date or time field of a web page (input type date, time, datetime-local or month). The browser draws it as small
/// parts, a day, a month, a year, hours…, in the order of its own language. No part takes text, only digits: a date is
/// typed part by part, then read back.
@MainActor struct DateField {
    enum Kind: String {
        case day, month, year, hour, hour12, minute, second, half
        var title: String { self == .hour12 ? "hour" : self == .half ? "AM/PM" : rawValue }
    }
    /// What Accessibility says of one part.
    struct Part: Equatable {
        let name: String
        let low: Double
        let high: Double
    }
    /// A date, a time or both, as said in a write. `clear`: false for "2:30", which could be in the morning or in the afternoon.
    struct Moment: Equatable {
        var day: Int?, month: Int?, year: Int?, hour: Int?, minute: Int?, second: Int?
        var clear = true
        var hasDate: Bool { day != nil || month != nil || year != nil }
    }
    enum Plan: Equatable { case set([Int: Int]), refuse(String) }

    let pid: pid_t
    let window: AXUIElement?
    let refs: [AXUIElement]
    let kinds: [Kind]
    let wanted: [Int: Int]

    // MARK: what each part is

    private nonisolated static let names: [(Kind, [String])] = [
        (.day, ["day", "jour", "tag", "dia", "giorno", "dag"]), (.month, ["month", "mois", "monat", "mes", "mese", "maand"]),
        (.year, ["year", "annee", "jahr", "ano", "anno", "jaar"]), (.hour, ["hour", "hours", "heure", "heures", "stunden", "horas", "ore", "uur"]),
        (.minute, ["minute", "minutes", "minuten", "minutos", "minuti", "minuut"]),
        (.second, ["second", "seconds", "seconde", "secondes", "sekunden", "segundos", "secondi", "seconden"]), (.half, ["am"]),
    ]

    /// Nil when these are not the parts of one date or time: two steppers of a shop, for example.
    nonisolated static func kinds(_ parts: [Part]) -> [Kind]? {
        var found: [Kind] = []
        let dated = parts.contains { $0.high > 1000 || $0.high == 31 }
        for part in parts {
            let words = Set(plain(part.name).split { !$0.isLetter }.map(String.init))
            var kind = names.first { !words.isDisjoint(with: $0.1) }?.0
            if kind == nil {
                switch (part.low, part.high) {
                case (_, 1001...): kind = .year
                case (1, 31): kind = .day
                case (1, 12): kind = dated && !found.contains(.month) ? .month : .hour12
                case (0, 23): kind = .hour
                case (0, 59): kind = found.contains(.minute) ? .second : .minute
                case (1, 2): kind = .half
                default: return nil
                }
            }
            if kind == .hour, part.high <= 12 { kind = .hour12 }
            guard let kind, !found.contains(kind) else { return nil }
            found.append(kind)
        }
        let time = found.contains(.minute) && (found.contains(.hour) || found.contains(.hour12) && found.contains(.half))
        return found.contains(.month) && found.contains(.year) || time ? found : nil
    }

    // MARK: what to type in them

    private nonisolated static func plain(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().replacingOccurrences(of: "\u{202f}", with: " ")
            .replacingOccurrences(of: "\u{a0}", with: " ")
    }

    private nonisolated static func match(_ pattern: String, _ s: String) -> (groups: [String?], rest: String)? {
        let all = NSRange(s.startIndex..., in: s)
        guard let regex = try? NSRegularExpression(pattern: pattern), let m = regex.firstMatch(in: s, range: all), let whole = Range(m.range, in: s)
        else { return nil }
        return (
            (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } },
            s.replacingCharacters(in: whole, with: " ")
        )
    }

    private nonisolated static let months = [
        ["january", "janvier"], ["february", "fevrier"], ["march", "mars"], ["april", "avril"], ["may", "mai"], ["june", "juin"],
        ["july", "juillet"], ["august", "aout"], ["september", "septembre"], ["october", "octobre"], ["november", "novembre"], ["december", "decembre"],
    ]
    private nonisolated static func month(_ word: String?) -> Int? {
        guard let word, word.count >= 3 else { return nil }
        let hits = months.indices.filter { i in months[i].contains { $0.hasPrefix(word) } }
        return hits.count == 1 ? hits[0] + 1 : nil
    }

    /// Nil: no date or time in it, or something else as well. `dayFirst`: the order of the field, for 03/05/2027.
    nonisolated static func read(_ text: String, dayFirst: Bool) -> Moment? {
        var s = plain(text).trimmingCharacters(in: .whitespacesAndNewlines), at = Moment()
        let half = #"\s*(a\.?m\.?|p\.?m\.?)(?![a-z0-9])"#
        let start = #"(?<![\d/.:-])(\d{1,2})"#
        let minutes = #"\s*(?::|h(?:eures?)?)\s*([0-5]\d)(?::([0-5]\d))?(?:\.\d+)?"#
        for (pattern, shift) in [
            (start + minutes + "(?:" + half + ")?(?![a-z0-9:])", 0), (start + half, 2), (start + #"\s*h(?:eures?)?(?![a-z0-9])"#, 3),
        ] {
            guard let (g, rest) = match(pattern, s) else { continue }
            var hour = Int(g[1] ?? "") ?? 99
            let mark = shift == 0 ? g[4] : shift == 2 ? g[2] : nil
            if let mark {
                guard (1...12).contains(hour) else { return nil }
                hour = hour % 12 + (mark.hasPrefix("p") ? 12 : 0)
            }
            guard hour < 24 else { return nil }
            (at.hour, at.minute, at.second) = (hour, shift == 0 ? Int(g[2] ?? "") : 0, shift == 0 ? g[3].flatMap { Int($0) } : nil)
            at.clear =
                mark != nil || hour == 0 || hour > 12 || g[1]?.hasPrefix("0") == true || g[0]?.contains("h") == true
                || rest.range(of: #"\dt "#, options: .regularExpression) != nil
            s = rest
            break
        }
        func number(_ s: String?) -> Int? { s.flatMap { Int($0) } }
        if let (g, rest) = match(#"(?<!\d)(\d{4})[-/.](\d{1,2})(?:[-/.](\d{1,2}))?(?!\d)"#, s) {
            (at.year, at.month, at.day, s) = (number(g[1]), number(g[2]), number(g[3]), rest)
        } else if let (g, rest) = match(#"(?<!\d)(\d{1,2})[-/. ](\d{1,2})[-/. ](\d{4}|\d{2})(?!\d)"#, s), let a = number(g[1]), let b = number(g[2]) {
            let days = dayFirst && b <= 12 || a > 12
            (at.day, at.month, at.year, s) = (days ? a : b, days ? b : a, number(g[3]).map { $0 < 100 ? 2000 + $0 : $0 }, rest)
        } else if let (g, rest) = match(#"(?<!\d)(\d{1,2})[-/.](\d{4})(?!\d)"#, s) {
            (at.month, at.year, s) = (number(g[1]), number(g[2]), rest)
        } else if let (g, rest) = match(#"(?<!\d)(\d{1,2})(?:er|st|nd|rd|th)?\s+(?:of\s+)?([a-z]{3,})\b\.?,?(?:\s+(\d{4}))?"#, s), let m = month(g[2]) {
            (at.day, at.month, at.year, s) = (number(g[1]), m, number(g[3]), rest)
        } else if let (g, rest) = match(#"\b([a-z]{3,})\.?\s+(\d{1,2})(?:st|nd|rd|th)?(?!\d)(?:,?\s+(\d{4}))?"#, s), let m = month(g[1]) {
            (at.day, at.month, at.year, s) = (number(g[2]), m, number(g[3]), rest)
        } else if let (g, rest) = match(#"\b([a-z]{3,})\.?\s+(\d{4})(?!\d)"#, s), let m = month(g[1]) {
            (at.month, at.year, s) = (m, number(g[2]), rest)
        }
        // A figure left over: this was not only a date and a time.
        guard at != Moment(), !s.contains(where: \.isNumber) else { return nil }
        return at
    }

    nonisolated static let unclear = "Nothing typed: this field takes a date or a time only. Write it whole, like 2026-12-24 or 14:30."
    nonisolated static let halfDay = "Nothing typed: say AM or PM, or write the time like 14:30."

    /// The number of each part to type, by its place. `at`: the part that has the focus, for a write of that part alone.
    nonisolated static func plan(_ text: String, parts: [Part], kinds: [Kind], at focused: Int?) -> Plan {
        let s = plain(text).trimmingCharacters(in: .whitespacesAndNewlines)
        let place = Dictionary(uniqueKeysWithValues: kinds.enumerated().map { ($1, $0) })
        let digits = !s.isEmpty && s.allSatisfy { $0.isASCII && $0.isNumber }, dates = kinds.filter { [.day, .month, .year].contains($0) }
        var values: [Kind: Int] = [:]
        if ["am", "pm", "a", "p"].contains(s), place[.half] != nil {
            values[.half] = s.hasPrefix("a") ? 1 : 2
        } else if digits, let focused, kinds[focused] != .half, let n = Int(s), kinds[focused] == .year ? s.count == 4 : s.count <= 2 {
            values[kinds[focused]] = n
        } else {
            var words = s, digits = digits
            let dayFirst = (place[.day] ?? 0) < (place[.month] ?? 1)
            if digits, s.count == 8, dates.count == 3 {
                // 24122026, or 20261224.
                let a = s.map(String.init), last = Int(a[4...].joined()) ?? 0
                words =
                    (1900...2200).contains(last)
                    ? "\(a[0])\(a[1])/\(a[2])\(a[3])/\(last)" : "\(a[0...3].joined())-\(a[4])\(a[5])-\(a[6])\(a[7])"
            }
            if let (g, rest) = match(#"^(\d{8})?(\d{2})(\d{2})\s*(am|pm)?$"#, s), rest == " ", g[1] == nil ? dates.isEmpty : place[.minute] != nil {
                // 0930AM, 122420260230PM: as on a keyboard.
                let day = (g[1] ?? "").enumerated().map { $0 == 2 || $0 == 4 ? "/\($1)" : "\($1)" }.joined()
                words = day + " \(g[2]!):\(g[3]!) " + (g[4] ?? "")
                digits = true
            }
            guard var at = read(words, dayFirst: dayFirst) else { return .refuse(unclear) }
            if digits { at.clear = true }
            if place[.half] != nil, at.hour != nil, !at.clear { return .refuse(halfDay) }
            if at.hasDate && dates.isEmpty || at.hour != nil && place[.minute] == nil || at.day != nil && place[.day] == nil { return .refuse(unclear) }
            if at.hasDate, at.month == nil || at.day == nil && place[.day] != nil { return .refuse(unclear) }
            if at.hasDate, at.year == nil { return .refuse("Nothing typed: write the date with its year.") }
            if let d = at.day, let m = at.month, let y = at.year {
                let parts = DateComponents(year: y, month: m, day: d)
                guard parts.isValidDate(in: Calendar(identifier: .gregorian)) else { return .refuse("Nothing typed: there is no such day.") }
            }
            (values[.day], values[.month], values[.year], values[.minute]) = (at.day, at.month, at.year, at.minute)
            if place[.second] != nil, at.hour != nil { values[.second] = at.second ?? 0 }
            if let hour = at.hour {
                if place[.hour12] != nil { (values[.hour12], values[.half]) = ((hour + 11) % 12 + 1, hour < 12 ? 1 : 2) } else { values[.hour] = hour }
            }
        }
        var set: [Int: Int] = [:]
        for (kind, n) in values {
            guard let i = place[kind] else { return .refuse(unclear) }
            guard Double(n) >= parts[i].low, Double(n) <= parts[i].high else {
                return .refuse("Nothing typed: the \(kind.title) in this field goes from \(Int(parts[i].low)) to \(Int(parts[i].high)).")
            }
            set[i] = n
        }
        return .set(set)
    }

    /// The keys that type `n` in a part.
    nonisolated static func keys(_ kind: Kind, _ n: Int) -> [String] {
        switch kind {
        case .half: [n == 1 ? "a" : "p"]
        case .year: String(format: "%04d", n).map(String.init)
        default: String(format: "%02d", n).map(String.init)
        }
    }

    /// What the field holds, for the report: the model sees at once a day and a month taken for each other.
    nonisolated static func receipt(_ values: [Int?], kinds: [Kind], typed: Set<Int>) -> String {
        var held: [String] = [], empty: [String] = []
        for (i, kind) in kinds.enumerated() {
            // Nothing in it, or zero: Accessibility gives the same number.
            guard let n = values[i], n != 0 || typed.contains(i) else { empty.append(kind.title); continue }
            held.append(kind == .half ? (n == 1 ? "AM" : "PM") : "\(kind.title) \(n)")
        }
        let missing = empty.isEmpty ? "" : " Still to fill: \(empty.joined(separator: ", "))."
        return "The field has \(held.joined(separator: ", ")).\(missing)"
    }

    // MARK: on the screen

    /// Nil: no such field has the focus, the usual path decides.
    static func prepare(_ command: Command, intent: FieldText.Intent) async throws -> Self? {
        let text: String
        switch command {
        case .type(let s), .typeReplacing(let s), .typeAppending(let s): text = s
        default: return nil
        }
        guard let pid = intent.pid, let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == pid,
            Browser.frontmostIsBrowser || WebShell.of(app) != nil
        else { return nil }
        let started = ProcessInfo.processInfo.systemUptime
        var focused: AXUIElement?, field: (refs: [AXUIElement], parts: [Part], kinds: [Kind])?
        // The browser reports the focus a moment after the click.
        while true {
            focused = focus(pid)
            if let focused, AXTarget.textRoles.contains(AXRead.string(focused, kAXRoleAttribute)) { return nil }
            field = focused.flatMap(around)
            if field != nil || intent.point == nil || ProcessInfo.processInfo.systemUptime - started > 0.3 { break }
            try await Task.sleep(nanoseconds: 60_000_000)
        }
        // A click on the field's own button opens its little calendar, and the focus goes there.
        if field == nil, let point = intent.point { field = AXTarget.element(at: point, pid: pid).flatMap { around($0.ref) } }
        guard let field else { return nil }
        if let point = intent.point {
            let frame = field.refs.compactMap(AXRead.rect).reduce(CGRect.null) { $0.union($1) }
            guard frame.insetBy(dx: -60, dy: -14).contains(point) else { return nil }
        }
        let at = focused.flatMap { f in field.refs.firstIndex { CFEqual($0, f) } }
        switch plan(text, parts: field.parts, kinds: field.kinds, at: at) {
        case .refuse(let why): throw InputError(why)
        case .set(let wanted):
            guard wanted.keys.allSatisfy({ AXRead.attr(field.refs[$0], kAXEnabledAttribute) as? Bool != false }) else {
                throw InputError(WriteEvidence.blocked)
            }
            return Self(
                pid: pid, window: AXRead.node(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute), refs: field.refs, kinds: field.kinds,
                wanted: wanted)
        }
    }

    private static func focus(_ pid: pid_t) -> AXUIElement? {
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.045)
        return AXRead.node(root, kAXFocusedUIElementAttribute)
    }

    /// The date or time field that `element` is a part of, or that it frames.
    private static func around(_ element: AXUIElement) -> (refs: [AXUIElement], parts: [Part], kinds: [Kind])? {
        let role = AXRead.string(element, kAXRoleAttribute)
        guard role == "AXIncrementor" || role == "AXDateField" || role == "AXTimeField" else { return nil }
        var node: AXUIElement? = element
        for _ in 0..<5 {
            guard let e = node, !["AXWebArea", "AXWindow"].contains(AXRead.string(e, kAXRoleAttribute)) else { return nil }
            let steppers = steppers(in: e).compactMap { ref in AXRead.rect(ref).map { (ref, $0) } }.sorted { $0.1.minX < $1.1.minX }
            if steppers.count > 1 {
                let parts = steppers.map { ref, _ in
                    Part(
                        name: AXRead.string(ref, kAXTitleAttribute) + " " + AXRead.string(ref, kAXDescriptionAttribute),
                        low: (AXRead.attr(ref, kAXMinValueAttribute) as? NSNumber)?.doubleValue ?? 0,
                        high: (AXRead.attr(ref, kAXMaxValueAttribute) as? NSNumber)?.doubleValue ?? 0)
                }
                return kinds(parts).map { (steppers.map(\.0), parts, $0) }
            }
            node = AXRead.node(e, kAXParentAttribute)
        }
        return nil
    }

    private static func steppers(in e: AXUIElement) -> [AXUIElement] {
        var queue = [(e, 0)], found: [AXUIElement] = [], seen = 0
        while !queue.isEmpty, seen < 40 {
            let (node, depth) = queue.removeFirst()
            seen += 1
            if AXRead.string(node, kAXRoleAttribute) == "AXIncrementor" { found.append(node); continue }
            if depth < 4, let children = AXRead.attr(node, kAXChildrenAttribute) as? [AXUIElement] { queue += children.map { ($0, depth + 1) } }
        }
        return found
    }

    func isCurrent() -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, let focused = Self.focus(pid) else { return false }
        if let window {
            guard let now = AXRead.node(focused, kAXWindowAttribute), CFEqual(window, now) else { return false }
        }
        return refs.contains { CFEqual($0, focused) }
    }

    private func has(_ i: Int) -> Bool { Self.focus(pid).map { CFEqual($0, refs[i]) } ?? false }

    /// Types the parts in order. A full part passes the focus on to the next one, but the year waits for more digits.
    func type(with input: InputDriver, checking validate: () throws -> Void) async throws {
        for (i, n) in wanted.sorted(by: { $0.key < $1.key }) {
            if has(i) {
                // Digits typed here a moment ago would count with these.
                if value(i) != 0 { try await input.press(["delete"]) }
            } else {
                AXUIElementSetAttributeValue(refs[i], kAXFocusedAttribute as CFString, kCFBooleanTrue)
                for _ in 0..<6 where !has(i) { try await Task.sleep(nanoseconds: 25_000_000) }
                guard has(i) else { throw InputError(WriteEvidence.Status.changedTarget.rawValue) }
            }
            for key in Self.keys(kinds[i], n) { try validate(); try await input.press([key]) }
        }
    }

    private func value(_ i: Int) -> Int? {
        let raw = AXRead.attr(refs[i], kAXValueAttribute)
        return (raw as? NSNumber)?.intValue ?? (raw as? String).flatMap { $0.isEmpty ? 0 : Int($0.prefix { $0.isNumber }) }
    }

    func readback() -> WriteEvidence.Status {
        guard isCurrent() else { return .changedTarget }
        var unread = false
        for (i, n) in wanted {
            guard let now = value(i) else { unread = true; continue }
            if now != n { return .mismatch }
        }
        return unread ? .unavailable : .matched
    }

    func settledStatus() async throws -> (WriteEvidence.Status, String) {
        var result = readback()
        for ms in [15, 35, 70, 120] where result == .mismatch {
            try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
            result = readback()
        }
        return (result, Self.receipt(refs.indices.map(value), kinds: kinds, typed: Set(wanted.keys)))
    }
}
