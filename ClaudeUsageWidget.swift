import SwiftUI
import AppKit
import Combine
import UserNotifications
import ServiceManagement
import Carbon.HIToolbox
import os
import UniformTypeIdentifiers

/// The released version (also written into Info.plist by build.sh) and where releases live.
let appVersion = "1.9.6"
let repoSlug = "jandolecekk/claude-usage-widget"

/// --demo: made-up data for screenshots. It keeps its settings in a domain of its own
/// (com.jandolecek.claude-usage.demo), so trying the demo never changes the installed app's settings.
let isDemo = CommandLine.arguments.contains("--demo")
let prefs: UserDefaults = isDemo ? (UserDefaults(suiteName: "com.jandolecek.claude-usage.demo") ?? .standard) : .standard

/// Diagnostics: panel open/close, shortcut, limit fetches and main-thread stalls. Never tokens, never session names.
/// Written to ~/Library/Logs/ClaudeUsage/widget.log (readable without any permission; `log show` needs one that
/// apps and Terminal often don't have) and to the macOS unified log, subsystem com.jandolecek.claude-usage.
let diag = Diag()

struct Diag: Sendable {
    private static let unified = Logger(subsystem: "com.jandolecek.claude-usage", category: "widget")
    private static let queue = DispatchQueue(label: "claude-usage.log")
    static let fileURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ClaudeUsage/widget.log")
    nonisolated(unsafe) private static let stamp: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; return f
    }()

    func notice(_ s: String) { Self.unified.notice("\(s, privacy: .public)"); Self.write("  " + s) }
    func error(_ s: String) { Self.unified.error("\(s, privacy: .public)"); Self.write("! " + s) }

    /// Appends one line; at 512 KB the file moves to widget.old.log, so both together stay under 1 MB.
    private static func write(_ line: String) {
        let now = Date()
        queue.async {
            let fm = FileManager.default, url = fileURL
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 512 * 1024 {
                let old = url.deletingLastPathComponent().appendingPathComponent("widget.old.log")
                try? fm.removeItem(at: old); try? fm.moveItem(at: url, to: old)
            }
            let data = Data((stamp.string(from: now) + line + "\n").utf8)
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            } else {
                try? data.write(to: url)
            }
        }
    }
}

/// Logs when the main thread stops answering for 2 s or more, and how long it was gone: a frozen panel
/// then shows up in the log instead of being a guess.
final class MainThreadWatchdog: @unchecked Sendable {
    private let queue = DispatchQueue(label: "claude-usage.watchdog")
    private var lastPong = Date()
    private var stalledSince: Date?
    private var timer: DispatchSourceTimer?

    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            DispatchQueue.main.async { self.queue.async { self.pong() } }
            let silent = Date().timeIntervalSince(self.lastPong)
            if silent >= 2, self.stalledSince == nil {
                self.stalledSince = self.lastPong
                diag.error("main thread not responding for \(Int(silent)) s")
            }
        }
        t.resume()
        timer = t
    }

    private func pong() {
        let now = Date()
        if let since = stalledSince {
            diag.error("main thread responding again after \(String(format: "%.1f", now.timeIntervalSince(since))) s")
            stalledSince = nil
        }
        lastPong = now
    }
}

// MARK: - Translations

/// UI language. English lives in the code: every UI string is `L("English format", args…)`, and the
/// English format string is the key. Each other language is one file `Localizations/<code>.json` in the
/// app's Resources (`build.sh` copies them): `{ "<English format>": "<translation>" }`, or for a count
/// `{ "<English format>": { "one": "…", "few": "…", "other": "…" } }`. A missing key shows English;
/// a language without a file is not offered. How to add one: Localizations/README.md.
enum Lang {
    /// A translation: plain text, or plural forms picked by the first Int argument.
    enum Entry { case text(String), plural([String: String]) }

    /// Where the translation files are: Contents/Resources/Localizations (or next to a bare binary).
    static let folder = Bundle.main.resourceURL?.appendingPathComponent("Localizations")

    /// Codes of the bundled translation files ("cs", "de", "pt-BR", …), sorted. `en.json` is not a
    /// language of its own: it only adds English plural forms.
    static let available: [String] = {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        return files.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.filter { $0 != "en" }.sorted()
    }()

    /// Every language on offer, English first.
    static var choices: [String] { ["en"] + available }

    /// A language's name in that language: "Čeština", "Deutsch", "Português (Brasil)".
    static func name(_ code: String) -> String {
        let n = Locale(identifier: code).localizedString(forIdentifier: code) ?? code
        return n.prefix(1).uppercased(with: Locale(identifier: code)) + n.dropFirst()
    }

    /// The language the system's preferred languages pick among the choices; English when none fits.
    static var systemChoice: String {
        for pref in Locale.preferredLanguages.map({ $0.lowercased() }) {
            if let c = choices.first(where: { pref == $0.lowercased() || pref.hasPrefix($0.lowercased() + "-") }) { return c }
            let base = pref.split(separator: "-").first.map(String.init) ?? pref
            if let c = choices.first(where: { $0.lowercased().split(separator: "-").first.map(String.init) == base }) { return c }
        }
        return "en"
    }

    /// `--lang <code>` (or `--en`): this run only, nothing saved (screenshots, trying a translation).
    /// Choosing a language in the app ends it.
    nonisolated(unsafe) private static var override: String? = {
        let a = CommandLine.arguments
        if a.contains("--en") { return "en" }
        if let i = a.firstIndex(of: "--lang"), i + 1 < a.count { return a[i + 1] }
        return nil
    }()

    /// The choice made in the panel or the settings; nil = follow the system.
    static var saved: String? {
        get { prefs.string(forKey: "language").flatMap { choices.contains($0) ? $0 : nil } }
        set {
            if let newValue { prefs.set(newValue, forKey: "language") }
            else { prefs.removeObject(forKey: "language") }
            lock.withLock { override = nil; cached = nil }
        }
    }

    /// The language in use.
    static var current: String { state().code }

    private static func state() -> (code: String, table: [String: Entry], english: [String: Entry]) {
        lock.withLock {
            if let cached { return cached }
            let code = override.flatMap { choices.contains($0) ? $0 : nil } ?? saved ?? systemChoice
            let s = (code: code, table: code == "en" ? [:] : load(code), english: load("en"))
            cached = s
            return s
        }
    }

    /// Dates and times follow the chosen language and the system's region (and its own settings when
    /// the language is the system's).
    static var locale: Locale {
        let code = current, system = Locale.current
        if system.language.languageCode == Locale(identifier: code).language.languageCode { return .autoupdatingCurrent }
        if code.contains("-") { return Locale(identifier: code) }
        return Locale(identifier: code + (system.region.map { "_" + $0.identifier } ?? ""))
    }

    nonisolated(unsafe) private static var cached: (code: String, table: [String: Entry], english: [String: Entry])?
    private static let lock = NSLock()

    /// A translation file as a table; empty when it is missing or broken (`--check-translations` says why).
    static func load(_ code: String) -> [String: Entry] {
        guard let url = folder?.appendingPathComponent(code + ".json") else { return [:] }
        return (try? parse(Data(contentsOf: url))) ?? [:]
    }

    struct FileError: Error { let message: String }

    static func parse(_ data: Data) throws -> [String: Entry] {
        let json: Any
        do { json = try JSONSerialization.jsonObject(with: data) } catch { throw FileError(message: "not valid JSON (\(error.localizedDescription))") }
        guard let obj = json as? [String: Any] else { throw FileError(message: "not a JSON object") }
        var out: [String: Entry] = [:]
        for (k, v) in obj {
            if let s = v as? String { out[k] = .text(s) }
            else if let p = v as? [String: String] { out[k] = .plural(p) }
            else { throw FileError(message: "\"\(k)\": a value must be a string or an object of strings") }
        }
        return out
    }

    /// The template for a key in the current language: its translation, else English (`en.json`, else the
    /// key). An empty value (not translated yet) counts as missing.
    static func template(_ key: String, count: Int?) -> String {
        let (code, table, english) = state()
        for (lang, t) in [(code, table), ("en", english)] {
            switch t[key] {
            case .text(let s)? where !s.isEmpty: return s
            case .plural(let forms)?:
                if let s = forms[plural(count ?? 0, lang)] ?? forms["other"], !s.isEmpty { return s }
            default: continue
            }
        }
        return key
    }

    /// The CLDR plural category of a whole number. Languages not listed use one (1) / other.
    /// One exception to CLDR: French and Portuguese put 0 in `one` there, but a count of nothing reads
    /// better plural in the UI ("0 sessions ouvertes", "0 processos"), so 0 is `other` for them too.
    static func plural(_ n: Int, _ code: String) -> String {
        let n = abs(n), lang = code.split(separator: "-").first.map(String.init) ?? code
        switch lang {
        case "cs", "sk": return n == 1 ? "one" : (2...4).contains(n) ? "few" : "other"
        case "pl": return n == 1 ? "one" : (2...4).contains(n % 10) && !(12...14).contains(n % 100) ? "few" : "many"
        case "ru", "uk", "be":
            return n % 10 == 1 && n % 100 != 11 ? "one" : (2...4).contains(n % 10) && !(12...14).contains(n % 100) ? "few" : "many"
        case "ja", "ko", "zh", "vi", "th", "id", "ms": return "other"
        default: return n == 1 ? "one" : "other"
        }
    }

    /// The categories a language's plural forms need (all of them must be in a plural entry).
    static func pluralCategories(_ code: String) -> Set<String> {
        Set((0...200).map { plural($0, code) })
    }

    /// A format string as pieces: text, and arguments by index (0-based) with their type, `@` or `d`.
    /// `%%` is a percent sign; `%2$@` takes the second argument. nil: a lone or unknown `%`.
    enum Piece: Equatable { case text(String), arg(Int, Character) }
    static func pieces(_ format: String) -> [Piece]? {
        var out: [Piece] = [], text = "", next = 0
        var i = format.startIndex
        while i < format.endIndex {
            let c = format[i]
            i = format.index(after: i)
            guard c == "%" else { text.append(c); continue }
            guard i < format.endIndex else { return nil }
            if format[i] == "%" { text.append("%"); i = format.index(after: i); continue }
            var digits = ""
            var j = i
            while j < format.endIndex, format[j].isASCII, format[j].isNumber { digits.append(format[j]); j = format.index(after: j) }
            var index = next
            if !digits.isEmpty {
                guard j < format.endIndex, format[j] == "$", let n = Int(digits), n >= 1 else { return nil }
                index = n - 1; j = format.index(after: j)
            } else { next += 1 }
            guard j < format.endIndex, format[j] == "@" || format[j] == "d" else { return nil }
            if !text.isEmpty { out.append(.text(text)); text = "" }
            out.append(.arg(index, format[j]))
            i = format.index(after: j)
        }
        if !text.isEmpty { out.append(.text(text)) }
        return out
    }

    /// The arguments a format string takes: index → type.
    static func placeholders(_ format: String) -> [Int: Character]? {
        guard let p = pieces(format) else { return nil }
        var out: [Int: Character] = [:]
        for case .arg(let i, let t) in p { out[i] = t }
        return out
    }
}

/// A value for a placeholder: `%@` takes any of them, `%d` an Int.
protocol LArg {}
extension String: LArg {}
extension Substring: LArg {}
extension Int: LArg {}

/// A UI string in the chosen language. `key` is the English format string, always a literal right
/// after `L(` (the build lists the keys from the source this way): `L("Context %d%%", n)`,
/// `L("%@ is waiting for you", name)`. A literal percent sign is `%%`.
func L(_ key: String, _ args: LArg...) -> String {
    let template = Lang.template(key, count: args.lazy.compactMap { $0 as? Int }.first)
    guard let pieces = Lang.pieces(template) else { return template }
    return pieces.map { p -> String in
        switch p {
        case .text(let s): return s
        case .arg(let i, _): return i < args.count ? "\(args[i])" : ""
        }
    }.joined()
}

/// Tools for translators and CI (Localizations/README.md). The English keys come from
/// Contents/Resources/keys.json, which `build.sh` writes from the `L("…")` literals in the source.
enum TranslationTools {
    static func keys() -> [String]? {
        guard let url = Bundle.main.url(forResource: "keys", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String]
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
        exit(1)
    }

    static func json(_ s: String) -> String {
        let d = try! JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: d, as: UTF8.self)
    }

    /// `--strings`: every English key, one a line. `--strings <code>`: that language's file with every
    /// key in source order; what is not translated yet is "" (the check reports it), unused keys are dropped.
    static func printStrings(code: String?) {
        guard let keys = keys() else { fail("no keys.json in the app's Resources: build the app with ./build.sh") }
        guard let code else { keys.forEach { print($0) }; return }
        let table = Lang.load(code)
        let lines = keys.map { k -> String in
            switch table[k] {
            case .plural(let forms)?:
                let order = ["zero", "one", "two", "few", "many", "other"]
                let inner = forms.sorted { (order.firstIndex(of: $0.key) ?? 9) < (order.firstIndex(of: $1.key) ?? 9) }
                    .map { "    \(json($0.key)): \(json($0.value))" }.joined(separator: ",\n")
                return "  \(json(k)): {\n\(inner)\n  }"
            case .text(let s)?: return "  \(json(k)): \(json(s))"
            case nil: return "  \(json(k)): \"\""
            }
        }
        print("{\n" + lines.joined(separator: ",\n") + "\n}")
        let unused = table.keys.filter { !keys.contains($0) }.sorted()
        if !unused.isEmpty { FileHandle.standardError.write("dropped \(unused.count) keys the code no longer uses\n".data(using: .utf8)!) }
    }

    /// `--check-translations [folder]`: every translation file has every key, no unused key, the same
    /// placeholders as the English key, and all plural forms its language needs. Exit 1 on a problem.
    static func check(folder: URL?) -> Int32 {
        guard let keys = keys() else { fail("no keys.json in the app's Resources: build the app with ./build.sh") }
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
            fail("no Localizations folder")
        }
        var problems = 0
        func report(_ file: String, _ message: String) { problems += 1; print("\(file): \(message)") }
        let keySet = Set(keys)
        for k in keys where Lang.placeholders(k) == nil { report("ClaudeUsageWidget.swift", "key \(json(k)) has a lone %; write %% for a percent sign") }
        for file in files.filter({ $0.hasSuffix(".json") }).sorted() {
            let code = String(file.dropLast(5))
            let before = problems
            if Locale(identifier: "en").localizedString(forIdentifier: code) == nil || code.contains("_") {
                report(file, "\(code) is not a language code like de, fr or pt-BR")
            }
            let table: [String: Lang.Entry]
            do { table = try Lang.parse(Data(contentsOf: folder.appendingPathComponent(file))) } catch {
                report(file, (error as? Lang.FileError)?.message ?? error.localizedDescription); continue
            }
            if code != "en" {
                for k in keys where table[k] == nil { report(file, "missing \(json(k))") }
            }
            let needed = Lang.pluralCategories(code).union(["other"])
            for (k, entry) in table.sorted(by: { $0.key < $1.key }) {
                guard keySet.contains(k) else { report(file, "unused key \(json(k)) (not in the code; remove it)"); continue }
                guard let want = Lang.placeholders(k) else { continue }
                func same(_ text: String, mayDrop count: Int? = nil) -> Bool {
                    guard var have = Lang.placeholders(text) else { return false }
                    if let count, have[count] == nil { have[count] = want[count] }
                    return have == want
                }
                func describe(_ p: [Int: Character]) -> String {
                    p.isEmpty ? "none" : p.sorted { $0.key < $1.key }.map { "%\($0.key + 1)$\($0.value)" }.joined(separator: " ")
                }
                switch entry {
                case .text(let s):
                    if s.isEmpty { report(file, "not translated yet: \(json(k))") }
                    else if !same(s) {
                        report(file, "placeholders of \(json(s)) (\(Lang.placeholders(s).map(describe) ?? "a lone %, write %%")) differ from the key's (\(describe(want)))")
                    }
                case .plural(let forms):
                    guard let count = want.filter({ $0.value == "d" }).keys.min() else {
                        report(file, "\(json(k)) has plural forms but no %d to count with"); continue
                    }
                    let unknown = Set(forms.keys).subtracting(["zero", "one", "two", "few", "many", "other"])
                    if !unknown.isEmpty { report(file, "\(json(k)): unknown plural forms \(unknown.sorted()); use zero, one, two, few, many, other") }
                    let missing = needed.subtracting(forms.keys)
                    if !missing.isEmpty { report(file, "\(json(k)): \(code) needs the plural forms \(missing.sorted())") }
                    for (form, s) in forms.sorted(by: { $0.key < $1.key }) {
                        if s.isEmpty { report(file, "not translated yet: \(json(k)) (\(form))") }
                        else if !same(s, mayDrop: count) {
                            report(file, "\(json(k)) (\(form)): placeholders differ from the key's (\(describe(want)))")
                        }
                    }
                }
            }
            if problems == before { print("\(file): ok (\(code == "en" ? "\(table.count) plural forms" : "\(table.count) of \(keys.count) keys"))") }
        }
        return problems == 0 ? 0 : 1
    }
}

extension Date {
    /// A date or time in the chosen language (and the system's region): "14:05", "18. 12. 2026 14:05".
    func shown(date: Date.FormatStyle.DateStyle = .omitted, time: Date.FormatStyle.TimeStyle = .shortened) -> String {
        formatted(Date.FormatStyle(date: date, time: time).locale(Lang.locale))
    }

    /// Weekday and time, 12- or 24-hour as the region has it: "Thu 23:58", "Thu 11:58 PM", "čt 23:58".
    var shownWithWeekday: String {
        let f = DateFormatter(); f.locale = Lang.locale; f.setLocalizedDateFormatFromTemplate("EEEjmm")
        return f.string(from: self)
    }

    /// A full hour of the day: "22:00", "10:00 PM".
    static func shownHour(_ hour: Int) -> String {
        let f = DateFormatter(); f.locale = Lang.locale; f.timeZone = TimeZone(identifier: "UTC")
        f.setLocalizedDateFormatFromTemplate("jmm")
        return f.string(from: Date(timeIntervalSince1970: Double(hour) * 3600))
    }
}

/// The language choices as an inline picker: "System (…)" and every language by its own name.
/// Used in the panel header's globe menu, the panel's context menu and the settings.
struct LanguagePicker: View {
    @ObservedObject var store: UsageStore
    var body: some View {
        Picker(L("Language"), selection: $store.language) {
            Text(L("System (%@)", Lang.name(Lang.systemChoice))).tag(String?.none)
            ForEach(Lang.choices, id: \.self) { Text(Lang.name($0)).tag(String?.some($0)) }
        }
    }
}


// MARK: - Data

struct LimitItem: Identifiable {
    let id: String
    let kind: String
    let model: String?      // per-model weekly limits
    let percent: Double
    let resetsAt: Date?
    let severity: String

    var label: String {
        switch kind {
        case "session": return L("Session (5 h)")
        case "weekly_all": return L("Week – all")
        default: return L("Week – %@", model ?? kind)
        }
    }
}

struct LocalStats {
    var todayTokens = 0, todayOutput = 0, todayMessages = 0, todaySessions = 0
    var weekTokens = 0
    var daily: [Int] = Array(repeating: 0, count: 7)   // oldest → today
    var topModel = "—"
    var perSession: [String: Int] = [:]   // sessionId → tokens in last 7 days (incl. subagents)
    var byProject: [Share] = []   // last 7 days, largest first
    var byModel: [Share] = []
}

/// Tokens of one project or model over the last 7 days.
struct Share: Identifiable {
    let id: String   // the name shown
    let tokens: Int
}

struct SubagentInfo: Identifiable {
    let id: String
    let description: String, type: String, model: String
    let start: Date?, end: Date?
    let running: Bool
    let tokens: Int, toolCalls: Int
    var title: String { description.isEmpty ? L("Subagent") : description }
}

struct SessionInfo: Identifiable {
    let id: String          // sessionId
    let pid: Int32
    let name: String, folder: String, cwd: String
    let status: String, kind: String
    let startedAt: Date, updatedAt: Date
    var subagents: [SubagentInfo]
    var context = ContextInfo()
    /// Where it runs: "cli", "claude-desktop", ... (`entrypoint` in the session file).
    var entrypoint = ""
    /// The slash command of a handoff skill this session can use (e.g. /session-handoff), if one is installed.
    var handoffCommand: String?
    var isDesktop: Bool { entrypoint.contains("desktop") }

    var contextPercent: Double { context.limit > 0 ? Double(context.tokens) / Double(context.limit) * 100 : 0 }
    /// 0 below the first context warning, 1 from the first, 2 from the second.
    var contextLevel: Int { contextPercent >= ContextWarn.second ? 2 : contextPercent >= ContextWarn.first ? 1 : 0 }
    var idleFor: TimeInterval { status == "idle" ? Date().timeIntervalSince(updatedAt) : 0 }
    /// Prompt cache has expired, so the next message re-reads the whole context at full price.
    var cacheExpired: Bool { status == "idle" && context.tokens > 0 && idleFor > context.cacheTTL }
}

/// The two context warnings in % of the window, shared by the notification, the tip and the bar colours
/// (defaults keys "ctxWarn1" / "ctxWarn2").
enum ContextWarn {
    static var first: Double { Double(prefs.object(forKey: "ctxWarn1") as? Int ?? 70) }
    static var second: Double { max(first + 1, Double(prefs.object(forKey: "ctxWarn2") as? Int ?? 85)) }
}

struct ContextInfo {
    var tokens = 0          // size of the last request sent = current context
    var limit = 0
    var model = ""
    var cacheTTL: TimeInterval = 300
}

/// Context window per model. Not stored in the logs. An `autoCompactWindow` set for the model in
/// `~/.claude/settings.json` (`modelSettings`) wins; otherwise 1M, what Claude Code uses for the 5.x
/// models (sessions reached 966k, auto-compact fired at 976k), and 200k for Haiku 4.5 and older.
func contextLimit(for model: String) -> Int {
    if let w = ClaudeSettings.autoCompactWindow(for: model) { return w }
    return model.contains("haiku-4") || model.contains("claude-3") ? 200_000 : 1_000_000
}

/// Handing a full session over to a fresh one. A handoff skill (a skill whose folder name contains
/// "handoff", e.g. session-handoff) writes the state to `.claude/handoffs/*.md`; a new session reads it.
enum HandoffSupport {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: (Date, String?)] = [:]   // cwd → (checked, command)

    /// `/<skill>` for a handoff skill in the project (`<cwd>/.claude/skills`) or the user's
    /// `~/.claude/skills`; nil when none is installed. Checked at most once a minute per folder.
    static func command(cwd: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        if let c = cache[cwd], Date().timeIntervalSince(c.0) < 60 { return c.1 }
        let fm = FileManager.default
        let dirs = [URL(fileURLWithPath: cwd).appendingPathComponent(".claude/skills"),
                    fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/skills")]
        var found: String?
        for d in dirs where found == nil {
            let names = ((try? fm.contentsOfDirectory(atPath: d.path)) ?? [])
                .filter { $0.lowercased().contains("handoff") && fm.fileExists(atPath: d.appendingPathComponent("\($0)/SKILL.md").path) }
            found = names.first { $0 == "session-handoff" } ?? names.first { $0 == "handoff" } ?? names.sorted().first
        }
        let cmd = found.map { "/" + $0 }
        cache[cwd] = (Date(), cmd)
        return cmd
    }
}

/// A handoff file and the sessions on both sides of it: the one that wrote it and the one that continued.
struct Handoff: Identifiable, Equatable {
    let id: String          // the file's absolute path
    let title: String
    let created: Date
    let cwd: String
    /// Written to the end: no template placeholders left and unchanged for a while.
    var ready = true
    var source: String?, sourceName: String?   // session id and name of the session that wrote it
    var next: String?, nextName: String?       // ... and of the first other session that picked it up
    var fileName: String { (id as NSString).lastPathComponent }
}

/// Finds handoffs in the folders of open sessions (`<cwd>/.claude/handoffs/*.md`, last 7 days) and links
/// them to sessions through the transcripts, by the file's full path:
/// - the session that mentions it first wrote it (the skill prints the path it created);
/// - the first other session that names it in a prompt or opens it with a tool continues the work.
///   Tool output doesn't count there: listing the handoffs folder or another handoff's "most recent"
///   line names files without picking them up.
/// Each transcript is read once in chunks, then only what is appended, so busy sessions cost little.
enum HandoffScanner {
    private struct Mention { var first: Date; var picked: Date? }
    private struct Entry {
        var mtime: Date
        var link: Handoff
        var read: [String: UInt64] = [:]          // transcript path → bytes already searched
        var mentions: [String: Mention] = [:]     // session id → its mentions
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var entries: [String: Entry] = [:]
    nonisolated(unsafe) private static var names: [String: (Date, String)] = [:]   // transcript path → (mtime, title)
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    /// How long a handoff must stay unchanged before it counts as written.
    static let settle: TimeInterval = 45

    static func scan(_ sessions: [SessionInfo], now: Date = Date()) -> [Handoff] {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        let projects = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        let live = Dictionary(sessions.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var out: [Handoff] = []
        for cwd in Set(sessions.map(\.cwd)) {
            let dir = URL(fileURLWithPath: cwd).appendingPathComponent(".claude/handoffs")
            let files = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .filter { $0.pathExtension == "md" }
                .compactMap { u -> (URL, Date)? in
                    guard let m = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                          now.timeIntervalSince(m) < 7 * 86400 else { return nil }
                    return (u, m)
                }
                .sorted { $0.1 > $1.1 }.prefix(10)
            let transcripts = ((try? fm.contentsOfDirectory(at: projects.appendingPathComponent(SessionScanner.projectDir(for: cwd)),
                                                            includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .filter { $0.pathExtension == "jsonl" }
            for (url, mtime) in files {
                var e = entries[url.path] ?? Entry(mtime: .distantPast, link: Handoff(id: url.path, title: "", created: created(url, mtime), cwd: cwd))
                if e.mtime != mtime {   // new or changed: read its title and whether it is still a template
                    let (title, template) = read(url)
                    e.mtime = mtime
                    e.link = Handoff(id: url.path, title: title, created: e.link.created, cwd: cwd, ready: !template,
                                     source: e.link.source, sourceName: e.link.sourceName, next: e.link.next, nextName: e.link.nextName)
                }
                var h = e.link
                if h.next == nil { link(&e, transcripts); h = e.link }
                h.ready = e.link.ready && now.timeIntervalSince(mtime) >= settle
                h.sourceName = h.source.map { live[$0] ?? name(of: projects, cwd, $0) }
                h.nextName = h.next.map { live[$0] ?? name(of: projects, cwd, $0) }
                entries[url.path] = e
                out.append(h)
            }
        }
        // keep what was read for handoffs that still exist, also while no session is open in their folder
        entries = entries.filter { now.timeIntervalSince($0.value.mtime) < 7 * 86400 && fm.fileExists(atPath: $0.key) }
        let keep = Set(entries.values.flatMap(\.read.keys))
        names = names.filter { keep.contains($0.key) }
        return out.sorted { $0.created > $1.created }
    }

    /// Searches what is new in each transcript written since the handoff for its full path.
    private static func link(_ e: inout Entry, _ transcripts: [URL]) {
        let needle = Data(e.link.id.utf8)
        for t in transcripts {
            guard let m = try? t.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  m >= e.link.created.addingTimeInterval(-120) else { continue }
            let sid = t.deletingPathExtension().lastPathComponent
            guard e.mentions[sid]?.picked == nil, let h = try? FileHandle(forReadingFrom: t) else { continue }
            defer { try? h.close() }
            let size = (try? h.seekToEnd()) ?? 0
            var from = e.read[t.path] ?? 0
            if size < from { from = 0; e.mentions[sid] = nil }   // rewritten or shorter: start over
            var chunk = 4 << 20
            while from < size {
                try? h.seek(toOffset: from)
                guard let data = try? h.read(upToCount: chunk), !data.isEmpty else { break }
                guard let lastNL = data.lastIndex(of: 0x0A) else {
                    // one line longer than the chunk (a big tool result): read more of it, up to 64 MB
                    if data.count == chunk, chunk < 64 << 20 { chunk *= 2; continue }
                    break   // the last line isn't finished yet: read it next time
                }
                let lines = data[data.startIndex...lastNL]
                from += UInt64(lines.count)
                var at = lines.startIndex
                while let r = lines[at...].range(of: needle) {
                    let start = lines[..<r.lowerBound].lastIndex(of: 0x0A).map { $0 + 1 } ?? lines.startIndex
                    let end = lines[r.upperBound...].firstIndex(of: 0x0A) ?? lines.endIndex
                    if let o = (try? JSONSerialization.jsonObject(with: Data(lines[start..<end]))) as? [String: Any] {
                        let when = (o["timestamp"] as? String).flatMap { iso.date(from: $0) } ?? m
                        var mention = e.mentions[sid] ?? Mention(first: when)
                        if mention.picked == nil, picksUp(o, path: e.link.id) { mention.picked = when }
                        e.mentions[sid] = mention
                    }
                    at = end
                }
                if e.mentions[sid]?.picked != nil { break }
            }
            e.read[t.path] = from
        }
        let bySource = e.mentions.sorted { $0.value.first < $1.value.first }
        e.link.source = bySource.first?.key
        e.link.next = e.mentions.filter { $0.key != e.link.source && $0.value.picked != nil }
            .min { $0.value.picked! < $1.value.picked! }?.key
    }

    /// A prompt that names the handoff, or a tool call that uses it (Read, cat ...); not tool output.
    private static func picksUp(_ o: [String: Any], path: String) -> Bool {
        let content = (o["message"] as? [String: Any])?["content"]
        switch o["type"] as? String {
        case "user":
            if let text = content as? String { return text.contains(path) }
            return (content as? [[String: Any]])?.contains { $0["type"] as? String == "text" && ($0["text"] as? String)?.contains(path) == true } ?? false
        case "assistant":
            return (content as? [[String: Any]])?.contains { item in
                guard item["type"] as? String == "tool_use", let input = item["input"],
                      let d = try? JSONSerialization.data(withJSONObject: input), let s = String(data: d, encoding: .utf8) else { return false }
                return s.replacingOccurrences(of: "\\/", with: "/").contains(path)
            } ?? false
        default:
            return false
        }
    }

    /// The title (`# Handoff: <title>` in the skill's template, or the first heading, else the file name)
    /// and whether the file is still an unfilled template.
    private static func read(_ url: URL) -> (String, Bool) {
        let fallback = url.deletingPathExtension().lastPathComponent
        guard let h = try? FileHandle(forReadingFrom: url), let d = try? h.read(upToCount: 512 << 10) else { return (fallback, true) }
        try? h.close()
        let text = String(decoding: d, as: UTF8.self)
        let template = text.contains("[TODO:") || text.contains("[TASK_TITLE")
        guard var t = text.split(separator: "\n").first(where: { $0.hasPrefix("# ") }).map({ String($0.dropFirst(2)) }) else {
            return (fallback, template)
        }
        if t.lowercased().hasPrefix("handoff:") { t = String(t.dropFirst(8)) }
        t = t.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "`", with: "")
        return (t.isEmpty ? fallback : t, template)
    }

    /// When the file was made: its creation date, or the time in its name (the skill names files
    /// `YYYY-MM-DD-HHMMSS-<slug>.md`) when that is earlier, else the modification time.
    private static func created(_ url: URL, _ mtime: Date) -> Date {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HHmmss"; f.locale = Locale(identifier: "en_US_POSIX")
        let birth = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? mtime
        return min(birth, f.date(from: String(url.lastPathComponent.prefix(17))) ?? birth)
    }

    /// A closed session's name: the last title in its transcript (set by you, the app or Claude Code).
    private static func name(of projects: URL, _ cwd: String, _ sid: String) -> String {
        let url = projects.appendingPathComponent("\(SessionScanner.projectDir(for: cwd))/\(sid).jsonl")
        let m = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        if let n = names[url.path], n.0 == m { return n.1 }
        var found = String(sid.prefix(8))
        if let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
            for key in ["customTitle", "agentName", "aiTitle"] {
                guard let r = data.range(of: Data("\"\(key)\":\"".utf8), options: .backwards) else { continue }
                let start = data[..<r.lowerBound].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
                let end = data[r.upperBound...].firstIndex(of: 0x0A) ?? data.endIndex
                if let o = (try? JSONSerialization.jsonObject(with: Data(data[start..<end]))) as? [String: Any],
                   let t = o[key] as? String, !t.isEmpty { found = t; break }
            }
        }
        names[url.path] = (m, found)
        return found
    }
}

/// What to do about a session's full context: hand off when a handoff skill is there, else /compact.
func contextAdvice(_ s: SessionInfo) -> String {
    let urgent = s.contextLevel >= 2
    if let cmd = s.handoffCommand {
        return urgent ? L("Time for %@ and a new session.", cmd)
                      : L("After this step, hand off with %@ and carry on in a new session.", cmd)
    }
    return urgent ? L("Auto-compact is close. Run /compact or start a new session.")
                  : L("A new task is better in a new session (or /compact).")
}

/// The parts of Claude Code's `~/.claude/settings.json` the widget uses, re-read when the file changes.
enum ClaudeSettings {
    private static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: (Date, [String: Int])?

    /// `modelSettings.<key>.autoCompactWindow`; the longest key contained in the model id wins,
    /// so `claude-fable-5-2` beats `claude-fable-5`.
    static func autoCompactWindow(for model: String) -> Int? {
        windows().filter { model.contains($0.key) }.max { $0.key.count < $1.key.count }?.value
    }

    private static func windows() -> [String: Int] {
        lock.lock(); defer { lock.unlock() }
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        if let c = cached, c.0 == mtime { return c.1 }
        var out: [String: Int] = [:]
        if let d = try? Data(contentsOf: url), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let ms = o["modelSettings"] as? [String: Any] {
            for (k, v) in ms {
                if let w = ((v as? [String: Any])?["autoCompactWindow"] as? NSNumber)?.intValue, w > 0 { out[k] = w }
            }
        }
        cached = (mtime, out)
        return out
    }
}

enum SessionScanner {
    private static var logs: [String: SubagentLog] = [:]   // transcript path → what was read of it
    private static var contexts: [String: (mtime: Date, size: Int, last: ContextRequest?)] = [:]   // main transcript path → its last request
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()

    static func projectDir(for cwd: String) -> String {
        cwd.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ".", with: "-")
    }

    static func scan() -> [SessionInfo] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
        guard let files = try? fm.contentsOfDirectory(at: home.appendingPathComponent("sessions"),
                                                      includingPropertiesForKeys: nil) else { return [] }
        var out: [SessionInfo] = [], folders = Set<String>(), transcripts = Set<String>()
        for f in files where f.pathExtension == "json" {
            guard let d = try? Data(contentsOf: f),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let pid = (o["pid"] as? NSNumber)?.int32Value, kill(pid, 0) == 0,
                  let sid = o["sessionId"] as? String, let cwd = o["cwd"] as? String else { continue }
            func ms(_ k: String) -> Date { Date(timeIntervalSince1970: ((o[k] as? NSNumber)?.doubleValue ?? 0) / 1000) }
            let subDir = home.appendingPathComponent("projects/\(projectDir(for: cwd))/\(sid)/subagents")
            let transcript = home.appendingPathComponent("projects/\(projectDir(for: cwd))/\(sid).jsonl")
            out.append(SessionInfo(id: sid, pid: pid,
                                   name: o["name"] as? String ?? String(sid.prefix(8)),
                                   folder: (cwd as NSString).lastPathComponent, cwd: cwd,
                                   status: o["status"] as? String ?? "?", kind: o["kind"] as? String ?? "",
                                   startedAt: ms("startedAt"), updatedAt: ms("updatedAt"),
                                   subagents: subagents(in: subDir),
                                   context: cachedContext(of: transcript),
                                   entrypoint: o["entrypoint"] as? String ?? "",
                                   handoffCommand: HandoffSupport.command(cwd: cwd)))
            folders.insert(subDir.path); transcripts.insert(transcript.path)
        }
        // forget sessions that ended
        logs = logs.filter { folders.contains(($0.key as NSString).deletingLastPathComponent) }
        contexts = contexts.filter { transcripts.contains($0.key) }
        let rank = ["busy": 0, "shell": 1]
        return out.sorted { (rank[$0.status] ?? 2, -$0.updatedAt.timeIntervalSince1970) < (rank[$1.status] ?? 2, -$1.updatedAt.timeIntervalSince1970) }
    }

    /// The context of a session, from its main transcript. A transcript that hasn't changed since the
    /// last scan isn't read again; the limit is looked up each time, as it can change in the settings.
    private static func cachedContext(of url: URL) -> ContextInfo {
        guard let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let mtime = v.contentModificationDate, let size = v.fileSize else { return ContextInfo() }
        if let c = contexts[url.path], c.mtime == mtime, c.size == size { return c.last?.info ?? ContextInfo() }
        do {
            let last = try lastRequest(in: url)
            contexts[url.path] = (mtime, size, last)
            return last?.info ?? ContextInfo()
        } catch { return ContextInfo() }   // couldn't read it: try again next time
    }

    static func context(of url: URL) -> ContextInfo { (try? lastRequest(in: url))?.info ?? ContextInfo() }

    /// What a main-thread request logged about the context.
    private struct ContextRequest {
        let tokens: Int, model: String, cacheTTL: TimeInterval
        var info: ContextInfo { ContextInfo(tokens: tokens, limit: contextLimit(for: model), model: prettyModel(model), cacheTTL: cacheTTL) }
    }

    /// The last main-thread request in a transcript, looked for from its end: in the last 64 KB, where it
    /// nearly always is, then in the last 1 MB. nil when there is none. Works on bytes, so
    /// a tail that starts in the middle of a character is no problem.
    private static func lastRequest(in url: URL) throws -> ContextRequest? {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        let size = try h.seekToEnd()
        let assistant = Data("\"type\":\"assistant\"".utf8), sidechain = Data("\"isSidechain\":true".utf8)
        for tail in [UInt64(64_000), 1_000_000] {
            try h.seek(toOffset: size > tail ? size - tail : 0)
            let data = try h.readToEnd() ?? Data()
            for line in data.split(separator: 0x0A).reversed() where line.range(of: assistant) != nil && line.range(of: sidechain) == nil {
                guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      let msg = o["message"] as? [String: Any], let u = msg["usage"] as? [String: Any],
                      let model = msg["model"] as? String, model != "<synthetic>" else { continue }
                func n(_ k: String) -> Int { (u[k] as? NSNumber)?.intValue ?? 0 }
                let cc = u["cache_creation"] as? [String: Any]
                let oneHour = ((cc?["ephemeral_1h_input_tokens"] as? NSNumber)?.intValue ?? 0) > 0
                return ContextRequest(tokens: n("input_tokens") + n("cache_creation_input_tokens") + n("cache_read_input_tokens"),
                                      model: model, cacheTTL: oneHour ? 3600 : 300)
            }
            if size <= tail { break }
        }
        return nil
    }

    /// What a subagent's transcript adds up to so far. A running one grows all the time, so each scan
    /// parses only the lines added since the last one instead of the whole file (it can be 30 MB).
    private struct SubagentLog {
        var mtime = Date.distantPast
        var created: Date?          // a file replaced by another under the same name is read again
        var offset: UInt64 = 0      // after the last complete line read
        var description = "", type = "", model = ""
        var start: Date?, end: Date?
        var tokens = 0, tools = 0
        var seen = Set<Int>()       // hashes of the replies counted: one reply is logged on several lines
    }

    static func subagents(in dir: URL) -> [SubagentInfo] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .creationDateKey]
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys)) else { return [] }
        var list: [SubagentInfo] = []
        for f in files where f.pathExtension == "jsonl" {
            guard let v = try? f.resourceValues(forKeys: keys), let mtime = v.contentModificationDate else { continue }
            var log = logs[f.path] ?? SubagentLog(created: v.creationDate)
            if log.mtime != mtime {
                if UInt64(v.fileSize ?? 0) < log.offset || log.created != v.creationDate { log = SubagentLog(created: v.creationDate) }
                let metaURL = f.deletingPathExtension().appendingPathExtension("meta.json")
                if let d = try? Data(contentsOf: metaURL), let m = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                    log.description = m["description"] as? String ?? ""
                    log.type = m["agentType"] as? String ?? ""
                    if log.model.isEmpty { log.model = m["model"] as? String ?? "" }
                }
                read(f, into: &log)
                log.mtime = mtime
                logs[f.path] = log
            }
            list.append(SubagentInfo(id: f.lastPathComponent, description: log.description, type: log.type,
                                     model: prettyModel(log.model), start: log.start, end: log.end,
                                     running: Date().timeIntervalSince(mtime) < 90, tokens: log.tokens, toolCalls: log.tools))
        }
        return list.sorted { ($0.running ? 1 : 0, $0.start ?? .distantPast) > ($1.running ? 1 : 0, $1.start ?? .distantPast) }
    }

    /// Adds the complete lines after `log.offset`. A last line without a newline is still being written
    /// and waits for the next scan.
    private static func read(_ url: URL, into log: inout SubagentLog) {
        guard let h = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? h.close() }
        guard (try? h.seek(toOffset: log.offset)) != nil, let data = try? h.readToEnd(),
              let lastNewline = data.lastIndex(of: 0x0A) else { return }
        let chunk = data[data.startIndex...lastNewline]
        log.offset += UInt64(chunk.count)
        for line in chunk.split(separator: 0x0A) {
            autoreleasepool {
                guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
                if let ts = o["timestamp"] as? String, let t = iso.date(from: ts) {
                    if log.start == nil { log.start = t }
                    log.end = t
                }
                guard o["type"] as? String == "assistant", let msg = o["message"] as? [String: Any] else { return }
                if let m = msg["model"] as? String { log.model = m }
                if let content = msg["content"] as? [[String: Any]] {
                    log.tools += content.filter { $0["type"] as? String == "tool_use" }.count
                }
                let key = (o["requestId"] as? String ?? "") + (msg["id"] as? String ?? "")
                guard let u = msg["usage"] as? [String: Any], log.seen.insert(key.hashValue).inserted else { return }
                for k in ["input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"] {
                    log.tokens += (u[k] as? NSNumber)?.intValue ?? 0
                }
            }
        }
    }
}

struct AppMem: Identifiable {
    let id: String          // the app's name, or `virtualMachine`
    let bytes: UInt64
    let processes: Int
    let isClaudeCode: Bool
    /// Stands for the virtual machine process, whose name is a translated text: put in words only when it
    /// is shown, so it follows a language change.
    static let virtualMachine = "com.apple.Virtualization.VirtualMachine"
    var name: String { id == Self.virtualMachine ? L("Virtual machine (Claude Cowork)") : id }
}

struct MemStats {
    var total: UInt64 = 0, used: UInt64 = 0, app: UInt64 = 0, wired: UInt64 = 0
    var compressed: UInt64 = 0, cached: UInt64 = 0, swap: UInt64 = 0
    var pressure: Int32 = 1          // kern.memorystatus_vm_pressure_level: 1 normal, 2 warning, 4 critical
    var apps: [AppMem] = []
    var perPid: [Int32: UInt64] = [:] // footprint incl. child processes, for Claude Code sessions
    var unreadable = 0

    var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
    var pressureText: String { pressure >= 4 ? L("critical") : pressure >= 2 ? L("elevated") : L("normal") }
}

enum MemScanner {
    static func scan() -> MemStats {
        var m = MemStats()
        m.total = ProcessInfo.processInfo.physicalMemory

        // System totals, computed the way Activity Monitor does
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        if kr == KERN_SUCCESS {
            let pg = UInt64(vm_kernel_page_size)
            m.app = UInt64(vm.internal_page_count - vm.purgeable_count) * pg
            m.wired = UInt64(vm.wire_count) * pg
            m.compressed = UInt64(vm.compressor_page_count) * pg
            m.cached = UInt64(vm.external_page_count + vm.purgeable_count) * pg
            m.used = m.app + m.wired + m.compressed
        }
        var sw = xsw_usage(); var sz = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &sw, &sz, nil, 0) == 0 { m.swap = sw.xsu_used }
        var lvl: Int32 = 1; sz = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &lvl, &sz, nil, 0) == 0 { m.pressure = lvl }

        // Per process: physical footprint (= "Paměť" column), grouped by owning .app
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return m }
        var pids = [pid_t](repeating: 0, count: Int(n) * 2)
        let got = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var foot: [pid_t: UInt64] = [:], parent: [pid_t: pid_t] = [:], group: [pid_t: String] = [:]
        var pathBuf = [CChar](repeating: 0, count: 4096)
        for pid in pids.prefix(got) where pid > 0 {
            var ri = rusage_info_v4()
            let r = withUnsafeMutablePointer(to: &ri) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard r == 0 else { m.unreadable += 1; continue }
            foot[pid] = ri.ri_phys_footprint
            var bsd = proc_bsdinfo()
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 {
                parent[pid] = pid_t(bsd.pbi_ppid)
            }
            let len = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
            let path = len > 0 ? String(cString: pathBuf) : ""
            group[pid] = groupName(path)
        }
        // Claude Code: `claude` processes plus everything they spawned (MCP servers, shells, dev servers)
        let roots = Set(group.filter { $0.value == "claude" }.map(\.key))
        func claudeRoot(_ pid: pid_t) -> pid_t? {
            var p = pid, hops = 0
            while hops < 12, p > 1 {
                if roots.contains(p) { return p }
                guard let pp = parent[p] else { return nil }
                p = pp; hops += 1
            }
            return nil
        }
        var byApp: [String: (UInt64, Int)] = [:]
        for (pid, bytes) in foot {
            if let root = claudeRoot(pid) {
                m.perPid[Int32(root), default: 0] += bytes
                byApp["Claude Code", default: (0, 0)].0 += bytes
                byApp["Claude Code", default: (0, 0)].1 += 1
            } else {
                let name = group[pid] ?? "?"
                byApp[name, default: (0, 0)].0 += bytes
                byApp[name, default: (0, 0)].1 += 1
            }
        }
        m.apps = byApp.map { AppMem(id: $0.key, bytes: $0.value.0, processes: $0.value.1, isClaudeCode: $0.key == "Claude Code") }
            .sorted { $0.bytes > $1.bytes }
        return m
    }

    /// "/Applications/Slack.app/Contents/Frameworks/Slack Helper (Renderer).app/…" → "Slack"
    static func groupName(_ path: String) -> String {
        // Claude Code installs as ~/.local/share/claude/versions/<version>
        if path.contains("/claude/versions/") || (path as NSString).lastPathComponent == "claude" { return "claude" }
        if path.hasSuffix(AppMem.virtualMachine) { return AppMem.virtualMachine }
        if let r = path.range(of: ".app/") {
            let app = String(path[..<r.lowerBound])
            return (app as NSString).lastPathComponent
        }
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? "?" : name
    }
}

/// A percentage as the chosen language writes it: "42%" in English, "42 %" in Czech.
func percent(_ n: String) -> String { L("%@%%", n) }
func percent(_ n: Int) -> String { percent("\(n)") }

func gb(_ b: UInt64) -> String {
    let g = Double(b) / 1_073_741_824
    return g >= 1 ? L("%@ GB", decimal(g, 1)) : L("%@ MB", decimal(Double(b) / 1_048_576, 0))
}

/// A number with the decimal separator of the chosen language and region: "1.5", "1,5".
func decimal(_ d: Double, _ digits: Int) -> String { String(format: "%.\(digits)f", locale: Lang.locale, d) }

@MainActor
/// The kinds of notification, each with its own switch on the settings page.
enum AlertKind: String, CaseIterable {
    case limit, limitBack, weeklyPace, finished, context, handoff, memory
}

final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    private let defaults = prefs
    private var inBundle: Bool { Bundle.main.bundleIdentifier != nil }

    var enabled: Bool {
        get { defaults.object(forKey: "notificationsEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "notificationsEnabled") }
    }

    // Settings (defaults keys "alert.<kind>", "limitWarn1/2", "finishedAfterMin", "quietHours", "quietFrom/To")
    func isOn(_ k: AlertKind) -> Bool { defaults.object(forKey: "alert." + k.rawValue) as? Bool ?? true }
    func set(_ k: AlertKind, _ on: Bool) { defaults.set(on, forKey: "alert." + k.rawValue) }
    /// Limit warnings in %: the first and the second (0 = no second warning).
    var limitWarnings: [Double] {
        [defaults.object(forKey: "limitWarn1") as? Int ?? 80, defaults.object(forKey: "limitWarn2") as? Int ?? 95]
            .filter { $0 > 0 }.map(Double.init)
    }
    /// A session that worked at least this long notifies when it starts waiting for you.
    var finishedAfter: TimeInterval { TimeInterval(defaults.object(forKey: "finishedAfterMin") as? Int ?? 2) * 60 }
    var quietHours: Bool { defaults.bool(forKey: "quietHours") }
    var quietFrom: Int { defaults.object(forKey: "quietFrom") as? Int ?? 22 }
    var quietTo: Int { defaults.object(forKey: "quietTo") as? Int ?? 8 }
    /// In quiet hours nothing is shown. Once-per-window alerts are not marked as sent, so one that still
    /// applies comes after the quiet hours; one-off events (a finished session) are dropped.
    func isQuiet(at d: Date = Date()) -> Bool {
        guard quietHours, quietFrom != quietTo else { return false }
        let h = Calendar.current.component(.hour, from: d)
        return quietFrom < quietTo ? (quietFrom..<quietTo).contains(h) : (h >= quietFrom || h < quietTo)
    }

    /// Whether macOS lets the widget show notifications (nil: unknown, e.g. outside an .app bundle).
    func permission(_ done: @escaping @Sendable (UNAuthorizationStatus?) -> Void) {
        guard inBundle else { done(nil); return }
        UNUserNotificationCenter.current().getNotificationSettings { done($0.authorizationStatus) }
    }

    /// The test button: shown whatever the switches and quiet hours say, to check that macOS lets it through.
    func sendTest() {
        deliver(title: "Claude usage widget",
                body: L("This is how the widget's notifications look."))
    }

    func setUp() {
        guard inBundle else { return }   // UNUserNotificationCenter needs an .app bundle
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        c.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        registerButtons()
    }

    /// Registers the usual buttons in the current language: at launch, and again when the language changes.
    /// Titles from before stay registered, so notifications already in Notification Center keep their copy button.
    func registerButtons() {
        guard inBundle else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        copyTitles.formUnion([HandoffSupport.command(cwd: home), "/compact"].compactMap { $0 }.map { L("Copy %@", $0) })
        copyTitles.insert(L("Copy the prompt"))
        registerCategories()
    }

    /// Fires at most once per `key` (persisted, so restarts don't repeat alerts).
    /// `session`: the session it is about (clicking the notification shows it in the panel).
    /// `copy`: text the notification offers to copy, e.g. /session-handoff; `copyTitle` names the button
    /// ("Copy <text>" by default).
    func send(_ kind: AlertKind, key: String? = nil, title: String, body: String, session: String? = nil,
              copy: String? = nil, copyTitle: String? = nil) {
        guard enabled, isOn(kind), !isQuiet() else { return }
        if let key {
            // oldest first, so trimming to 300 drops the oldest keys (a Set kept a random 300 and
            // forgot recent ones, which then fired again)
            var fired = defaults.stringArray(forKey: "firedAlerts") ?? []
            guard !fired.contains(key) else { return }
            fired.append(key)
            defaults.set(Array(fired.suffix(300)), forKey: "firedAlerts")
        }
        deliver(title: title, body: body, session: session, copy: copy, copyTitle: copyTitle)
    }

    /// Counts a once-only alert as sent without showing it.
    func markSent(_ key: String) {
        var fired = defaults.stringArray(forKey: "firedAlerts") ?? []
        guard !fired.contains(key) else { return }
        fired.append(key)
        defaults.set(Array(fired.suffix(300)), forKey: "firedAlerts")
    }

    /// Lets once-only alerts fire again, e.g. a session's context warnings after /compact shrank it.
    func forget(_ keys: [String]) {
        var fired = defaults.stringArray(forKey: "firedAlerts") ?? []
        let before = fired.count
        fired.removeAll { keys.contains($0) }
        if fired.count != before { defaults.set(fired, forKey: "firedAlerts") }
    }

    /// Clicking a notification, or its "Show the session" button: open the panel on that session.
    var onShowSession: (@MainActor (String?) -> Void)?
    /// Copy-button titles with a registered category. The usual ones are registered at launch, because
    /// registering is asynchronous and a notification posted right after a new one may come without buttons.
    private var copyTitles: Set<String> = []

    /// Categories give a notification its buttons. One per command, so the button can name it.
    private func registerCategories() {
        let show = UNNotificationAction(identifier: "show", title: L("Show the session"))
        var cats: Set<UNNotificationCategory> = [UNNotificationCategory(identifier: "session", actions: [show], intentIdentifiers: [])]
        for t in copyTitles {
            cats.insert(UNNotificationCategory(identifier: "copy:" + t, actions: [UNNotificationAction(identifier: "copy", title: t), show],
                                               intentIdentifiers: []))
        }
        UNUserNotificationCenter.current().setNotificationCategories(cats)
    }

    private func deliver(title: String, body: String, session: String? = nil, copy: String? = nil, copyTitle: String? = nil) {
        if inBundle {
            let c = UNMutableNotificationContent()
            c.title = title; c.body = body; c.sound = .default
            var wait: TimeInterval = 0
            if let copy {
                let t = copyTitle ?? L("Copy %@", copy)
                if !copyTitles.contains(t) { copyTitles.insert(t); registerCategories(); wait = 1 }
                c.categoryIdentifier = "copy:" + t
                c.userInfo["copy"] = copy
            } else if session != nil {
                c.categoryIdentifier = "session"
            }
            if let session { c.userInfo["session"] = session }
            UNUserNotificationCenter.current().add(UNNotificationRequest(
                identifier: UUID().uuidString, content: c,
                trigger: wait > 0 ? UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false) : nil))
        } else {
            let esc = { (x: String) in x.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "'") }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", "display notification \"\(esc(body))\" with title \"\(esc(title))\""]
            try? p.run()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let action = response.actionIdentifier
        let session = info["session"] as? String, copy = info["copy"] as? String
        Task { @MainActor in
            if action == "copy", let copy {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(copy, forType: .string)
            } else if action == "show" || action == UNNotificationDefaultActionIdentifier {
                Notifier.shared.onShowSession?(session)
            }
        }
        completionHandler()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

struct Tip: Identifiable {
    let id: String
    let icon: String
    let text: String
    let urgent: Bool
}

func prettyModel(_ m: String) -> String {
    m.replacingOccurrences(of: "claude-", with: "")
        .replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #"-(\d+)-(\d+)$"#, with: " $1.$2", options: .regularExpression)
        .replacingOccurrences(of: "-", with: " ").capitalized
}

@MainActor
final class UsageStore: ObservableObject {
    @Published var limits: [LimitItem] = []
    @Published var plan = ""
    @Published var local = LocalStats()
    @Published var updated: Date?
    /// Why the last limits fetch failed (nil: it worked).
    @Published var failure: WidgetError?
    var error: String? { failure?.message }
    /// The last limits error needs a new Claude Code login (the panel then offers to open a terminal).
    @Published var needsLogin = false
    @Published var sessions: [SessionInfo] = []
    /// Handoffs in the open sessions' folders, newest first, with the sessions they link.
    @Published var handoffs: [Handoff] = []
    @Published var sessionsOpen = false
    @Published var openSessions = Set<String>()
    /// What a copy button just put on the clipboard (it shows "Copied" for a moment).
    @Published var justCopied: String?

    private var timer: Timer?
    private var fastTimer: Timer?
    private var scanningSessions = false

    @Published var mem = MemStats()
    @Published var memHistory: [Double] = []   // used fraction, one sample per 10 s
    @Published var memOpen = false
    @Published var panelHeight: CGFloat = 600   // measured popover content height (scrolls past the screen)
    /// Tallest the popover may be on the screen that holds the menu bar icon (set on every open).
    /// NSScreen.main is the screen of the key window, which can be another display: the popover then
    /// outgrows the icon's screen and AppKit moves it elsewhere.
    @Published var popoverMaxHeight: CGFloat = 700
    /// The glass card on the desktop (the key is from when it showed only memory) and the parts of it
    /// the user turned off (DeskPart raw values). No parts left = no card.
    @Published var desktopCard = prefs.object(forKey: "memDesktop") as? Bool ?? true {
        didSet { prefs.set(desktopCard, forKey: "memDesktop") }
    }
    @Published var deskHidden = Set(prefs.stringArray(forKey: "deskHidden") ?? []) {
        didSet { prefs.set(deskHidden.sorted(), forKey: "deskHidden") }
    }
    /// The card's size (its glass), from a preset or the grip in its corner.
    @Published var deskSize = UsageStore.savedDeskSize() {
        didSet { prefs.set(NSStringFromSize(deskSize), forKey: "deskSize") }
    }
    static func savedDeskSize() -> CGSize {
        guard let s = prefs.string(forKey: "deskSize").map(NSSizeFromString), s.width > 0, s.height > 0 else { return DeskSize.medium.size }
        return DeskSize.clamp(s)
    }
    /// The preset the card is at (nil for a dragged size); setting one resizes the card.
    var deskPreset: Binding<DeskSize?> {
        Binding(get: { DeskSize.matching(self.deskSize) }, set: { if let p = $0 { self.deskSize = p.size } })
    }
    var deskParts: [DeskPart] { DeskPart.allCases.filter { !deskHidden.contains($0.rawValue) } }
    func deskShows(_ p: DeskPart) -> Binding<Bool> {
        Binding(get: { !self.deskHidden.contains(p.rawValue) },
                set: { on in if on { self.deskHidden.remove(p.rawValue) } else { self.deskHidden.insert(p.rawValue) } })
    }
    private var scanningMem = false

    // Start at login via the system's Login Items (SMAppService), for the app at its current path.
    @Published var hotKeyOn = prefs.object(forKey: "hotKey") as? Bool ?? true {
        didSet { prefs.set(hotKeyOn, forKey: "hotKey") }
    }
    @Published var hotKeyTaken = false   // another app owns ⌃⌥U

    // Appearance, set on the panel's settings page.
    /// What the menu bar shows next to the icon: "session", "weekly", "both" or "icon" (nothing).
    @Published var menuBarShows = prefs.string(forKey: "menuBarShows") ?? "session" {
        didSet { prefs.set(menuBarShows, forKey: "menuBarShows") }
    }
    @Published var menuBarBusy = prefs.object(forKey: "menuBarBusy") as? Bool ?? true {
        didSet { prefs.set(menuBarBusy, forKey: "menuBarBusy") }
    }
    /// Panel sections the user turned off (PanelSection raw values).
    @Published var hiddenSections = Set(prefs.stringArray(forKey: "hiddenSections") ?? []) {
        didSet { prefs.set(hiddenSections.sorted(), forKey: "hiddenSections") }
    }
    func shows(_ s: PanelSection) -> Bool { !hiddenSections.contains(s.rawValue) }
    /// The order of the panel sections under the limit rings. Saved names the app no longer knows are
    /// dropped; sections added in a newer version join at their default place.
    @Published var sectionOrder = UsageStore.savedOrder() {
        didSet { prefs.set(sectionOrder.map(\.rawValue), forKey: "sectionOrder") }
    }
    static func savedOrder() -> [PanelSection] {
        let saved = (prefs.stringArray(forKey: "sectionOrder") ?? []).compactMap(PanelSection.init(rawValue:))
        var out = saved
        for (i, sec) in PanelSection.allCases.enumerated() where !out.contains(sec) { out.insert(sec, at: min(i, out.count)) }
        return out
    }
    func move(_ sec: PanelSection, to index: Int) {
        guard let from = sectionOrder.firstIndex(of: sec) else { return }
        var o = sectionOrder; o.remove(at: from); o.insert(sec, at: max(0, min(index, o.count))); sectionOrder = o
    }
    var appearanceIsDefault: Bool {
        sectionOrder == PanelSection.allCases && hiddenSections.isEmpty && menuBarShows == "session" && menuBarBusy
    }
    func resetAppearance() {
        sectionOrder = PanelSection.allCases; hiddenSections = []; menuBarShows = "session"; menuBarBusy = true
    }
    @Published var breakdownByModel = prefs.bool(forKey: "breakdownByModel") {
        didSet { prefs.set(breakdownByModel, forKey: "breakdownByModel") }
    }
    @Published var settingsOpen = false {
        didSet { if !settingsOpen { draggingSection = nil } }   // a drag dropped outside the list leaves no row marked
    }
    @Published var draggingSection: PanelSection?
    /// macOS permission for the widget's notifications, read when the settings open.
    @Published var notifPermission: UNAuthorizationStatus?
    func checkNotifPermission() {
        Notifier.shared.permission { st in Task { @MainActor in self.notifPermission = st } }
    }
    /// A binding to a notification setting kept by Notifier (UserDefaults): redraws the settings on change.
    func notifSetting<T>(_ get: @escaping () -> T, _ set: @escaping (T) -> Void) -> Binding<T> {
        Binding(get: get, set: { v in self.objectWillChange.send(); set(v) })
    }
    func intDefault(_ key: String, _ fallback: Int) -> Binding<Int> {
        notifSetting({ prefs.object(forKey: key) as? Int ?? fallback }, { prefs.set($0, forKey: key) })
    }

    /// The terminal app that "Open in terminal" uses (bundle id); Terminal unless the user picks another.
    @Published var terminalApp = prefs.string(forKey: "terminalApp") ?? "com.apple.Terminal" {
        didSet { prefs.set(terminalApp, forKey: "terminalApp") }
    }
    static let knownTerminals: [(id: String, name: String)] = [
        ("com.apple.Terminal", "Terminal"), ("com.googlecode.iterm2", "iTerm"), ("com.mitchellh.ghostty", "Ghostty"),
        ("dev.warp.Warp-Stable", "Warp"), ("com.github.wez.wezterm", "WezTerm")]
    /// The app's own name for itself in the widget's language (Apple's Terminal is "Terminál" in Czech,
    /// "Terminale" in Italian); `fallback` when the app isn't installed or has no translated name, and
    /// before macOS 15.4, which can't look up another app's name in a chosen language.
    static func appDisplayName(_ id: String, fallback: String) -> String {
        guard #available(macOS 15.4, *), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id), let app = Bundle(url: url),
              let loc = Bundle.preferredLocalizations(from: app.localizations, forPreferences: [Lang.current]).first
        else { return fallback }
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            let name = app.localizedString(forKey: key, value: "\u{0}", table: "InfoPlist", localizations: [Locale.Language(identifier: loc)])
            if name != "\u{0}", name != key, !name.isEmpty { return name }   // "\u{0}": not translated
        }
        return fallback
    }
    /// The known terminals installed on this Mac (Terminal always is), with their localized names.
    var installedTerminals: [(id: String, name: String)] {
        Self.knownTerminals.filter { $0.id == "com.apple.Terminal" || NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.id) != nil }
            .map { (id: $0.id, name: Self.appDisplayName($0.id, fallback: $0.name)) }
    }
    var terminalName: String {
        Self.appDisplayName(terminalApp, fallback: Self.knownTerminals.first { $0.id == terminalApp }?.name ?? "Terminal")
    }
    /// Opens a new window of the chosen terminal in `folder`.
    func openTerminal(at folder: String) {
        let ws = NSWorkspace.shared
        guard let app = ws.urlForApplication(withBundleIdentifier: terminalApp)
                ?? ws.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        ws.open([URL(fileURLWithPath: folder, isDirectory: true)], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { diag.error("open terminal: \(error.localizedDescription)") }
        }
    }   // the section being dragged on the settings page

    /// Starts a new session from a handoff. The prompt always goes to the clipboard; for a CLI session,
    /// Terminal or iTerm also opens in its folder running `claude "<prompt>"` (other terminals open
    /// in the folder, with the whole command on the clipboard).
    func startFromHandoff(_ h: Handoff, desktop: Bool) {
        let prompt = handoffPrompt(h)
        let q = { (x: String) in "'" + x.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let command = "claude " + q(prompt)
        let runsCommandFiles = ["com.apple.Terminal", "com.googlecode.iterm2"].contains(terminalApp)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(desktop || runsCommandFiles ? prompt : command, forType: .string)
        withAnimation(.snappy) { justCopied = prompt }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            if self?.justCopied == prompt { withAnimation(.snappy) { self?.justCopied = nil } }
        }
        guard !desktop else { return }
        guard runsCommandFiles, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: terminalApp) else {
            openTerminal(at: h.cwd); return
        }
        // a .command file runs in a new window of Terminal or iTerm
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ClaudeUsage", isDirectory: true)
        let file = dir.appendingPathComponent("handoff-\(Int(Date().timeIntervalSince1970)).command")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // interactive login shell, so `claude` is on PATH however the shell sets it up; the file removes itself
            try "#!/bin/zsh -il\nrm -f -- \"$0\"\ncd \(q(h.cwd)) && exec \(command)\n".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        } catch {
            diag.error("handoff command file: \(error.localizedDescription)"); openTerminal(at: h.cwd); return
        }
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { diag.error("open handoff session: \(error.localizedDescription)") }
        }
    }

    @Published var checkUpdates = prefs.object(forKey: "checkUpdates") as? Bool ?? true {
        didSet { prefs.set(checkUpdates, forKey: "checkUpdates"); if checkUpdates { checkForUpdate(force: true) } else { newRelease = nil } }
    }
    @Published var newRelease: UpdateCheck.Release?

    func checkForUpdate(force: Bool = false) {
        guard checkUpdates, !demo else { return }
        let last = prefs.object(forKey: "lastUpdateCheck") as? Date ?? .distantPast
        guard force || Date().timeIntervalSince(last) > 86400 else { return }
        prefs.set(Date(), forKey: "lastUpdateCheck")
        Task {
            guard let r = await UpdateCheck.latest() else { return }   // offline or no release yet: say nothing
            newRelease = UpdateCheck.isNewer(r.version, than: appVersion) ? r : nil
        }
    }

    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var loginNeedsApproval = SMAppService.mainApp.status == .requiresApproval
    @Published var loginFailed = false

    func setLaunchAtLogin(_ on: Bool) {
        prefs.set(on, forKey: "openAtLogin")   // the choice itself (see restoreLoginItem)
        if demo { launchAtLogin = on; return }   // the Login Items entry belongs to the installed app
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginFailed = false
        } catch {
            diag.error("open at login: \(error.localizedDescription)")
            loginFailed = true
        }
        setLaunchAtLoginState()
    }

    func setLaunchAtLoginState() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled
        loginNeedsApproval = status == .requiresApproval
    }

    /// The Login Items registration belongs to the bundle ID, not to one copy of the app: unregistering
    /// any copy (another install's --uninstall, a test build) turns it off for all of them, and replacing
    /// the app can lose it too. The user's choice is kept in the defaults, so at launch a missing
    /// registration is put back.
    static func restoreLoginItem() {
        guard prefs.bool(forKey: "openAtLogin"), SMAppService.mainApp.status != .enabled else { return }
        try? SMAppService.mainApp.register()
    }

    /// --demo: made-up data for screenshots; nothing is read from this Mac or sent anywhere.
    let demo = isDemo

    func refreshMemory() {
        if demo { return }
        guard !scanningMem else { return }
        scanningMem = true
        Task.detached {
            let m = MemScanner.scan()
            await MainActor.run {
                self.mem = m
                self.memHistory = Array((self.memHistory + [m.usedFraction]).suffix(90))
                self.scanningMem = false
                if m.pressure >= 4, let top = m.apps.first {
                    let hour = Int(Date().timeIntervalSince1970) / 3600
                    Notifier.shared.send(.memory, key: "mem-\(hour)", title: L("Critical memory pressure"),
                                         body: L("%@ uses the most (%@). Swap %@.", top.name, gb(top.bytes), gb(m.swap)))
                }
            }
        }
    }

    @Published var notificationsOn = Notifier.shared.enabled { didSet { Notifier.shared.enabled = notificationsOn } }
    /// The chosen UI language (a code from `Lang.choices`); nil follows the system.
    @Published var language = Lang.saved {
        didSet { Lang.saved = language; Notifier.shared.registerButtons() }
    }
    private var lastStatus: [String: String] = [:]
    private var busySince: [String: Date] = [:]   // sessionId → when it last started working

    func refreshSessions() {
        if demo { return }
        guard !scanningSessions else { return }
        scanningSessions = true
        Task.detached {
            let list = SessionScanner.scan()
            let handoffs = HandoffScanner.scan(list)
            await MainActor.run {
                self.sessionAlerts(list)
                self.sessions = list; self.scanningSessions = false
                if self.handoffs != handoffs { self.handoffs = handoffs }
                self.handoffAlerts(handoffs, list)
            }
        }
    }

    func sessionAlerts(_ list: [SessionInfo], now: Date = Date()) {
        let first = lastStatus.isEmpty
        for s in list {
            let was = lastStatus[s.id]
            if s.status != "idle" {
                if busySince[s.id] == nil { busySince[s.id] = now }   // working since now (or since we first saw it)
            } else if let since = busySince.removeValue(forKey: s.id), !first, let was, was != "idle" {
                let worked = now.timeIntervalSince(since)
                if worked >= Notifier.shared.finishedAfter {
                    Notifier.shared.send(.finished, title: L("%@ is waiting for you", s.name),
                                         body: L("Session in %@ finished after %@.", s.folder, duration(worked)),
                                         session: s.id)
                }
            }
            // context shrank below the warnings (/compact, auto-compact): warn again when it fills up
            if s.context.limit > 0, s.contextLevel == 0 {
                Notifier.shared.forget([1, 2].map { "ctx-\(s.id)-\($0)" })
            }
            // first seen above both (launch, a big jump): one notification, the lower one counts as sent
            if s.contextLevel == 2 { Notifier.shared.markSent("ctx-\(s.id)-1") }
            for level in [1, 2] where s.contextLevel == level {
                Notifier.shared.send(.context, key: "ctx-\(s.id)-\(level)",
                                     title: L("Context %@: %d%%", s.name, Int(s.contextPercent)),
                                     body: contextAdvice(s), session: s.id, copy: s.handoffCommand ?? "/compact")
            }
        }
        lastStatus = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0.status) })
        busySince = busySince.filter { lastStatus[$0.key] != nil }   // closed sessions
    }

    /// A session just wrote a handoff nobody picked up yet: say so, with the prompt to continue.
    func handoffAlerts(_ handoffs: [Handoff], _ list: [SessionInfo], now: Date = Date()) {
        for h in handoffs where h.ready && h.next == nil && now.timeIntervalSince(h.created) < 30 * 60 {
            guard let src = list.first(where: { $0.id == h.source }) else { continue }
            Notifier.shared.send(.handoff, key: "handoff-\(h.id)",
                                 title: L("Handoff ready: %@", src.name),
                                 body: h.title + "\n" + (src.isDesktop ? L("Paste the prompt into a new session.")
                                                                       : L("Start the new session from the panel.")),
                                 session: src.id, copy: handoffPrompt(h), copyTitle: L("Copy the prompt"))
        }
    }

    private func limitAlerts() {
        for l in limits where l.kind != "session" {
            guard let hit = limitHit(l), hit != .distantFuture, hit.timeIntervalSinceNow < 2 * 86400, let f = forecast(l) else { continue }
            let stamp = Int(l.resetsAt?.timeIntervalSince1970 ?? 0) / 3600
            Notifier.shared.send(.weeklyPace, key: "pace-\(l.id)-\(stamp)",
                                 title: L("Weekly limit will run out before the reset"),
                                 body: f + " · " + resetText(l.resetsAt) + ".")
        }
        for l in limits where l.id.hasSuffix("session") || l.id.hasSuffix("weekly_all") {
            let stamp = Int(l.resetsAt?.timeIntervalSince1970 ?? 0) / 3600
            for t in Notifier.shared.limitWarnings where l.percent >= t {
                Notifier.shared.send(.limit, key: "lim-\(l.id)-\(Int(t))-\(stamp)",
                                     title: L("%@: %d%% of limit", l.label, Int(l.percent)),
                                     body: capFirst(resetText(l.resetsAt)) + ".")
            }
        }
        let d = prefs
        let (state, back) = LimitBack.check(limits, state: d.dictionary(forKey: LimitBack.stateKey) as? [String: Double] ?? [:])
        d.set(state, forKey: LimitBack.stateKey)
        for l in back {
            Notifier.shared.send(.limitBack, title: L("%@: limit is back", l.label),
                                 body: L("The limit has reset and is at %d%% now. You can carry on.", Int(l.percent)))
        }
        // fetch right after the earliest reset, so the notification doesn't wait up to 5 minutes for the timer
        backTimer?.invalidate(); backTimer = nil
        if let next = state.values.min(), next > Date().timeIntervalSince1970 {
            backTimer = Timer.scheduledTimer(withTimeInterval: next - Date().timeIntervalSince1970 + 30, repeats: false) { _ in
                Task { @MainActor in self.refresh() }
            }
        }
    }
    private var backTimer: Timer?

    /// Practical advice derived from limits + open sessions.
    var tips: [Tip] {
        var out: [Tip] = []
        if let sess = limits.first(where: { $0.id.hasSuffix("session") }), let hit = limitHit(sess), hit != .distantFuture,
           let f = forecast(sess) {
            out.append(Tip(id: "pace", icon: "speedometer",
                           text: L("%@ – slow down or give lighter tasks to a smaller model.", f),
                           urgent: true))
        }
        // the ring already says when the week runs out; the tip only when it is under a day away
        if let w = limits.first(where: { $0.id.hasSuffix("weekly_all") }), let hit = limitHit(w), hit != .distantFuture,
           hit.timeIntervalSinceNow < 86400, let f = forecast(w) {
            out.append(Tip(id: "week-pace", icon: "calendar.badge.exclamationmark",
                           text: L("%@ (%@). Ease off or move work to a smaller model.", f, resetText(w.resetsAt)),
                           urgent: true))
        } else if let w = limits.first(where: { $0.id.hasSuffix("weekly_all") }), w.percent >= 70 {
            out.append(Tip(id: "week", icon: "calendar", text: L("Weekly limit %d%% – %@.", Int(w.percent), resetText(w.resetsAt)), urgent: w.percent >= 90))
        }
        for s in sessions {
            if s.contextLevel >= 1 {
                out.append(Tip(id: "ctx-\(s.id)", icon: "rectangle.stack.badge.minus",
                               text: L("%@: context %d%%. %@", s.name, Int(s.contextPercent), contextAdvice(s)),
                               urgent: s.contextLevel >= 2))
            }
        }
        if mem.pressure >= 2 {
            let idleCC = sessions.filter { $0.status == "idle" && $0.idleFor > 3600 }
            let idleBytes = idleCC.reduce(UInt64(0)) { $0 + (mem.perPid[$1.pid] ?? 0) }
            var t = L("Memory under pressure (%@, swap %@).", mem.pressureText, gb(mem.swap))
            if let top = mem.apps.first { t += " " + L("Top: %@ %@.", top.name, gb(top.bytes)) }
            if idleBytes > 300_000_000 {
                t += " " + L("%d sessions idle for over 1 h hold %@ – close them.", idleCC.count, gb(idleBytes))
            }
            out.append(Tip(id: "mem", icon: "memorychip", text: t, urgent: mem.pressure >= 4))
        }
        let cold = sessions.filter { $0.contextLevel == 0 && $0.cacheExpired && $0.context.tokens >= 150_000 }
        if !cold.isEmpty {
            let names = cold.prefix(3).map(\.name).joined(separator: ", ") + (cold.count > 3 ? " +\(cold.count - 3)" : "")
            out.append(Tip(id: "cache", icon: "snowflake",
                           text: L("Cold cache: %@. The next message re-reads the whole context (150k+). For a new topic, start a new session.", names),
                           urgent: false))
        }
        return out
    }

    func loadDemo() {
        let now = Date()
        let weekReset = now.addingTimeInterval(4.6 * 86400)          // ~2.4 days into the week
        let weekStart = weekReset.addingTimeInterval(-7 * 86400)
        // busier in working hours, scaled so the last sample meets the current 38 %
        let hours = Array(stride(from: 0.0, through: now.timeIntervalSince(weekStart) / 3600 - 0.5, by: 1.5))
        var acc = 0.0
        let raw = hours.map { h -> Double in acc += (9...19).contains(h.truncatingRemainder(dividingBy: 24)) ? 1 : 0.1; return acc }
        let week = zip(hours, raw).map { LimitSample(t: weekStart.addingTimeInterval($0 * 3600), p: ($1 / (raw.last ?? 1) * 37).rounded()) }
        LimitHistory.setDemo(["weekly_all": week])
        limits = [
            LimitItem(id: "0-session", kind: "session", model: nil, percent: 27, resetsAt: now.addingTimeInterval(3.4 * 3600), severity: "normal"),
            LimitItem(id: "1-weekly_all", kind: "weekly_all", model: nil, percent: 38, resetsAt: weekReset, severity: "normal"),
            LimitItem(id: "2-weekly_scoped", kind: "weekly_scoped", model: "Opus", percent: 21, resetsAt: weekReset, severity: "normal")]
        plan = "Max 5x"
        updated = now; failure = nil

        var l = LocalStats()
        l.todayTokens = 84_300_000; l.todayOutput = 412_000; l.todayMessages = 386; l.todaySessions = 4
        l.daily = [96, 141, 12, 0, 118, 163, 84].map { $0 * 1_000_000 }
        l.weekTokens = l.daily.reduce(0, +)
        l.topModel = "Opus 5.6"
        l.byProject = [Share(id: "storefront", tokens: 312_000_000), Share(id: "gateway", tokens: 201_000_000),
                       Share(id: "docs", tokens: 46_000_000), Share(id: "design-system", tokens: 28_000_000),
                       Share(id: "scratch", tokens: 17_000_000), Share(id: "~", tokens: 10_000_000)]
        l.byModel = [Share(id: "Opus 5.6", tokens: 431_000_000), Share(id: "Sonnet 5.6", tokens: 158_000_000),
                     Share(id: "Haiku 5.5", tokens: 25_000_000)]
        local = l

        func sub(_ d: String, _ m: String, mins: Double, running: Bool, tok: Int, tools: Int) -> SubagentInfo {
            SubagentInfo(id: d, description: d, type: "general-purpose", model: m, start: now.addingTimeInterval(-mins * 60),
                         end: running ? nil : now.addingTimeInterval(-mins * 30), running: running, tokens: tok, toolCalls: tools)
        }
        func ses(_ id: String, _ name: String, _ folder: String, _ status: String, up: Double, idle: Double,
                 ctx: Int, tok: Int, subs: [SubagentInfo] = []) -> SessionInfo {
            var x = SessionInfo(id: id, pid: Int32(40_000 + abs(id.hashValue % 9_000)), name: name, folder: folder, cwd: "~/code/" + folder, status: status, kind: "",
                                startedAt: now.addingTimeInterval(-up * 60), updatedAt: now.addingTimeInterval(-idle * 60), subagents: subs)
            x.context = ContextInfo(tokens: ctx, limit: 1_000_000, model: "claude-opus-5-6", cacheTTL: 3600)
            x.entrypoint = id == "d4" ? "claude-desktop" : "cli"
            x.handoffCommand = "/session-handoff"
            local.perSession[id] = tok
            return x
        }
        sessions = [
            ses("d1", "Checkout redesign", "storefront", "busy", up: 48, idle: 0, ctx: 412_000, tok: 31_400_000,
                subs: [sub("Audit payment form states", "Sonnet 5.6", mins: 6, running: true, tok: 820_000, tools: 23)]),
            ses("d2", "Fix flaky e2e tests", "storefront", "shell", up: 22, idle: 0, ctx: 168_000, tok: 9_800_000),
            ses("d3", "API rate limiter", "gateway", "idle", up: 95, idle: 4, ctx: 744_000, tok: 21_700_000),
            ses("d4", "Release notes 2.4", "docs", "idle", up: 130, idle: 74, ctx: 92_000, tok: 3_100_000)]
        handoffs = [
            Handoff(id: "~/code/docs/.claude/handoffs/release-notes-2-4.md", title: "Release notes 2.4: draft done, next = screenshots",
                    created: now.addingTimeInterval(-6 * 60), cwd: "~/code/docs", source: "d4", sourceName: "Release notes 2.4"),
            Handoff(id: "~/code/gateway/.claude/handoffs/rate-limiter.md", title: "Rate limiter: token bucket in, next = Redis store",
                    created: now.addingTimeInterval(-100 * 60), cwd: "~/code/gateway", source: "d0", sourceName: "Rate limiter design",
                    next: "d3", nextName: "API rate limiter")]
        openSessions = ["d1"]
        sessionsOpen = true

        var m = MemStats()
        let gib: UInt64 = 1 << 30
        m.total = 32 * gib; m.app = 14 * gib; m.wired = 4 * gib; m.compressed = 3 * gib
        m.used = m.app + m.wired + m.compressed; m.swap = gib / 2; m.pressure = 1
        m.apps = [AppMem(id: "Claude Code", bytes: 3 * gib, processes: 31, isClaudeCode: true),
                  AppMem(id: "Google Chrome", bytes: 5 * gib / 2, processes: 24, isClaudeCode: false),
                  AppMem(id: "Claude", bytes: 2 * gib, processes: 12, isClaudeCode: false),
                  AppMem(id: "Slack", bytes: gib, processes: 6, isClaudeCode: false),
                  AppMem(id: "Xcode", bytes: 900 << 20, processes: 3, isClaudeCode: false)]
        mem = m
        memHistory = (0..<90).map { 0.62 + 0.04 * sin(Double($0) / 9) }
    }

    func start() {
        refresh()
        refreshSessions()
        refreshMemory()
        fastTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            Task { @MainActor in self.refreshSessions(); self.refreshMemory() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in
            Task { @MainActor in self.refresh(); self.checkForUpdate() }
        }
        checkForUpdate(force: true)
    }

    private var refreshing = false   // one refresh at a time: the timer and refresh clicks don't stack up
    private var lastRefresh = Date.distantPast   // when the last refresh began

    /// Opening the panel: the limits can be up to 5 minutes old, so fetch them again, unless a fetch
    /// began less than 45 s ago or is still running. After a 429, RemoteUsage.fetch() still waits
    /// out the API's Retry-After without sending a request.
    func refreshOnOpen() {
        guard !demo, Date().timeIntervalSince(lastRefresh) >= 45 else { return }
        refresh()
    }

    func refresh() {
        if demo { return }
        refreshSessions()
        guard !refreshing else { return }
        refreshing = true
        lastRefresh = Date()
        Task.detached {
            // the log scan runs beside the limits fetch: on a first launch it reads 7 days of logs
            // (10–20 s), and the limits, which take a second, used to wait for it
            async let scanned = LocalScanner.scan()
            let remote = await RemoteUsage.fetch()
            await MainActor.run {
                switch remote {
                case .success(let r):
                    diag.notice("limits: \(r.limits.map { "\($0.kind) \(Int($0.percent))%" }.joined(separator: ", "))")
                    LimitHistory.record(r.limits)
                    LimitsCache.write(r.limits, plan: r.plan)   // for --statusline
                    self.limits = r.limits; self.plan = r.plan
                    self.updated = Date(); self.failure = nil; self.needsLogin = false
                    self.limitAlerts()
                case .failure(let e):
                    diag.error("limits failed: \(e.message)")
                    self.failure = e; self.needsLogin = e.needsLogin
                }
            }
            let local = await scanned
            await MainActor.run {
                self.local = local
                self.refreshing = false
            }
        }
    }
}

/// Once a day: is there a newer release on GitHub? Public API, no token, nothing about this Mac is sent.
enum UpdateCheck {
    struct Release { let version: String; let url: URL }

    static func latest() async -> Release? {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repoSlug)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 10
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let url = (json["html_url"] as? String).flatMap(URL.init(string:)) else { return nil }
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, url: url)
    }

    /// "1.10.0" > "1.9.2"; a missing part counts as 0.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}

struct WidgetError: Error {
    /// Made each time it is shown, so an error on screen follows a language change.
    private let text: @Sendable () -> String
    let tokenStale: Bool   // the CLI can fix it by refreshing its token (expired / rejected)
    let needsLogin: Bool   // only a new `claude` → /login fixes it
    var message: String { text() }

    init(message: @autoclosure @escaping @Sendable () -> String, tokenStale: Bool = false, needsLogin: Bool = false) {
        text = message; self.tokenStale = tokenStale; self.needsLogin = needsLogin
    }
}

enum RemoteUsage {
    struct Result { let limits: [LimitItem]; let plan: String }

    /// The Claude Code login from the Keychain. `security` can wait indefinitely (an access prompt nobody
    /// sees, a busy Keychain), so it gets 10 seconds: a stuck one used to hold its refresh forever.
    static func credentials() -> (login: [String: Any]?, timedOut: Bool) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
        do { try p.run() } catch { return (nil, false) }
        var timedOut = false
        let timer = DispatchWorkItem { if p.isRunning { timedOut = true; p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        timer.cancel()
        guard !timedOut, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (nil, timedOut) }
        return (json["claudeAiOauth"] as? [String: Any], false)
    }

    /// "max" + "default_claude_max_5x" → "Max 5x" (it read "Max · Max 5x"); another plan with a Max tier
    /// keeps both, e.g. "Team · Max 5x".
    static func planName(_ sub: String?, _ tier: String?) -> String {
        let s = (sub ?? "").capitalized
        guard let t = tier, let r = t.range(of: #"max_(\d+)x"#, options: .regularExpression) else { return s }
        let max = "Max " + t[r].replacingOccurrences(of: "max_", with: "")
        return s.isEmpty || s == "Max" ? max : s + " · " + max
    }

    /// The access token lives ~8 h; Claude Code refreshes it only when the CLI runs, and the desktop app
    /// doesn't touch the Keychain item. So when the token is (nearly) expired or rejected, let the CLI
    /// refresh it (`claude auth status`) and try once more. The widget itself never stores a token.
    static func fetch() async -> Swift.Result<Result, WidgetError> {
        // after a 429, don't ask again before the API said we may (refresh clicks included)
        if let until = rateLimitedUntil, until > Date() { return .failure(rateLimited(until)) }
        let first = await fetchOnce()
        guard case .failure(let e) = first, e.tokenStale, refreshTokenViaCLI() else { return first }
        return await fetchOnce()
    }

    nonisolated(unsafe) private static var lastCLIRefresh = Date.distantPast
    nonisolated(unsafe) private static var rateLimitedUntil: Date?

    static func rateLimited(_ until: Date) -> WidgetError {
        WidgetError(message: L("Claude is rate-limiting usage requests (429). Trying again at %@.", until.shown()))
    }

    /// Runs `claude auth status` with the desktop app's env token removed, so the CLI uses (and refreshes)
    /// its Keychain login. At most once per 10 minutes. Returns false when it didn't run.
    static func refreshTokenViaCLI() -> Bool {
        guard Date().timeIntervalSince(lastCLIRefresh) > 600 else { return false }
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let bin = [home.appendingPathComponent(".local/bin/claude").path, "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return false }
        lastCLIRefresh = Date()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["auth", "status"]
        p.currentDirectoryURL = home
        p.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CLAUDE_CODE_") && !$0.key.hasPrefix("ANTHROPIC_") }
        p.standardOutput = Pipe(); p.standardError = Pipe(); p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { if p.isRunning { p.terminate() } }
        p.waitUntilExit()
        return true
    }

    static var relogin: String { L("run claude in Terminal and /login") }

    static func fetchOnce() async -> Swift.Result<Result, WidgetError> {
        let (login, timedOut) = credentials()
        if timedOut {
            return .failure(WidgetError(message: L("The Keychain isn't answering (maybe an access prompt is waiting). Will try again.")))
        }
        guard let c = login else {
            return .failure(WidgetError(message: L("Claude Code login not found – %@", relogin), needsLogin: true))
        }
        // The desktop app passes its own token to its sessions and doesn't touch the Keychain item,
        // so the CLI login there can end (loginEnded, empty token) while Claude Code keeps working.
        guard let token = c["accessToken"] as? String, !token.isEmpty, c["loginEnded"] == nil else {
            return .failure(WidgetError(message: L("Claude Code CLI login ended – %@", relogin), needsLogin: true))
        }
        // refresh a little ahead of expiry, so the next 5-minute tick doesn't hit a dead token
        if let exp = c["expiresAt"] as? Double, exp > 0, exp / 1000 < Date().timeIntervalSince1970 + 300 {
            if exp / 1000 < Date().timeIntervalSince1970 {
                return .failure(WidgetError(message: L("Token expired – %@", relogin), tokenStale: true, needsLogin: true))
            }
            _ = refreshTokenViaCLI()   // still valid for a few minutes: use it now, the CLI renews it
        }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.timeoutInterval = 15
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, http.statusCode == 429 {
                // Retry-After in seconds when the API sends it, else wait 5 minutes (one normal refresh)
                let wait = (http.value(forHTTPHeaderField: "Retry-After")).flatMap(Double.init) ?? 300
                let until = Date().addingTimeInterval(min(max(wait, 60), 3600))
                rateLimitedUntil = until
                return .failure(rateLimited(until))
            }
            rateLimitedUntil = nil
            if (resp as? HTTPURLResponse)?.statusCode == 401 {
                return .failure(WidgetError(message: L("Token rejected (401) – %@", relogin), tokenStale: true, needsLogin: true))
            }
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let arr = json["limits"] as? [[String: Any]] else {
                return .failure(WidgetError(message: L("The limits API returned an error (HTTP %d).", status)))
            }
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let iso2 = ISO8601DateFormatter()
            let items: [LimitItem] = arr.enumerated().map { i, l in
                let kind = l["kind"] as? String ?? "?"
                let scope = l["scope"] as? [String: Any]
                let model = (scope?["model"] as? [String: Any])?["display_name"] as? String
                let r = l["resets_at"] as? String ?? ""
                return LimitItem(id: "\(i)-\(kind)", kind: kind, model: model,
                                 percent: (l["percent"] as? NSNumber)?.doubleValue ?? 0,
                                 resetsAt: iso.date(from: r) ?? iso2.date(from: r),
                                 severity: l["severity"] as? String ?? "normal")
            }
            return .success(Result(limits: items,
                                   plan: planName(c["subscriptionType"] as? String, c["rateLimitTier"] as? String)))
        } catch {
            return .failure(WidgetError(message: L("Can't reach Anthropic (offline?). Trying again in 5 min.")))
        }
    }
}

/// Claude Code usage from the local logs (~/.claude/projects/**/*.jsonl). The logs only grow, so each
/// file is read on from where the previous scan stopped: a refresh parses just the new lines instead of
/// the whole week (hundreds of MB, seconds of CPU). Parsed replies are kept per file for 7 days.
enum LocalScanner {
    struct Entry: Codable {
        let key: String          // requestId + message id; the same reply can be logged more than once
        let date: Date
        let session: String?, model: String?
        let total: Int, output: Int
    }
    struct FileState: Codable {
        var offset: UInt64 = 0
        var created: Date?       // a log replaced by another of the same or larger size is read again
        var entries: [Entry] = []
        var cwd: String?         // the folder Claude Code ran in (first logged reply), for usage per project
    }

    nonisolated(unsafe) private static var files: [String: FileState] = [:]
    nonisolated(unsafe) private static var loaded = false
    private static let lock = NSLock()   // the timer and a manual refresh can scan at the same time

    /// The parsed state survives restarts, so a launch reads only what was logged since the widget last
    /// ran instead of the whole week. Same data as the logs (session ids, models, token counts), local only.
    private static let cacheURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ClaudeUsage/log-scan-cache.plist")
    private static let cacheFormat = 2   // 2: FileState.cwd

    private struct Cache: Codable { let format: Int; let files: [String: FileState] }

    private static func loadCache() {
        guard let d = try? Data(contentsOf: cacheURL),
              let c = try? PropertyListDecoder().decode(Cache.self, from: d), c.format == cacheFormat else { return }
        files = c.files
    }

    private static func saveCache() {
        let enc = PropertyListEncoder(); enc.outputFormat = .binary
        guard let d = try? enc.encode(Cache(format: cacheFormat, files: files)) else { return }
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: cacheURL, options: .atomic)
    }

    static func scan() -> LocalStats {
        lock.lock(); defer { lock.unlock() }
        if !loaded { loadCache(); loaded = true }
        var changed = false
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        guard let weekStart = cal.date(byAdding: .day, value: -6, to: today),
              let en = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .creationDateKey]) else { return LocalStats() }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var order: [String] = []   // enumeration order, so duplicates resolve as they always did
        for case let url as URL in en where url.pathExtension == "jsonl" {
            guard let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .creationDateKey]),
                  let m = v.contentModificationDate, m >= weekStart else { continue }
            let size = UInt64(v.fileSize ?? 0)
            var st = files[url.path] ?? FileState(created: v.creationDate)
            // shorter than before, or another file under the same name: read it again from the start
            if size < st.offset || st.created != v.creationDate { st = FileState(created: v.creationDate) }
            if size > st.offset { read(url, into: &st, iso: iso); changed = true }
            let before = st.entries.count
            st.entries.removeAll { $0.date < weekStart }
            if st.entries.count != before { changed = true }
            files[url.path] = st
            order.append(url.path)
        }
        let live = Set(order)
        if files.keys.contains(where: { !live.contains($0) }) { changed = true }
        files = files.filter { live.contains($0.key) }
        if changed { saveCache() }

        var s = LocalStats()
        var seen = Set<String>(), sessions = Set<String>(), models: [String: Int] = [:]
        let projectOf = projectPaths(order: order, root: root)
        let depth = root.standardizedFileURL.pathComponents.count
        var weekProjects: [String: Int] = [:], weekModels: [String: Int] = [:]
        for path in order {
            let comps = URL(fileURLWithPath: path).pathComponents
            let dir = comps.count > depth ? comps[depth] : "?"
            let project = projectOf[dir] ?? dir
            for e in files[path]?.entries ?? [] {
                if !e.key.isEmpty, !seen.insert(e.key).inserted { continue }
                weekProjects[project, default: 0] += e.total
                if let m = e.model, !m.hasPrefix("<") { weekModels[prettyModel(m), default: 0] += e.total }
                let day = cal.dateComponents([.day], from: weekStart, to: cal.startOfDay(for: e.date)).day ?? 0
                if (0..<7).contains(day) { s.daily[day] += e.total }
                s.weekTokens += e.total
                if let sid = e.session { s.perSession[sid, default: 0] += e.total }
                if e.date >= today {
                    s.todayTokens += e.total; s.todayOutput += e.output; s.todayMessages += 1
                    if let sid = e.session { sessions.insert(sid) }
                    if let model = e.model { models[model, default: 0] += e.total }
                }
            }
        }
        s.todaySessions = sessions.count
        let names = projectNames(Set(weekProjects.keys))
        s.byProject = weekProjects.filter { $0.value > 0 }
            .map { Share(id: names[$0.key] ?? $0.key, tokens: $0.value) }.sorted { $0.tokens > $1.tokens }
        s.byModel = weekModels.filter { $0.value > 0 }.map { Share(id: $0.key, tokens: $0.value) }.sorted { $0.tokens > $1.tokens }
        if let top = models.max(by: { $0.value < $1.value })?.key {
            s.topModel = prettyModel(top)
        }
        return s
    }

    /// Parses the complete lines after `st.offset` and moves the offset past them. A last line without
    /// a newline is still being written and waits for the next scan.
    private static func read(_ url: URL, into st: inout FileState, iso: ISO8601DateFormatter) {
        guard let h = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? h.close() }
        guard (try? h.seek(toOffset: st.offset)) != nil, let data = try? h.readToEnd(),
              let lastNewline = data.lastIndex(of: 0x0A) else { return }
        let chunk = data[data.startIndex...lastNewline]
        st.offset += UInt64(chunk.count)
        guard let text = String(data: chunk, encoding: .utf8) else { return }
        var parsed: [Entry] = []
        var cwd = st.cwd
        text.enumerateLines { line, _ in
            guard line.contains("\"type\":\"assistant\""), line.contains("\"usage\""),
                  let d = line.data(using: .utf8),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let ts = o["timestamp"] as? String, let date = iso.date(from: ts),
                  let msg = o["message"] as? [String: Any], let u = msg["usage"] as? [String: Any] else { return }
            func n(_ k: String) -> Int { (u[k] as? NSNumber)?.intValue ?? 0 }
            if cwd == nil { cwd = o["cwd"] as? String }
            let out = n("output_tokens")
            parsed.append(Entry(key: (o["requestId"] as? String ?? "") + (msg["id"] as? String ?? ""),
                                    date: date, session: o["sessionId"] as? String, model: msg["model"] as? String,
                                    total: n("input_tokens") + out + n("cache_creation_input_tokens") + n("cache_read_input_tokens"),
                                    output: out))
        }
        st.entries += parsed
        st.cwd = cwd
    }

    /// Project names for the log folders under ~/.claude/projects (one folder per directory Claude Code
    /// was started in, named after its path with / and . turned into -). The real path comes from the
    /// logs themselves; worktrees under <repo>/.claude/worktrees count as their repository.
    static func projectPaths(order: [String], root: URL) -> [String: String] {
        let depth = root.standardizedFileURL.pathComponents.count
        var exact: [String: String] = [:], first: [String: String] = [:]
        for path in order {
            let comps = URL(fileURLWithPath: path).pathComponents
            guard comps.count > depth, let cwd = files[path]?.cwd else { continue }
            let dir = comps[depth]
            if SessionScanner.projectDir(for: cwd) == dir { exact[dir] = cwd } else if first[dir] == nil { first[dir] = cwd }
        }
        return first.merging(exact) { $1 }.mapValues { cwd in
            if let r = cwd.range(of: "/.claude/worktrees/") { return String(cwd[..<r.lowerBound]) }
            return cwd
        }
    }

    /// Short, unique names: the folder name, or parent/folder when two projects share a folder name.
    static func projectNames(_ paths: Set<String>) -> [String: String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        func last(_ p: String, _ n: Int) -> String {
            if p == home { return "~" }
            guard p.hasPrefix("/") else { return p }   // no path in the logs: the folder's own name
            return URL(fileURLWithPath: p).pathComponents.filter { $0 != "/" }.suffix(n).joined(separator: "/")
        }
        let counts = Dictionary(grouping: paths, by: { last($0, 1) }).mapValues(\.count)
        return Dictionary(uniqueKeysWithValues: paths.map { ($0, counts[last($0, 1), default: 0] > 1 ? last($0, 2) : last($0, 1)) })
    }
}

// MARK: - Formatting

func compact(_ n: Int) -> String {
    let d = Double(n)
    if d >= 1e9 { return L("%@B", decimal(d / 1e9, 1)) }
    if d >= 1e6 { return decimal(d / 1e6, 1) + "M" }
    if d >= 1e3 { return decimal(d / 1e3, 0) + "k" }
    return "\(n)"
}

func resetText(_ d: Date?) -> String {
    guard let d else { return "" }
    let secs = Int(d.timeIntervalSinceNow)
    if secs <= 0 { return L("resets now") }
    if secs < 86400 {
        let h = secs / 3600, m = (secs % 3600) / 60
        let left = h > 0 ? L("%d h %d min", h, m) : L("%d min", m)
        return L("resets in %@", left)
    }
    return L("resets %@", d.shownWithWeekday)
}

extension String { var nonEmpty: String? { isEmpty ? nil : self } }

/// One piece of the menu bar text next to the ✳ icon. The status item and the preview on the settings
/// page draw the same pieces, so the preview is always what you get.
struct MenuBarPart {
    enum Kind { case text, mark, dot }   // digits, the small ▲ memory mark, the ● of working sessions
    let text: String
    let color: NSColor
    var kind = Kind.text
}

extension UsageStore {
    var menuBarParts: [MenuBarPart] {
        let session = limits.first { $0.id.hasSuffix("session") }
        let weekly = limits.first { $0.id.hasSuffix("weekly_all") }
        let stale = error != nil
        func color(_ item: LimitItem?) -> NSColor {
            if stale { return .tertiaryLabelColor }
            if let p = item?.percent, p >= 70 { return NSColor(usageColor(p)) }
            return .labelColor
        }
        func number(_ item: LimitItem?) -> String { item.map { "\(Int($0.percent))" } ?? "–" }
        let mark = stale ? "?" : ""
        var out: [MenuBarPart] = []
        switch menuBarShows {
        case "icon":
            if stale { out.append(MenuBarPart(text: " ?", color: .tertiaryLabelColor)) }
        case "weekly":
            out.append(MenuBarPart(text: " " + percent(number(weekly)) + mark, color: color(weekly)))
        case "both":
            out.append(MenuBarPart(text: " " + number(session), color: color(session)))
            out.append(MenuBarPart(text: " · ", color: .tertiaryLabelColor))
            out.append(MenuBarPart(text: percent(number(weekly)) + mark, color: color(weekly)))
        default:
            out.append(MenuBarPart(text: " " + percent(number(session)) + mark, color: color(session)))
        }
        if mem.pressure >= 2 {
            out.append(MenuBarPart(text: " ▲", color: mem.pressure >= 4 ? .systemRed : .systemOrange, kind: .mark))
        }
        if tips.contains(where: \.urgent) { out.append(MenuBarPart(text: " ⚠︎", color: .systemOrange)) }
        let busy = menuBarBusy ? sessions.filter { $0.status != "idle" }.count : 0
        if busy > 0 {
            out.append(MenuBarPart(text: " ●", color: .systemGreen, kind: .dot))
            out.append(MenuBarPart(text: "\(busy)", color: .labelColor))
        }
        return out
    }
}

func capFirst(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

func duration(_ secs: TimeInterval) -> String {
    let t = Int(max(0, secs))
    if t < 60 { return L("%d s", t) }
    if t < 3600 { return L("%d min", t / 60) }
    if t < 86400 { return L("%d h %d min", t / 3600, (t % 3600) / 60) }
    return L("%d d %d h", t / 86400, (t % 86400) / 3600)
}

struct LimitSample: Codable { let t: Date; let p: Double }

/// Limits you used up (100 %): remembered until they reset, then "limit is back" is sent once.
/// State: limit key → its reset time, saved in UserDefaults so a restart while you wait keeps it.
enum LimitBack {
    static let stateKey = "usedUpLimits"

    /// Pure, so it can be tested: the new state and the limits that came back since the last fetch.
    static func check(_ limits: [LimitItem], state: [String: Double], now: Date = Date()) -> (state: [String: Double], back: [LimitItem]) {
        var state = state, back: [LimitItem] = []
        for l in limits {
            let k = LimitHistory.key(l)
            if l.percent >= 100 {
                state[k] = (l.resetsAt ?? now).timeIntervalSince1970
            } else if state.removeValue(forKey: k) != nil {
                back.append(l)
            }
        }
        // a limit that stopped coming in the response: forget it a day after its reset
        let seen = Set(limits.map(LimitHistory.key))
        state = state.filter { seen.contains($0.key) || now.timeIntervalSince1970 - $0.value < 86400 }
        return (state, back)
    }
}

/// Plan limit values over time, kept 8 days in ~/Library/Application Support/ClaudeUsage/limit-history.json.
/// A sample is stored when the value changes, or every 30 minutes when it doesn't.
enum LimitHistory {
    private static let lock = NSLock()
    private static let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ClaudeUsage/limit-history.json")
    nonisolated(unsafe) private static var data: [String: [LimitSample]] = {
        guard let d = try? Data(contentsOf: url) else { return [:] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return (try? dec.decode([String: [LimitSample]].self, from: d)) ?? [:]
    }()

    static func key(_ l: LimitItem) -> String { l.kind + (l.model.map { "-" + $0 } ?? "") }

    /// --demo: replace the history in memory only (the file is never written in demo mode).
    static func setDemo(_ d: [String: [LimitSample]]) { lock.lock(); data = d; lock.unlock() }

    static func record(_ items: [LimitItem], at now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        var changed = false
        for l in items {
            var arr = data[key(l)] ?? []
            if let last = arr.last, last.p == l.percent, now.timeIntervalSince(last.t) < 1800 { continue }
            arr.append(LimitSample(t: now, p: l.percent))
            arr.removeAll { now.timeIntervalSince($0.t) > 8 * 86400 }
            data[key(l)] = arr
            changed = true
        }
        guard changed else { return }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? enc.encode(data).write(to: url, options: .atomic)
    }

    /// Samples of this limit's current window (since its last reset).
    static func window(_ l: LimitItem) -> [LimitSample] {
        lock.lock(); defer { lock.unlock() }
        guard let reset = l.resetsAt else { return [] }
        let start = reset.addingTimeInterval(-windowLength(l))
        return (data[key(l)] ?? []).filter { $0.t >= start }
    }
}

/// The last fetched plan limits in ~/Library/Application Support/ClaudeUsage/limits.json, written by the
/// running widget after each successful fetch, so `--statusline` (run by Claude Code after every message)
/// shows them without its own API call. Percents, reset times and forecasts only: no token, no account.
enum LimitsCache {
    struct Limit: Codable {
        let kind: String
        let model: String?
        let percent: Double
        let resetsAt: Date?
        /// When it runs out at the current pace; nil when it lasts until the reset or there is no forecast yet.
        let runsOutAt: Date?
    }
    struct File: Codable {
        var format = 1
        let fetchedAt: Date
        let plan: String
        let limits: [Limit]
    }

    static let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ClaudeUsage/limits.json")

    static func write(_ items: [LimitItem], plan: String, at now: Date = Date()) {
        let limits = items.map { l -> Limit in
            let hit = limitHit(l, now: now)
            return Limit(kind: l.kind, model: l.model, percent: l.percent, resetsAt: l.resetsAt,
                         runsOutAt: hit == .distantFuture ? nil : hit)
        }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970; enc.outputFormatting = .sortedKeys
        guard let d = try? enc.encode(File(fetchedAt: now, plan: plan, limits: limits)) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: url, options: .atomic)
    }

    static func read(from url: URL = url) -> File? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return try? dec.decode(File.self, from: d)
    }
}

func windowLength(_ l: LimitItem) -> TimeInterval { l.kind == "session" ? 5 * 3600 : 7 * 86400 }

/// `--statusline`: one line for Claude Code's `statusLine` command. Claude Code pipes a JSON object
/// (model, session, transcript, context window) on stdin; the plan limits come from `LimitsCache`,
/// which the running widget writes. No network, no Keychain, no log scan: it runs after every message.
enum StatusLine {
    struct Input {
        var model: String?          // display name, e.g. "Opus 5.6"
        var contextPercent: Double?
        var cwd: String?
        var transcript: String?
    }

    /// Older than this, the cached limits show dim with their age (the widget fetches every 5 minutes).
    static let staleAfter: TimeInterval = 15 * 60

    static func parse(_ data: Data) -> Input {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return Input() }
        var i = Input()
        let model = o["model"] as? [String: Any]
        i.model = (model?["display_name"] as? String) ?? (model?["id"] as? String).map(prettyModel)
        // "Opus 5.6 (1M context)" → "Opus 5.6": the context column says how full it is
        if let m = i.model, let r = m.range(of: " (") { i.model = String(m[..<r.lowerBound]) }
        i.cwd = (o["workspace"] as? [String: Any])?["current_dir"] as? String ?? o["cwd"] as? String
        i.transcript = o["transcript_path"] as? String
        if let cw = o["context_window"] as? [String: Any] {
            if let p = (cw["used_percentage"] as? NSNumber)?.doubleValue {
                i.contextPercent = p
            } else if let u = cw["current_usage"] as? [String: Any], let size = (cw["context_window_size"] as? NSNumber)?.doubleValue, size > 0 {
                // the last request's input; total_input_tokens is the whole session's sum, not the context
                let used = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"]
                    .reduce(0.0) { $0 + ((u[$1] as? NSNumber)?.doubleValue ?? 0) }
                i.contextPercent = used / size * 100
            }
        }
        return i
    }

    enum Tone { case plain, dim, context, warn, alert, limit }

    /// Pure, so it can be tested: the line for this input and cache at `now`.
    static func render(_ input: Input, cache: LimitsCache.File?, handoff: String?, now: Date = Date(), color: Bool = true) -> String {
        func paint(_ s: String, _ t: Tone) -> String {
            guard color else { return s }
            let code: String
            switch t {
            case .plain: return s
            case .dim: code = "2"
            case .context: code = "38;2;102;191;255"     // the widget's context bar blue
            case .limit: code = "38;2;217;120;87"        // Claude terracotta, like the rings below 70 %
            case .warn: code = "38;2;255;184;77"
            case .alert: code = "38;2;255;97;89"
            }
            return "\u{1B}[\(code)m\(s)\u{1B}[0m"
        }
        var parts: [String] = []
        if let m = input.model, !m.isEmpty { parts.append(m) }

        if let p = input.contextPercent {
            let level = p >= ContextWarn.second ? 2 : p >= ContextWarn.first ? 1 : 0
            var s = paint("ctx " + percent(Int(p.rounded())), level == 2 ? .alert : level == 1 ? .warn : .context)
            if level >= 1, let cmd = handoff { s += " " + paint("→ \(cmd)", level == 2 ? .alert : .warn) }
            else if level == 2 { s += " " + paint("→ /compact", .alert) }
            parts.append(s)
        }

        guard let cache else {
            parts.append(paint(L("limits ? (start ClaudeUsage)"), .dim))
            return parts.joined(separator: " · ")
        }
        let age = now.timeIntervalSince(cache.fetchedAt)
        let stale = age > staleAfter
        func limit(_ name: String, _ l: LimitsCache.Limit?) -> String {
            // a window that has reset since the fetch: the cached percent no longer says anything
            guard let l, (l.resetsAt ?? .distantFuture) > now else { return paint("\(name) ?", .dim) }
            let text = name + " " + percent(Int(l.percent.rounded()))
            if stale { return paint(text, .dim) }
            var s = paint(text, l.percent >= 90 ? .alert : l.percent >= 70 ? .warn : .limit)
            if let hit = l.runsOutAt, hit > now, hit < (l.resetsAt ?? .distantFuture) {
                s += " " + paint(L("↘ runs out %@", l.kind == "session" ? hit.shown() : hit.shownWithWeekday), .warn)
            }
            return s
        }
        parts.append(limit("5h", cache.limits.first { $0.kind == "session" }))
        parts.append(limit(L("week"), cache.limits.first { $0.kind == "weekly_all" }))
        // per-model weekly limits only when they matter
        for l in cache.limits where l.kind != "session" && l.kind != "weekly_all" && l.percent >= 70 {
            parts.append(limit(L("week %@", l.model ?? l.kind), l))
        }
        if stale { parts.append(paint(L("%@ old", duration(age)), .dim)) }
        return parts.joined(separator: " · ")
    }

    static func run(arguments: [String]) {
        var input = Input()
        if isatty(STDIN_FILENO) == 0 { input = parse(FileHandle.standardInput.readDataToEndOfFile()) }
        // no context from Claude Code (older versions, before the first reply): the transcript's last request
        if input.contextPercent == nil, let t = input.transcript, !t.isEmpty {
            let c = SessionScanner.context(of: URL(fileURLWithPath: t))
            if c.limit > 0, c.tokens > 0 {
                input.contextPercent = Double(c.tokens) / Double(c.limit) * 100
                if input.model == nil, !c.model.isEmpty { input.model = c.model }
            }
        }
        let color = !arguments.contains("--no-color") && ProcessInfo.processInfo.environment["NO_COLOR"] == nil
        let handoff = (input.contextPercent ?? 0) >= ContextWarn.first ? HandoffSupport.command(cwd: input.cwd ?? NSHomeDirectory()) : nil
        // CLAUDE_USAGE_LIMITS_FILE: read another cache file (tests), never written
        let file = ProcessInfo.processInfo.environment["CLAUDE_USAGE_LIMITS_FILE"].map { URL(fileURLWithPath: $0) } ?? LimitsCache.url
        print(render(input, cache: LimitsCache.read(from: file), handoff: handoff, color: color))
    }
}

/// When the limit runs out at the current pace (.distantFuture = lasts until the reset, nil = not enough
/// data yet). Session: the average since the window started. Weekly limits: the pace of the last 24 h
/// from the stored history (once it covers 6 h), else the average since the week started.
func limitHit(_ item: LimitItem, now: Date = Date()) -> Date? {
    guard let reset = item.resetsAt, item.percent >= 1, let r = limitPace(item, now: now) else { return nil }
    guard r > 0 else { return .distantFuture }
    let hitAt = now.addingTimeInterval((100 - item.percent) / r)
    return hitAt >= reset ? .distantFuture : hitAt
}

/// The current pace in percent per second, as limitHit uses it (nil = not enough data yet).
func limitPace(_ item: LimitItem, now: Date = Date()) -> Double? {
    guard let reset = item.resetsAt else { return nil }
    if item.kind != "session",
       let first = LimitHistory.window(item).first(where: { $0.t >= now.addingTimeInterval(-86400) }),
       now.timeIntervalSince(first.t) >= 6 * 3600 {
        return max(0, item.percent - first.p) / now.timeIntervalSince(first.t)
    }
    let elapsed = now.timeIntervalSince(reset.addingTimeInterval(-windowLength(item)))
    guard elapsed > (item.kind == "session" ? 600 : 6 * 3600) else { return nil }
    return item.percent / elapsed
}

/// How much of a weekly limit you can use a day so it lasts until the reset: what is left divided by
/// the days left (fractional). With less than a day left, just what is left for the rest of the window.
/// `over`: the current pace (the last 24 h, as the forecast) uses more than that.
struct DailyBudget {
    let perDay: Double      // percent a day; with under a day left, the same as `left`
    let left: Double        // percent left until the reset
    let lastDay: Bool       // under a day to the reset
    let over: Bool

    /// "≈ 13 % denně do resetu" / "≈ 13% a day to last"; `short` drops the tail (desktop card).
    func text(short: Bool = false) -> String {
        if lastDay { return short ? L("%d%% left", Int(left)) : L("%d%% left until reset", Int(left)) }
        let n = perDay < 0.5 ? "< 1" : "≈ \(Int(perDay.rounded()))"
        return short ? L("%@%% a day", n) : L("%@%% a day to last", n)
    }
}

func dailyBudget(_ item: LimitItem, now: Date = Date()) -> DailyBudget? {
    guard item.kind != "session", item.percent < 100, let reset = item.resetsAt, reset > now else { return nil }
    let left = 100 - item.percent
    let days = reset.timeIntervalSince(now) / 86400
    let perDay = days < 1 ? left : left / days
    // the pace over the days left against what is left (the same as "runs out before the reset")
    let over = limitPace(item, now: now).map { $0 * reset.timeIntervalSince(now) > left } ?? false
    return DailyBudget(perDay: perDay, left: left, lastDay: days < 1, over: over)
}

/// One line under a ring or bar: whether this limit lasts until its reset at the current pace.
/// (text, runs out before the reset)
func shortForecast(_ item: LimitItem) -> (String, Bool)? {
    guard let hit = limitHit(item) else { return nil }
    if hit == .distantFuture { return (L("lasts at this pace"), false) }
    if item.kind == "session" { return (L("runs out at %@", hit.shown()), true) }
    return (L("runs out %@", hit.shownWithWeekday), true)
}

/// Just when a limit runs out, for where `shortForecast` doesn't fit. nil: it lasts, or no forecast.
func forecastTime(_ item: LimitItem) -> String? {
    guard let hit = limitHit(item), hit != .distantFuture else { return nil }
    return item.kind == "session" ? hit.shown() : hit.shownWithWeekday
}

func forecast(_ item: LimitItem) -> String? {
    guard let hit = limitHit(item) else { return nil }
    if hit == .distantFuture { return L("At this pace you'll last until the reset") }
    if item.kind == "session" {
        return L("At this pace you'll hit the limit at %@", hit.shown())
    }
    let name = item.model.map { L("the weekly %@ limit", $0) } ?? L("the weekly limit")
    return L("At this pace %@ runs out on %@", name, hit.shownWithWeekday)
}

func usageColor(_ p: Double) -> Color {
    p >= 90 ? Color(red: 1, green: 0.38, blue: 0.35) :
    p >= 70 ? Color(red: 1, green: 0.72, blue: 0.3) :
              Color(red: 0.85, green: 0.47, blue: 0.34)   // Claude terracotta
}

// MARK: - Views

struct Ring: View {
    let item: LimitItem
    var showForecast = true
    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.14), lineWidth: 9)
                Circle().trim(from: 0, to: max(0.004, min(item.percent, 100) / 100))
                    .stroke(usageColor(item.percent).gradient, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: usageColor(item.percent).opacity(0.5), radius: 6)
                VStack(spacing: -2) {
                    Text("\(Int(item.percent))").font(.system(size: 26, weight: .semibold, design: .rounded))
                    Text("%").font(.system(size: 11, weight: .medium)).opacity(0.6)
                }
            }
            .frame(width: 84, height: 84)
            Text(item.label).font(.system(size: 12, weight: .semibold))
            VStack(spacing: 2) {
                Text(resetText(item.resetsAt)).font(.system(size: 10.5)).opacity(0.6)
                if showForecast, let (text, short) = shortForecast(item) {
                    Label(text, systemImage: short ? "exclamationmark.triangle.fill" : "checkmark")
                        .font(.system(size: 10.5, weight: short ? .semibold : .regular))
                        .foregroundStyle(short ? AnyShapeStyle(usageColor(90)) : AnyShapeStyle(.primary.opacity(0.6)))
                        .labelStyle(TightLabel())
                }
                if showForecast, let b = dailyBudget(item) { BudgetLine(budget: b, size: 10.5, muted: .primary.opacity(0.6)) }
            }
        }
        .frame(maxWidth: .infinity)
        // VoiceOver: one element, "Session (5 h): 27 %, resets in 3 h 23 min, lasts at this pace"
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.label)
        .accessibilityValue([percent(Int(item.percent)), resetText(item.resetsAt), showForecast ? shortForecast(item)?.0 : nil,
                             showForecast ? dailyBudget(item)?.text() : nil]
            .compactMap { $0?.nonEmpty }.joined(separator: ", "))
    }
}

/// Shown when the last fetch failed: the numbers above are from `updated`, not now.
struct UpdateBanner: View {
    let release: UpdateCheck.Release
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(L("New version %@", release.version), systemImage: "arrow.down.circle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Button(L("What's new")) { NSWorkspace.shared.open(release.url) }
                    .buttonStyle(.plain).font(.system(size: 10.5, weight: .medium)).foregroundStyle(usageColor(0))
            }
            Text(LocalizedStringKey(L("To update: `git pull && ./install.sh` in the repo, or ask Claude to \"update the Claude usage widget\".")))
                .font(.system(size: 10)).opacity(0.7).fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// No limits yet and the fetch failed: what is wrong, what to do, and buttons for it. The usual first
/// run of someone who installed the app without being logged in to the Claude Code CLI.
struct NoLimits: View {
    @ObservedObject var store: UsageStore
    let error: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: store.needsLogin ? "person.crop.circle.badge.exclamationmark" : "exclamationmark.triangle")
                .font(.system(size: 26)).foregroundStyle(usageColor(0))
            Text(store.needsLogin ? L("Plan limits need your Claude Code login")
                                  : L("Couldn't load the plan limits"))
                .font(.system(size: 13, weight: .semibold))
            Text(store.needsLogin
                 ? LocalizedStringKey(L("Run `claude` in Terminal, type `/login`, then Try again. Sessions, usage and memory below work without it."))
                 : LocalizedStringKey(stringLiteral: error))
                .font(.system(size: 11)).opacity(0.7).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            LimitsHelp(store: store)
        }
        .frame(maxWidth: .infinity, minHeight: 120)
        .padding(.vertical, 6)
    }
}

/// Open a terminal (to log in) and try the fetch again.
struct LimitsHelp: View {
    @ObservedObject var store: UsageStore
    var body: some View {
        HStack(spacing: 8) {
            if store.needsLogin {
                Button(L("Open %@", store.terminalName)) {
                    store.openTerminal(at: FileManager.default.homeDirectoryForCurrentUser.path)
                }
                .buttonStyle(.borderedProminent).tint(usageColor(0))
            }
            Button(L("Try again")) { store.refresh() }.buttonStyle(.bordered)
        }
        .controlSize(.small)
    }
}

struct StaleBanner: View {
    let error: String
    let updated: Date?
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(updated.map { L("Limits are from %@", $0.shown(date: .abbreviated)) }
                    ?? L("Limits are out of date"),
                  systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
            Text(error).font(.system(size: 10.5)).opacity(0.85).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.orange)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) { configuration.icon.imageScale(.small); configuration.title }
    }
}

/// The daily budget of a weekly limit: muted, or in the warning color when the last 24 h used more.
struct BudgetLine: View {
    let budget: DailyBudget
    let size: CGFloat
    let muted: Color
    var short = false
    var body: some View {
        Label(budget.text(short: short), systemImage: "calendar")
            .font(.system(size: size, weight: budget.over ? .semibold : .regular))
            .foregroundStyle(budget.over ? usageColor(70) : muted)
            .labelStyle(TightLabel())
            .lineLimit(1).minimumScaleFactor(0.8)
            .help(budget.over ? L("The last 24 h used more than this a day; at that pace the limit runs out before the reset.")
                              : L("How much of the limit you can use a day so it lasts until the reset."))
    }
}

struct Bar: View {
    let item: LimitItem
    var showForecast = true
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(item.label).font(.system(size: 11.5, weight: .medium))
                Spacer()
                // the forecast only when the limit runs out early; otherwise the daily budget
                if showForecast, let (text, short) = shortForecast(item), short {
                    Label(text, systemImage: "exclamationmark.triangle.fill").labelStyle(TightLabel())
                        .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(usageColor(90))
                } else if showForecast, let b = dailyBudget(item) {
                    BudgetLine(budget: b, size: 10.5, muted: .primary.opacity(0.6))
                }
                Text(percent(Int(item.percent))).font(.system(size: 11.5, weight: .semibold, design: .rounded))
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.14))
                    Capsule().fill(usageColor(item.percent).gradient)
                        .frame(width: max(6, g.size.width * min(item.percent, 100) / 100))
                }
            }.frame(height: 6)
        }
    }
}

struct Sparkline: View {
    let values: [Int]
    var body: some View {
        let mx = max(values.max() ?? 1, 1)
        HStack(alignment: .bottom, spacing: 5) {
            ForEach(Array(values.enumerated()), id: \.offset) { i, v in
                RoundedRectangle(cornerRadius: 3)
                    .fill(i == values.count - 1 ? AnyShapeStyle(usageColor(0).gradient) : AnyShapeStyle(Color.primary.opacity(0.32)))
                    .frame(height: max(3, 34 * CGFloat(v) / CGFloat(mx)))
            }
        }.frame(height: 34)
    }
}

/// The weekly limit since its last reset against an even pace (dashed: 100 % exactly at the reset).
struct WeekChart: View {
    let item: LimitItem
    var body: some View {
        let samples = LimitHistory.window(item)
        if let reset = item.resetsAt, samples.count >= 2 {
            let span = windowLength(item)
            let start = reset.addingTimeInterval(-span)
            let points = samples.map { ($0.t, $0.p) } + [(Date(), item.percent)]
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(L("Week – progress")).font(.system(size: 10, weight: .medium)).opacity(0.6)
                    Spacer()
                    Text(L("- - even pace")).font(.system(size: 10)).opacity(0.6)
                }
                GeometryReader { g in
                    let w = g.size.width, h = g.size.height
                    let at = { (t: Date, p: Double) in
                        CGPoint(x: w * CGFloat(min(max(t.timeIntervalSince(start) / span, 0), 1)), y: h * CGFloat(1 - min(p, 100) / 100))
                    }
                    ZStack {
                        Path { p in for d in 1..<7 { let x = w * CGFloat(d) / 7; p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: h)) } }
                            .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                        Path { p in p.move(to: CGPoint(x: 0, y: h)); p.addLine(to: CGPoint(x: w, y: 0)) }
                            .stroke(Color.primary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        Path { p in
                            p.move(to: at(points[0].0, points[0].1))
                            for (t, v) in points.dropFirst() { p.addLine(to: at(t, v)) }
                        }.stroke(usageColor(item.percent).gradient, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    }
                }.frame(height: 40)
            }
        }
    }
}

struct Stat: View {
    let value: String, label: String
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(size: 17, weight: .semibold, design: .rounded))
            Text(label).font(.system(size: 10)).opacity(0.6)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StatusDot: View {
    let status: String
    var color: Color {
        switch status {
        case "busy": return Color(red: 0.35, green: 0.9, blue: 0.5)
        case "shell": return Color(red: 0.4, green: 0.7, blue: 1)
        default: return Color.primary.opacity(0.35)
        }
    }
    var body: some View {
        Circle().fill(color).frame(width: 7, height: 7)
            .shadow(color: status == "idle" ? .clear : color.opacity(0.8), radius: 4)
    }
}

struct SubagentRow: View {
    let a: SubagentInfo
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: a.running ? "circle.dotted" : "checkmark.circle.fill")
                .font(.system(size: 10)).foregroundStyle(a.running ? Color.green : Color.primary.opacity(0.4))
                .symbolEffect(.rotate, isActive: a.running)
            VStack(alignment: .leading, spacing: 1) {
                Text(a.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                Text([a.type, a.model].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 10)).opacity(0.6).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)   // the name gets what the numbers on the right leave
            VStack(alignment: .trailing, spacing: 1) {
                if let st = a.start {
                    Text(duration((a.running ? Date() : (a.end ?? st)).timeIntervalSince(st)))
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                }
                Text(L("%@ tok · %d tools", compact(a.tokens), a.toolCalls)).font(.system(size: 10)).opacity(0.6)
            }.fixedSize()
        }
    }
}

struct ContextBar: View {
    let s: SessionInfo
    var color: Color {
        s.contextLevel >= 2 ? Color(red: 1, green: 0.38, blue: 0.35) :
        s.contextLevel >= 1 ? Color(red: 1, green: 0.72, blue: 0.3) : Color(red: 0.4, green: 0.75, blue: 1)
    }
    var body: some View {
        HStack(spacing: 7) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule().fill(color.gradient).frame(width: max(3, g.size.width * min(s.contextPercent, 100) / 100))
                }
            }.frame(height: 4)
            Text("\(compact(s.context.tokens)) / \(compact(s.context.limit))")
                .font(.system(size: 10, design: .rounded)).opacity(0.65)
            if s.cacheExpired {
                Image(systemName: "snowflake").font(.system(size: 9)).opacity(0.6)
                    .help(L("Cache expired – the next message re-reads the whole context"))
            }
        }
        .help(L("Context %d%%", Int(s.contextPercent)) + " · \(s.context.model) · " + L("cache TTL %d min", Int(s.context.cacheTTL / 60)))
    }
}

struct MemSparkline: View {
    let values: [Double]
    var body: some View {
        GeometryReader { g in
            let pts = values.enumerated().map { i, v in
                CGPoint(x: values.count < 2 ? 0 : g.size.width * CGFloat(i) / CGFloat(values.count - 1),
                        y: g.size.height * (1 - CGFloat(min(v, 1))))
            }
            ZStack {
                Path { p in
                    guard let f = pts.first else { return }
                    p.move(to: CGPoint(x: f.x, y: g.size.height)); pts.forEach { p.addLine(to: $0) }
                    p.addLine(to: CGPoint(x: pts.last!.x, y: g.size.height)); p.closeSubpath()
                }.fill(LinearGradient(colors: [usageColor(0).opacity(0.45), usageColor(0).opacity(0.05)], startPoint: .top, endPoint: .bottom))
                Path { p in
                    guard let f = pts.first else { return }
                    p.move(to: f); pts.dropFirst().forEach { p.addLine(to: $0) }
                }.stroke(usageColor(0), lineWidth: 1.5)
            }
        }
        .frame(height: 30)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct MemorySection: View {
    @ObservedObject var store: UsageStore
    var pressureColor: Color {
        store.mem.pressure >= 4 ? Color(red: 1, green: 0.38, blue: 0.35) :
        store.mem.pressure >= 2 ? Color(red: 1, green: 0.72, blue: 0.3) : Color(red: 0.35, green: 0.85, blue: 0.5)
    }
    var body: some View {
        let m = store.mem
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(.snappy) { store.memOpen.toggle() } } label: {
                HStack(spacing: 6) {
                    Text(L("MAC · MEMORY")).font(.system(size: 10, weight: .semibold)).kerning(0.8).opacity(0.6)
                    Circle().fill(pressureColor).frame(width: 7, height: 7)
                    Text(L("pressure %@", m.pressureText)).font(.system(size: 10.5)).foregroundStyle(pressureColor).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(decimal(Double(m.used) / 1_073_741_824, 1) + " / " + L("%@ GB", decimal(Double(m.total) / 1_073_741_824, 0)))
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded)).lineLimit(1).fixedSize()
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).opacity(0.4)
                        .rotationEffect(.degrees(store.memOpen ? 90 : 0))
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)

            GeometryReader { g in
                // stacked bar: app · wired · compressed
                let w = g.size.width, t = Double(max(m.total, 1))
                HStack(spacing: 1) {
                    Rectangle().fill(Color(red: 0.4, green: 0.7, blue: 1)).frame(width: w * Double(m.app) / t)
                    Rectangle().fill(Color(red: 0.75, green: 0.55, blue: 1)).frame(width: w * Double(m.wired) / t)
                    Rectangle().fill(Color(red: 1, green: 0.72, blue: 0.3)).frame(width: w * Double(m.compressed) / t)
                    Spacer(minLength: 0)
                }
                .background(Color.primary.opacity(0.12))
                .clipShape(Capsule())
            }.frame(height: 6)

            // swap goes under the legend when the row has no room for it
            let swap = Text(L("swap %@", gb(m.swap))).font(.system(size: 10)).lineLimit(1).fixedSize()
                .foregroundStyle(m.swap > 4_000_000_000 ? Color.orange : Color.primary.opacity(0.6))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { legends(m); Spacer(minLength: 0); swap }
                VStack(alignment: .leading, spacing: 4) { HStack(spacing: 10) { legends(m) }; swap }
            }

            if store.memOpen {
                MemSparkline(values: store.memHistory)
                VStack(spacing: 6) {
                    ForEach(m.apps.prefix(8)) { a in
                        HStack(spacing: 6) {
                            Text(a.name).font(.system(size: 11, weight: a.isClaudeCode ? .semibold : .regular)).lineLimit(1)
                                .foregroundStyle(a.isClaudeCode ? usageColor(0) : Color.primary)
                            if a.processes > 1 {
                                Text("\(a.processes)×").font(.system(size: 10)).opacity(0.6)
                            }
                            Spacer()
                            Text(gb(a.bytes)).font(.system(size: 11, weight: .medium, design: .rounded))
                        }
                    }
                }
                HStack {
                    Text(m.unreadable > 0 ? L("%d system processes (root) can't be read", m.unreadable) : "").font(.system(size: 10)).opacity(0.6)
                    Spacer()
                    Button(L("Activity Monitor")) {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
                    }.buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(usageColor(0))
                }
            }
            HStack {
                Text(L("Desktop card"))
                Spacer()
                MiniSwitch(on: $store.desktopCard, label: L("Desktop card"))
            }.font(.system(size: 10.5))
        }
    }

    @ViewBuilder func legends(_ m: MemStats) -> some View {
        legend(Color(red: 0.4, green: 0.7, blue: 1), L("app"), m.app)
        legend(Color(red: 0.75, green: 0.55, blue: 1), L("wired"), m.wired)
        legend(Color(red: 1, green: 0.72, blue: 0.3), L("compressed"), m.compressed)
    }

    func legend(_ c: Color, _ label: String, _ b: UInt64) -> some View {
        HStack(spacing: 3) {
            Circle().fill(c).frame(width: 5, height: 5)
            Text("\(label) \(gb(b))").font(.system(size: 10)).opacity(0.65).lineLimit(1).fixedSize()
        }
    }
}

// MARK: desktop card

/// Ready-made sizes of the desktop card (its glass, without the window's margin). Any size in
/// between comes from dragging the grip in its bottom-right corner.
enum DeskSize: String, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var size: CGSize {
        switch self {
        case .small: return CGSize(width: 250, height: 320)
        case .medium: return CGSize(width: 440, height: 300)
        case .large: return CGSize(width: 520, height: 430)
        }
    }
    var title: String {
        switch self {
        case .small: return L("Small")
        case .medium: return L("Medium")
        case .large: return L("Large")
        }
    }
    static let minSize = CGSize(width: 230, height: 200)
    static let maxSize = CGSize(width: 760, height: 760)
    static func clamp(_ s: CGSize) -> CGSize {
        CGSize(width: min(max(s.width, minSize.width), maxSize.width).rounded(),
               height: min(max(s.height, minSize.height), maxSize.height).rounded())
    }
    /// The preset the size is, if it is one.
    static func matching(_ s: CGSize) -> DeskSize? { allCases.first { $0.size == s } }
}

/// How much of Mac memory the card has room for.
enum DeskMemMode: Int { case full, chart, compact }

/// The glass card on the desktop: the parts switched on in the settings (plan limits, Claude Code
/// sessions, Mac memory), from the store's data, at the size the user chose. What doesn't fit is
/// left out: sessions first down to three, then the memory details, then the rest of the sessions.
/// From 400 pt wide the sessions get a column of their own.
struct DesktopCard: View {
    @ObservedObject var store: UsageStore

    var body: some View {
        let size = store.deskSize
        let parts = store.deskParts
        let sessions = DeskSessions.ordered(store.sessions)
        let wide = size.width >= 400 && parts.contains(.sessions) && (parts.contains(.limits) || parts.contains(.memory))
        Group {
            if wide {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        if parts.contains(.limits) { DeskLimits(store: store) }
                        if parts.contains(.memory) {
                            if parts.contains(.limits) { DeskDivider() }
                            ViewThatFits(in: .vertical) {
                                DeskMemory(store: store, mode: .full)
                                DeskMemory(store: store, mode: .chart)
                                DeskMemory(store: store, mode: .compact)
                                Color.clear.frame(height: 0)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    Rectangle().fill(Color.white.opacity(0.2)).frame(width: 0.5)
                    ViewThatFits(in: .vertical) {
                        ForEach(Array(stride(from: sessions.count, through: 0, by: -1)), id: \.self) { k in
                            DeskSessions(list: sessions, shown: k)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    if parts.contains(.limits) { DeskLimits(store: store) }
                    ViewThatFits(in: .vertical) {
                        ForEach(Self.candidates(sessions: sessions.count, parts: parts), id: \.self) { c in
                            DeskColumn(store: store, sessions: sessions, shown: c.shown, memory: c.memory, divider: parts.contains(.limits))
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .id(store.language)   // see WidgetView
        .foregroundStyle(.white)
        .padding(16)
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .modifier(GlassCard(cornerRadius: 24))
        .overlay(alignment: .bottomTrailing) {
            ZStack {
                // three short diagonal strokes, like a window's resize corner
                Path { p in
                    for d in [4.0, 8, 12] { p.move(to: CGPoint(x: 15 - d, y: 15)); p.addLine(to: CGPoint(x: 15, y: 15 - d)) }
                }
                .stroke(Color.white.opacity(0.4), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
                ResizeGrip(size: size) { store.deskSize = DeskSize.clamp($0) }
            }
            .frame(width: 22, height: 22)
                .help(L("Drag to resize"))
        }
        .padding(10)
        .contextMenu {
            ForEach(DeskPart.allCases) { p in Toggle(p.title, isOn: store.deskShows(p)) }
            Picker(L("Size"), selection: store.deskPreset) {
                ForEach(DeskSize.allCases) { Text($0.title).tag(Optional($0)) }
            }
            Divider()
            if parts.contains(.memory) {
                Button(L("Activity Monitor")) {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
                }
            }
            Button(L("Hide desktop card")) { store.desktopCard = false }
        }
    }

    struct Candidate: Hashable { let shown: Int; let memory: DeskMemMode? }

    /// What a one-column card tries, best first: up to three sessions come before memory, then
    /// memory with all its details, then more sessions.
    static func candidates(sessions n: Int, parts: [DeskPart]) -> [Candidate] {
        let s = parts.contains(.sessions), m = parts.contains(.memory)
        guard s else {
            return (m ? [DeskMemMode.full, .chart, .compact] : []).map { Candidate(shown: -1, memory: $0) } + [Candidate(shown: -1, memory: nil)]
        }
        guard m else { return stride(from: n, through: 0, by: -1).map { Candidate(shown: $0, memory: nil) } }
        let few = min(n, 3)
        return stride(from: n, through: few, by: -1).map { Candidate(shown: $0, memory: .full) }
            + [Candidate(shown: few, memory: .chart), Candidate(shown: few, memory: .compact)]
            + stride(from: few, through: 0, by: -1).map { Candidate(shown: $0, memory: nil) }
    }
}

/// One column under the limits: some sessions, then memory in the given detail.
struct DeskColumn: View {
    @ObservedObject var store: UsageStore
    let sessions: [SessionInfo]
    let shown: Int              // -1: the sessions part is off
    let memory: DeskMemMode?
    let divider: Bool
    var body: some View {
        if shown >= 0 || memory != nil {
            VStack(alignment: .leading, spacing: 12) {
                if shown >= 0 {
                    if divider { DeskDivider() }
                    DeskSessions(list: sessions, shown: shown)
                }
                if let memory {
                    if divider || shown >= 0 { DeskDivider() }
                    DeskMemory(store: store, mode: memory)
                }
            }
        } else {
            Color.clear.frame(height: 0)
        }
    }
}

struct DeskDivider: View {
    var body: some View { Rectangle().fill(Color.white.opacity(0.2)).frame(height: 0.5) }
}

/// The corner the card is resized by. An AppKit view, so a drag on it resizes instead of moving the
/// window (the rest of the card moves it).
struct ResizeGrip: NSViewRepresentable {
    let size: CGSize
    let onResize: (CGSize) -> Void

    func makeNSView(context: Context) -> GripView { GripView() }
    func updateNSView(_ v: GripView, context: Context) { v.current = size; v.onResize = onResize }

    final class GripView: NSView {
        var current = CGSize.zero
        var onResize: ((CGSize) -> Void)?
        private var start: (mouse: NSPoint, size: CGSize)?
        private let cursor = NSCursor.frameResize(position: .bottomRight, directions: .all)

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
        override func mouseEntered(with event: NSEvent) { cursor.push() }
        override func mouseExited(with event: NSEvent) { if start == nil { NSCursor.pop() } }
        override func mouseDown(with event: NSEvent) { start = (NSEvent.mouseLocation, current) }
        override func mouseDragged(with event: NSEvent) {
            guard let s = start else { return }
            let m = NSEvent.mouseLocation   // screen points, y up: dragging down makes it taller
            onResize?(CGSize(width: s.size.width + m.x - s.mouse.x, height: s.size.height - (m.y - s.mouse.y)))
        }
        override func mouseUp(with event: NSEvent) {
            start = nil
            if !bounds.contains(convert(event.locationInWindow, from: nil)) { NSCursor.pop() }
        }
    }
}

/// A part's title line: icon, name, and a small badge on the right.
struct DeskHeader: View {
    let symbol: String, tint: Color, title: String
    var badge: String? = nil
    var badgeTint: Color = .white
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint)
            Text(title).font(.system(size: 13, weight: .bold)).lineLimit(1)
            Spacer(minLength: 4)
            if let badge {
                Text(badge).font(.system(size: 10, weight: .semibold)).lineLimit(1)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(badgeTint.opacity(0.22), in: Capsule()).foregroundStyle(badgeTint)
            }
        }
    }
}

/// The session and weekly limits as two small rings, each with its reset and forecast.
struct DeskLimits: View {
    @ObservedObject var store: UsageStore
    var body: some View {
        let rings = store.limits.filter { $0.id.hasSuffix("session") || $0.id.hasSuffix("weekly_all") }
        VStack(alignment: .leading, spacing: 10) {
            DeskHeader(symbol: "sparkle", tint: usageColor(0), title: "Claude", badge: store.plan.nonEmpty)
            if rings.isEmpty {
                Text(store.error ?? L("Loading…")).font(.system(size: 10.5)).opacity(0.7)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(alignment: .top, spacing: 8) {
                    // the daily budget only where the card is wide enough (medium and large)
                    ForEach(rings) { DeskRing(item: $0, showForecast: store.error == nil, showBudget: store.deskSize.width >= 400) }
                }
                // its full height: scalable text gives way, and the memory chart used to squeeze it to 6.5 pt
                .fixedSize(horizontal: false, vertical: true)
                .opacity(store.error == nil ? 1 : 0.45)
                if let e = store.error {
                    Label(e, systemImage: "exclamationmark.triangle.fill").labelStyle(TightLabel())
                        .font(.system(size: 10)).lineLimit(3).fixedSize(horizontal: false, vertical: true).opacity(0.8)
                }
            }
        }
    }
}

/// A compact Ring: the same colors and forecast, sized for the desktop card.
struct DeskRing: View {
    let item: LimitItem
    var showForecast = true
    var showBudget = false
    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.16), lineWidth: 6)
                Circle().trim(from: 0, to: max(0.004, min(item.percent, 100) / 100))
                    .stroke(usageColor(item.percent).gradient, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: usageColor(item.percent).opacity(0.5), radius: 4)
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text("\(Int(item.percent))").font(.system(size: 18, weight: .semibold, design: .rounded))
                    Text("%").font(.system(size: 10, weight: .medium)).opacity(0.6)
                }
            }
            .frame(width: 58, height: 58)
            Text(item.label).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            VStack(spacing: 1) {
                Text(resetText(item.resetsAt)).font(.system(size: 10)).opacity(0.65)
                if showForecast, let (text, short) = shortForecast(item) { forecastLine(text, short: short) }
                if showForecast, showBudget, let b = dailyBudget(item) { BudgetLine(budget: b, size: 10, muted: .white.opacity(0.65), short: true) }
            }
            .lineLimit(1).minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity)
    }

    /// The forecast in the room the ring has: a little smaller when it's tight ("runs out Mon 10:08 AM"),
    /// then without the words, as the warning sign already says it ("Mon 10:08 AM").
    func forecastLine(_ text: String, short: Bool) -> some View {
        func line(_ t: String, _ size: CGFloat) -> some View {
            Label(t, systemImage: short ? "exclamationmark.triangle.fill" : "checkmark")
                .font(.system(size: size, weight: short ? .semibold : .regular))
                .labelStyle(TightLabel())
        }
        return ViewThatFits(in: .horizontal) {
            line(text, 10)
            line(text, 9)
            line(short ? forecastTime(item) ?? text : text, 10)
        }
        .foregroundStyle(short ? AnyShapeStyle(usageColor(90)) : AnyShapeStyle(Color.white.opacity(0.65)))
        .help(text)
        .accessibilityElement(children: .ignore).accessibilityLabel(text)
    }
}

/// Open Claude Code sessions, the first `shown` of them; the rest as "+N more".
struct DeskSessions: View {
    let list: [SessionInfo]
    let shown: Int

    /// Working sessions first, then the waiting ones, each in the scanner's order.
    static func ordered(_ s: [SessionInfo]) -> [SessionInfo] {
        s.enumerated()
            .sorted { ($0.element.status == "idle" ? 1 : 0, $0.offset) < ($1.element.status == "idle" ? 1 : 0, $1.offset) }
            .map(\.element)
    }

    var body: some View {
        let busy = list.filter { $0.status != "idle" }.count
        VStack(alignment: .leading, spacing: 8) {   // 8: the small card fits two sessions also when one is highlighted
            DeskHeader(symbol: "terminal.fill", tint: Color(red: 0.35, green: 0.9, blue: 0.5), title: L("Sessions"),
                       badge: list.isEmpty ? nil : L("active %d/%d", busy, list.count),
                       badgeTint: busy > 0 ? Color(red: 0.35, green: 0.9, blue: 0.5) : .white)
            if list.isEmpty {
                Text(L("No open sessions")).font(.system(size: 10.5)).opacity(0.6)
            }
            ForEach(list.prefix(shown)) { DeskSessionRow(s: $0) }
            if list.count > shown {
                Text(L("+ %d more in the panel", list.count - shown))
                    .font(.system(size: 10)).opacity(0.6)
            }
        }
    }
}

struct DeskSessionRow: View {
    let s: SessionInfo
    var statusText: String {
        switch s.status {
        case "busy": return L("working")
        case "shell": return L("command")
        case "waiting": return L("waiting for you")   // a question or a permission dialog is open
        case "idle": return L("waiting %@", duration(Date().timeIntervalSince(s.updatedAt)))
        default: return s.status
        }
    }
    /// The status in the room the name leaves. Without room for the words: just the time of a waiting
    /// session, a symbol for an open question, and nothing for a working one (its dot says it).
    var statusLabel: some View {
        ViewThatFits(in: .horizontal) {
            Text(statusText)
            switch s.status {
            case "idle": Text(duration(Date().timeIntervalSince(s.updatedAt)))
            case "waiting": Image(systemName: "questionmark.bubble").help(statusText)
            default: Color.clear.frame(width: 0, height: 0)
            }
        }
    }
    var body: some View {
        let hot = s.context.limit > 0 && s.contextLevel >= 1   // past the first context warning
        let warn = ContextBar(s: s).color
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                StatusDot(status: s.status)
                Text(s.name).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).layoutPriority(1)
                Spacer(minLength: 4)
                if hot {
                    Text(percent(Int(s.contextPercent))).font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(warn).fixedSize()
                }
                statusLabel.font(.system(size: 10)).opacity(0.65).lineLimit(1)
            }
            if s.context.limit > 0 { ContextBar(s: s).padding(.leading, 13) }
        }
        .padding(.horizontal, hot ? 6 : 0).padding(.vertical, hot ? 5 : 0)
        .background(hot ? warn.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(hot ? warn.opacity(0.45) : .clear, lineWidth: 0.5))
        .padding(.horizontal, hot ? -6 : 0)
        .help(hot ? L("Context %d%%. %@", Int(s.contextPercent), contextAdvice(s)) : s.folder)
    }
}

/// Mac memory: used / total, pressure and swap; with room, the history and the top apps.
struct DeskMemory: View {
    @ObservedObject var store: UsageStore
    var mode = DeskMemMode.full
    var body: some View {
        let m = store.mem
        let pc: Color = m.pressure >= 4 ? Color(red: 1, green: 0.38, blue: 0.35)
                      : m.pressure >= 2 ? Color(red: 1, green: 0.72, blue: 0.3) : Color(red: 0.35, green: 0.85, blue: 0.5)
        VStack(alignment: .leading, spacing: mode == .compact ? 6 : 9) {
            DeskHeader(symbol: "memorychip", tint: pc, title: L("Memory"), badge: m.pressureText, badgeTint: pc)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(decimal(Double(m.used) / 1_073_741_824, 1))
                    .font(.system(size: mode == .compact ? 18 : 24, weight: .semibold, design: .rounded))
                Text("/ " + L("%@ GB", decimal(Double(m.total) / 1_073_741_824, 0))).font(.system(size: 11)).opacity(0.6)
                Spacer(minLength: 4)
                Text(gb(m.swap)).font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(m.swap > 4_000_000_000 ? Color.orange : Color.white)
                Text(L("swap")).font(.system(size: 10)).opacity(0.6)
            }
            if mode != .compact { MemSparkline(values: store.memHistory) }
            if mode == .full {
                VStack(spacing: 4) {
                    ForEach(m.apps.prefix(3)) { a in
                        HStack {
                            Text(a.name).font(.system(size: 10.5)).lineLimit(1)
                                .foregroundStyle(a.isClaudeCode ? usageColor(0) : Color.white)
                            Spacer()
                            Text(gb(a.bytes)).font(.system(size: 10.5, weight: .medium, design: .rounded))
                        }
                    }
                }.opacity(0.9)
            }
        }
    }
}

struct TipsSection: View {
    let tips: [Tip]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: L("TIPS"))
            ForEach(tips) { t in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: t.icon).font(.system(size: 11))
                        .foregroundStyle(t.urgent ? Color(red: 1, green: 0.45, blue: 0.4) : Color(red: 1, green: 0.72, blue: 0.3))
                        .frame(width: 16)
                    Text(t.text).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

struct SessionRow: View {
    let s: SessionInfo
    let tokens: Int
    @ObservedObject var store: UsageStore
    var open: Bool { store.openSessions.contains(s.id) }
    var ram: UInt64 { store.mem.perPid[s.pid] ?? 0 }
    /// The handoff this session picked up, and the newest one it wrote.
    var continues: Handoff? { store.handoffs.first { $0.next == s.id } }
    var handedOff: Handoff? { store.handoffs.first { $0.source == s.id } }

    var statusText: String {
        switch s.status {
        case "busy": return L("working")
        case "shell": return L("running a command")
        case "waiting": return L("waiting for you")   // a question or a permission dialog is open
        case "idle": return L("waiting · %@", duration(Date().timeIntervalSince(s.updatedAt)))
        default: return s.status
        }
    }

    var body: some View {
        let running = s.subagents.filter(\.running).count
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy) {
                    if open { store.openSessions.remove(s.id) } else { store.openSessions.insert(s.id) }
                }
            } label: {
                HStack(spacing: 8) {
                    StatusDot(status: s.status)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(s.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            if !s.entrypoint.isEmpty {
                                Image(systemName: s.isDesktop ? "macwindow" : "terminal").font(.system(size: 9)).opacity(0.55)
                                    .help(s.isDesktop ? L("In the Claude app") : L("In a terminal (CLI)"))
                            }
                            if s.kind == "bg" {
                                Text("BG").font(.system(size: 8, weight: .bold))
                                    .padding(.horizontal, 4).padding(.vertical, 1)
                                    .background(Color.primary.opacity(0.15), in: Capsule())
                            }
                        }
                        Text("\(s.folder) · \(statusText)").font(.system(size: 10)).opacity(0.65).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(duration(Date().timeIntervalSince(s.startedAt)) + (ram > 0 ? " · " + gb(ram) : ""))
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        Text(L("%@ tok", compact(tokens)) + (s.subagents.isEmpty ? "" : " · " + (running > 0 ? "\(running)/" : "") + L("%d ag.", s.subagents.count)))
                            .font(.system(size: 10)).opacity(0.6)
                    }
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).opacity(0.4)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if s.context.limit > 0 {
                ContextBar(s: s).padding(.leading, 15)
            }
            if let h = continues {
                HandoffLine(icon: "arrow.turn.down.right",
                            text: L("Continues “%@”", h.sourceName ?? "?"), h: h)
            }
            if let h = handedOff {
                if let next = h.nextName {
                    HandoffLine(icon: "arrow.right.circle", text: L("Handed off to “%@”", next), h: h)
                } else if !h.ready {
                    HandoffLine(icon: "pencil.and.list.clipboard", text: L("Writing the handoff…"), h: h)
                } else {
                    HStack(spacing: 6) {
                        HandoffLine(icon: "doc.badge.arrow.up", text: L("Handoff ready"), h: h, tint: .green)
                        Spacer(minLength: 4)
                        Button { store.startFromHandoff(h, desktop: s.isDesktop) } label: {
                            Label(store.justCopied == handoffPrompt(h) ? L("Copied")
                                  : s.isDesktop ? L("Copy the prompt") : L("New session"),
                                  systemImage: store.justCopied == handoffPrompt(h) ? "checkmark" : s.isDesktop ? "doc.on.doc" : "plus.rectangle.on.rectangle")
                                .fontWeight(.semibold).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.green.opacity(0.18), in: Capsule())
                        }
                        .buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(.green)
                        .help(s.isDesktop ? L("Copies the prompt to continue; paste it into a new session in the Claude app")
                                          : L("Opens %@ with a new session that picks up the handoff (the prompt is on the clipboard too)", store.terminalName))
                    }
                }
            }
            if s.contextLevel >= 1, handedOff == nil {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: s.handoffCommand != nil ? "arrow.right.doc.on.clipboard" : "rectangle.stack.badge.minus")
                    Text(s.handoffCommand != nil
                         ? (s.contextLevel >= 2 ? L("Time to hand off")
                                                : L("Hand off after this step"))
                         : (s.contextLevel >= 2 ? L("Auto-compact is close")
                                                : L("New task, new session")))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    CopyButton(text: s.handoffCommand ?? "/compact", store: store).fixedSize()   // never cut the command
                }
                .font(.system(size: 10))
                .foregroundStyle(s.contextLevel >= 2 ? Color(red: 1, green: 0.45, blue: 0.4) : Color(red: 1, green: 0.72, blue: 0.3))
                .padding(.leading, 15)
            }

            if open {
                VStack(alignment: .leading, spacing: 7) {
                    if s.subagents.isEmpty {
                        Text(L("No subagents")).font(.system(size: 10.5)).opacity(0.6)
                    } else {
                        ForEach(s.subagents.prefix(8)) { SubagentRow(a: $0) }
                        if s.subagents.count > 8 {
                            Text(L("+ %d more", s.subagents.count - 8)).font(.system(size: 10)).opacity(0.6)
                        }
                    }
                    HStack(spacing: 12) {
                        Button(L("Open folder")) { NSWorkspace.shared.open(URL(fileURLWithPath: s.cwd)) }
                        Button(L("Open in %@", store.terminalName)) { store.openTerminal(at: s.cwd) }
                            .help(L("A new terminal window in the session's folder"))
                        Text(verbatim: "PID \(s.pid)").opacity(0.6)
                    }
                    .font(.system(size: 10)).buttonStyle(.plain).foregroundStyle(usageColor(0))
                }
                .padding(.leading, 15)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

/// One line about a handoff under a session; hovering shows its title and file.
struct HandoffLine: View {
    let icon: String, text: String
    let h: Handoff
    var tint: Color = Color(red: 0.55, green: 0.7, blue: 1)
    var body: some View {
        Label(text, systemImage: icon).lineLimit(1).font(.system(size: 10)).foregroundStyle(tint)
            .padding(.leading, 15)
            .help(L("Handoff: %@", h.title) + "\n\(h.fileName) · " + L("%@ ago", duration(Date().timeIntervalSince(h.created))))
    }
}

/// The prompt that starts a new session from a handoff.
func handoffPrompt(_ h: Handoff) -> String {
    L("Continue the work from the handoff %@: read it in full, check that it still holds, and start with its first next step.", h.id)
}

/// A small button that copies `text` and says so for a moment.
/// (@State needs SwiftUI's macro plugin, which the Command Line Tools lack, so the store remembers it.)
struct CopyButton: View {
    let text: String
    var label: String?
    @ObservedObject var store: UsageStore
    var copied: Bool { store.justCopied == text }
    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            withAnimation(.snappy) { store.justCopied = text }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                if store.justCopied == text { withAnimation(.snappy) { store.justCopied = nil } }
            }
        } label: {
            Label(copied ? L("Copied") : (label ?? text), systemImage: copied ? "checkmark" : "doc.on.doc")
                .labelStyle(.titleAndIcon).fontWeight(.semibold).lineLimit(1)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Color.primary.opacity(0.09), in: Capsule())
        }
        .buttonStyle(.plain)
        .help(L("Copy to the clipboard and paste it into the session"))
    }
}

struct SessionsSection: View {
    @ObservedObject var store: UsageStore
    var open: Bool { store.sessionsOpen }
    var body: some View {
        let busy = store.sessions.filter { $0.status != "idle" }.count
        if store.sessions.isEmpty {
            // nothing to unfold: say so instead of an expandable "0 open · 0 active"
            HStack {
                Text(L("SESSIONS")).font(.system(size: 10, weight: .semibold)).kerning(0.8).opacity(0.6)
                Text(L("No open Claude Code sessions")).font(.system(size: 10.5)).opacity(0.6).lineLimit(1)
                Spacer(minLength: 0)
            }
        } else {
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(.snappy) { store.sessionsOpen.toggle() } } label: {
                HStack(spacing: 4) {
                    Text(L("SESSIONS")).font(.system(size: 10, weight: .semibold)).kerning(0.8).opacity(0.6).fixedSize()
                    let counts = Text(L("%d open", store.sessions.count) + " · " + L("%d active", busy)).font(.system(size: 10.5)).opacity(0.75).lineLimit(1)
                    // one line: without room for both, the context fill wins (it is the one that can need action)
                    Group {
                        if let top = store.sessions.map(\.contextPercent).max(), top >= 1 {
                            let ctx = Text(L("· max context %d%%", Int(top))).font(.system(size: 10.5)).lineLimit(1)
                                .foregroundStyle(top >= ContextWarn.second ? Color.red : top >= ContextWarn.first ? Color.orange : Color.primary.opacity(0.75))
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 4) { counts; ctx }
                                HStack(spacing: 4) {
                                    Text("\(store.sessions.count) · " + L("%d active", busy))
                                        .font(.system(size: 10.5)).opacity(0.75).lineLimit(1)
                                    ctx
                                }
                                counts
                            }
                        } else {
                            counts
                        }
                    }
                    // all the room the title and chevron leave: with a spacer's gaps "4 otevřené" no longer fits in Czech
                    .frame(maxWidth: .infinity, alignment: .leading).layoutPriority(1)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).opacity(0.4)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 11) {
                    ForEach(store.sessions) { SessionRow(s: $0, tokens: store.local.perSession[$0.id] ?? 0, store: store) }
                }.transition(.opacity)
            }
        }
        }
    }
}

/// Panel sections that can be turned off on the settings page. The rings are always shown.
enum PanelSection: String, CaseIterable, Identifiable {
    case weekChart, modelLimits, today, breakdown, tips, sessions, memory
    var id: String { rawValue }
    var title: String {
        switch self {
        case .weekChart: return L("Week progress")
        case .modelLimits: return L("Limits per model")
        case .today: return L("Claude Code today")
        case .breakdown: return L("Projects and models")
        case .tips: return L("Tips")
        case .sessions: return L("Sessions")
        case .memory: return L("Mac memory")
        }
    }
    var icon: String {
        switch self {
        case .weekChart: return "chart.line.uptrend.xyaxis"
        case .modelLimits: return "gauge.with.dots.needle.67percent"
        case .today: return "terminal.fill"
        case .breakdown: return "chart.bar.fill"
        case .tips: return "lightbulb.fill"
        case .sessions: return "rectangle.stack.fill"
        case .memory: return "memorychip.fill"
        }
    }
    var tint: Color {
        switch self {
        case .weekChart: return usageColor(0)
        case .modelLimits: return .orange
        case .today: return Color(white: 0.45)
        case .breakdown: return .blue
        case .tips: return .yellow
        case .sessions: return .green
        case .memory: return .purple
        }
    }
    /// Week progress and per-model limits belong to the rings: no divider between them.
    var isLimitDetail: Bool { self == .weekChart || self == .modelLimits }
}

struct TodaySection: View {
    let local: LocalStats
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(text: L("CLAUDE CODE · TODAY"))
            HStack {
                Stat(value: compact(local.todayTokens), label: L("tokens"))
                Stat(value: compact(local.todayOutput), label: L("output"))
                // these two labels leave out the number in every language: it stands above them
                Stat(value: "\(local.todayMessages)", label: L("%d replies", local.todayMessages))
                Stat(value: "\(local.todaySessions)", label: L("%d sessions", local.todaySessions))
            }
            HStack(alignment: .bottom, spacing: 12) {
                Sparkline(values: local.daily)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(compact(local.weekTokens)).font(.system(size: 13, weight: .semibold, design: .rounded))
                    Text(L("7 days")).font(.system(size: 10)).opacity(0.6)
                }
            }
        }
    }
}

struct SectionTitle: View {
    let text: String
    var body: some View { Text(text).font(.system(size: 10, weight: .semibold)).kerning(0.8).opacity(0.6) }
}

/// Where the tokens of the last 7 days went: per project (the folder Claude Code ran in) or per model.
struct BreakdownSection: View {
    @ObservedObject var store: UsageStore
    static let rows = 5
    var body: some View {
        let all = store.breakdownByModel ? store.local.byModel : store.local.byProject
        let total = max(all.reduce(0) { $0 + $1.tokens }, 1)
        let shown = all.count > Self.rows ? Array(all.prefix(Self.rows - 1)) : all
        let rest = all.dropFirst(shown.count)
        let rows = shown + (rest.isEmpty ? [] : [Share(id: L("other (%d)", rest.count), tokens: rest.reduce(0) { $0 + $1.tokens })])
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                SectionTitle(text: L("USAGE · 7 DAYS"))
                Spacer()
                Picker("", selection: $store.breakdownByModel) {
                    Text(L("Projects")).tag(false)
                    Text(L("Models")).tag(true)
                }.pickerStyle(.segmented).labelsHidden().controlSize(.mini).fixedSize()
            }
            if rows.isEmpty {
                Text(L("No Claude Code activity in the last 7 days."))
                    .font(.system(size: 11)).opacity(0.6)
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                let share = Double(r.tokens) / Double(total)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(r.id).font(.system(size: 11.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(compact(r.tokens)).font(.system(size: 10.5)).opacity(0.6)
                        Text(percent(Int((share * 100).rounded()))).font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .frame(minWidth: 34, alignment: .trailing)
                    }
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.12))
                            Capsule().fill(i == 0 ? AnyShapeStyle(usageColor(0).gradient) : AnyShapeStyle(Color.primary.opacity(0.35)))
                                .frame(width: max(4, g.size.width * share))
                        }
                    }.frame(height: 4)
                }
            }
        }
    }
}

/// A small colored square with a white symbol, as in System Settings.
struct IconTile: View {
    let symbol: String, tint: Color
    var body: some View {
        Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: 5.5, style: .continuous))
    }
}

/// A group of settings rows on a soft rounded card.
struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}

struct RowDivider: View {
    var body: some View { Divider().overlay(Color.primary.opacity(0.08)).padding(.leading, 40) }
}

/// One settings row: icon, title (and an optional note), and its control on the right.
struct SettingsRow<Control: View>: View {
    let symbol: String, tint: Color, title: String
    var note: String? = nil
    @ViewBuilder let control: Control
    var body: some View {
        HStack(spacing: 10) {
            IconTile(symbol: symbol, tint: tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12))
                if let note { Text(note).font(.system(size: 10)).opacity(0.65).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            control
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }
}

/// A switch in the widget's own accent color. The system switch turns grey whenever the panel isn't
/// the key window (most of the time for a menu bar panel), so on and off looked almost the same.
struct MiniSwitch: View {
    let on: Binding<Bool>
    var label = ""
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        let isOn = on.wrappedValue
        Button { withAnimation(.snappy(duration: 0.2)) { on.wrappedValue.toggle() } } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? AnyShapeStyle(usageColor(0).gradient) : AnyShapeStyle(Color.primary.opacity(0.2)))
                Circle().fill(.white).shadow(color: .black.opacity(0.25), radius: 1, y: 0.5).padding(2)
            }
            .frame(width: 30, height: 17)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? L("on") : L("off"))
    }
}

/// What the menu bar will show, drawn from the same pieces as the real status item.
struct MenuBarPreview: View {
    @ObservedObject var store: UsageStore
    var body: some View {
        let parts = store.menuBarParts
        HStack(spacing: 10) {
            Spacer()
            HStack(spacing: 0) {
                Image(systemName: "sparkle").font(.system(size: 11.5, weight: .semibold))
                ForEach(Array(parts.enumerated()), id: \.offset) { _, p in
                    Text(p.text)
                        .font(p.kind == .text ? .system(size: 12, weight: .medium).monospacedDigit() : .system(size: p.kind == .dot ? 7 : 8))
                        .baselineOffset(p.kind == .text ? 0 : 1.5)
                        .foregroundStyle(Color(nsColor: p.color))
                }
            }
            .padding(.horizontal, 7).padding(.vertical, 2.5)
            .background(Color.primary.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            Image(systemName: "wifi").font(.system(size: 11, weight: .semibold)).opacity(0.45)
            Text(Date().shown()).font(.system(size: 11.5, weight: .medium)).opacity(0.45)
        }
        .padding(.horizontal, 10).frame(height: 30)
        .background(Color.primary.opacity(0.05))
        .animation(.snappy, value: store.menuBarShows)
    }
}

/// Live reordering: the dragged section takes the place of the row under the pointer.
struct SectionDropDelegate: DropDelegate {
    let target: PanelSection
    let store: UsageStore
    func dropEntered(info: DropInfo) {
        guard let dragged = store.draggingSection, dragged != target,
              let to = store.sectionOrder.firstIndex(of: target) else { return }
        withAnimation(.snappy) { store.move(dragged, to: to) }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { store.draggingSection = nil; return true }
}

/// The panel sections in their order: drag the handle to move one, switch to show or hide it.
struct SectionOrderList: View {
    @ObservedObject var store: UsageStore
    var body: some View {
        SettingsCard {
            ForEach(Array(store.sectionOrder.enumerated()), id: \.element) { i, sec in
                if i > 0 { RowDivider() }
                let on = store.shows(sec)
                HStack(spacing: 10) {
                    Image(systemName: "line.3.horizontal").font(.system(size: 11, weight: .semibold)).opacity(0.35)
                        .frame(width: 14)
                    IconTile(symbol: sec.icon, tint: sec.tint).saturation(on ? 1 : 0).opacity(on ? 1 : 0.6)
                    Text(sec.title).font(.system(size: 12)).opacity(on ? 1 : 0.55).lineLimit(1)
                    Spacer(minLength: 8)
                    MiniSwitch(on: Binding(get: { store.shows(sec) }, set: { v in
                        withAnimation(.snappy) { if v { store.hiddenSections.remove(sec.rawValue) } else { store.hiddenSections.insert(sec.rawValue) } }
                    }), label: sec.title)
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(store.draggingSection == sec ? Color.primary.opacity(0.1) : .clear)
                .contentShape(Rectangle())
                .onDrag {
                    store.draggingSection = sec
                    return NSItemProvider(object: sec.rawValue as NSString)
                }
                .onDrop(of: [.text], delegate: SectionDropDelegate(target: sec, store: store))
                .contextMenu {
                    Button(L("Move up")) { withAnimation(.snappy) { store.move(sec, to: i - 1) } }.disabled(i == 0)
                    Button(L("Move down")) { withAnimation(.snappy) { store.move(sec, to: i + 1) } }.disabled(i == store.sectionOrder.count - 1)
                    Divider()
                    Button(L("Move to top")) { withAnimation(.snappy) { store.move(sec, to: 0) } }.disabled(i == 0)
                    Button(L("Move to bottom")) { withAnimation(.snappy) { store.move(sec, to: store.sectionOrder.count) } }.disabled(i == store.sectionOrder.count - 1)
                }
            }
        }
        // a drag that ends outside the list (or is cancelled) leaves no row highlighted
        .onDrop(of: [.text], isTargeted: nil) { _ in store.draggingSection = nil; return true }
    }
}

/// The notifications card: everything on or off, each kind, the limit thresholds, quiet hours and a test.
struct NotificationSettings: View {
    @ObservedObject var store: UsageStore
    let n = Notifier.shared

    func kind(_ k: AlertKind) -> Binding<Bool> { store.notifSetting({ n.isOn(k) }, { n.set(k, $0) }) }
    func percentMenu(_ key: String, _ fallback: Int, _ options: [Int], off: Bool = false) -> some View {
        Picker("", selection: store.intDefault(key, fallback)) {
            if off { Text(L("none")).tag(0) }
            ForEach(options, id: \.self) { Text(percent($0)).tag($0) }
        }.pickerStyle(.menu).labelsHidden().controlSize(.mini).fixedSize()
    }
    func hourMenu(_ key: String, _ fallback: Int) -> some View {
        Picker("", selection: store.intDefault(key, fallback)) {
            ForEach(0..<24, id: \.self) { Text(Date.shownHour($0)).tag($0) }
        }.pickerStyle(.menu).labelsHidden().controlSize(.mini).fixedSize()
    }
    /// The settings under a switch: indented under its title, shown only while it is on.
    func detail<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 6) { c() }.font(.system(size: 10.5)).padding(.leading, 40).padding(.trailing, 10).padding(.bottom, 7)
            .transition(.opacity)
    }

    var body: some View {
        let on = store.notificationsOn
        SettingsCard {
            SettingsRow(symbol: "bell.badge.fill", tint: .red, title: L("Notifications"),
                        note: on ? nil : L("Off, nothing is sent")) {
                MiniSwitch(on: $store.notificationsOn, label: L("Notifications"))
            }
            if store.notifPermission == .denied {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(L("macOS blocks the widget's notifications."))
                    Spacer()
                    Button(L("Allow")) {
                        let id = Bundle.main.bundleIdentifier ?? ""
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")!)
                    }.buttonStyle(.plain).fontWeight(.semibold)
                }.font(.system(size: 10.5)).foregroundStyle(.orange).padding(.horizontal, 10).padding(.bottom, 7)
            }
            Group {
                RowDivider()
                SettingsRow(symbol: "gauge.with.dots.needle.67percent", tint: .orange, title: L("Approaching a limit"),
                            note: L("Session and week, once per window")) {
                    MiniSwitch(on: kind(.limit), label: L("Approaching a limit"))
                }
                if n.isOn(.limit) {
                    detail {
                        Text(L("At")).opacity(0.6)
                        percentMenu("limitWarn1", 80, [50, 60, 70, 75, 80, 85, 90])
                        Text(L("and again at")).opacity(0.6)
                        percentMenu("limitWarn2", 95, [90, 95, 98], off: true)
                        Spacer()
                    }
                }
                RowDivider()
                SettingsRow(symbol: "arrow.uturn.backward", tint: .green, title: L("A limit is back"),
                            note: L("A used-up limit has reset")) {
                    MiniSwitch(on: kind(.limitBack), label: L("A limit is back"))
                }
                RowDivider()
                SettingsRow(symbol: "calendar.badge.exclamationmark", tint: .yellow, title: L("The week runs out early"),
                            note: L("Within 2 days at this pace")) {
                    MiniSwitch(on: kind(.weeklyPace), label: L("The week runs out early"))
                }
                RowDivider()
                SettingsRow(symbol: "checkmark.circle.fill", tint: .blue, title: L("A session finished"),
                            note: L("Waits for you after a longer run")) {
                    MiniSwitch(on: kind(.finished), label: L("A session finished"))
                }
                if n.isOn(.finished) {
                    detail {
                        Text(L("Only after working at least")).opacity(0.6)
                        Picker("", selection: store.intDefault("finishedAfterMin", 2)) {
                            ForEach([1, 2, 5, 10, 30], id: \.self) { Text(L("%d min", $0)).tag($0) }
                        }.pickerStyle(.menu).labelsHidden().controlSize(.mini).fixedSize()
                        Spacer()
                    }
                }
                RowDivider()
                SettingsRow(symbol: "text.line.last.and.arrowtriangle.forward", tint: .teal, title: L("Context filling up"),
                            note: L("Again after /compact; also the tip and the bar colour")) {
                    MiniSwitch(on: kind(.context), label: L("Context filling up"))
                }
                // shown even with the notification off: the same two values drive the tip and the bar colours
                detail {
                    Text(L("At")).opacity(0.6)
                    Picker("", selection: store.notifSetting({ Int(ContextWarn.first) }, { v in
                        prefs.set(v, forKey: "ctxWarn1")
                        if Int(ContextWarn.second) <= v || (prefs.object(forKey: "ctxWarn2") as? Int ?? 85) <= v {
                            prefs.set([60, 70, 80, 85, 90, 95].first { $0 > v } ?? 95, forKey: "ctxWarn2")
                        }
                    })) {
                        ForEach([40, 50, 60, 70, 75, 80], id: \.self) { Text(percent($0)).tag($0) }
                    }.pickerStyle(.menu).labelsHidden().controlSize(.mini).fixedSize()
                    Text(L("and again at")).opacity(0.6)
                    Picker("", selection: store.intDefault("ctxWarn2", 85)) {
                        ForEach([60, 70, 80, 85, 90, 95].filter { Double($0) > ContextWarn.first }, id: \.self) { Text(percent($0)).tag($0) }
                    }.pickerStyle(.menu).labelsHidden().controlSize(.mini).fixedSize()
                    Spacer()
                }
                RowDivider()
                SettingsRow(symbol: "doc.badge.arrow.up", tint: .green, title: L("Handoff ready"),
                            note: L("A session wrote a handoff; with the prompt to continue")) {
                    MiniSwitch(on: kind(.handoff), label: L("Handoff ready"))
                }
                RowDivider()
                SettingsRow(symbol: "memorychip.fill", tint: .purple, title: L("Critical memory"),
                            note: L("At most once an hour")) {
                    MiniSwitch(on: kind(.memory), label: L("Critical memory"))
                }
                RowDivider()
                SettingsRow(symbol: "moon.fill", tint: .indigo, title: L("Quiet hours"),
                            note: L("What still applies comes afterwards")) {
                    MiniSwitch(on: store.notifSetting({ n.quietHours }, { prefs.set($0, forKey: "quietHours") }),
                               label: L("Quiet hours"))
                }
                if n.quietHours {
                    detail {
                        Text(L("From")).opacity(0.6)
                        hourMenu("quietFrom", 22)
                        Text(L("to")).opacity(0.6)
                        hourMenu("quietTo", 8)
                        Spacer()
                        if n.isQuiet() { Text(L("quiet now")).foregroundStyle(.indigo) }
                    }
                }
            }
            .disabled(!on).opacity(on ? 1 : 0.45)
            RowDivider()
            HStack {
                Button { n.sendTest() } label: {
                    Label(L("Send a test notification"), systemImage: "paperplane.fill")
                        .font(.system(size: 11, weight: .medium))
                }.buttonStyle(.plain).foregroundStyle(usageColor(0))
                Spacer()
            }.padding(.horizontal, 10).padding(.vertical, 8)
        }
        .animation(.snappy, value: n.isOn(.limit))
        .animation(.snappy, value: n.isOn(.finished))
        .animation(.snappy, value: n.quietHours)
        .onAppear { store.checkNotifPermission() }
    }
}

/// The parts of the desktop card, top to bottom; each can be switched off.
enum DeskPart: String, CaseIterable, Identifiable {
    case limits, sessions, memory
    var id: String { rawValue }
    var title: String {
        switch self {
        case .limits: return L("Plan limits")
        case .sessions: return L("Claude Code sessions")
        case .memory: return L("Mac memory")
        }
    }
    var note: String {
        switch self {
        case .limits: return L("Session and week with the forecast")
        case .sessions: return L("Status and context fill")
        case .memory: return L("Usage, swap and the top apps")
        }
    }
    var symbol: String {
        switch self {
        case .limits: return "gauge.with.dots.needle.67percent"
        case .sessions: return "terminal.fill"
        case .memory: return "memorychip"
        }
    }
    var tint: Color {
        switch self {
        case .limits: return usageColor(0)
        case .sessions: return .green
        case .memory: return .blue
        }
    }
}

/// The desktop card on or off, and which of its parts it shows.
struct DesktopCardSettings: View {
    @ObservedObject var store: UsageStore
    var body: some View {
        SettingsCard {
            SettingsRow(symbol: "macwindow", tint: .purple, title: L("Desktop card"),
                        note: store.desktopCard && store.deskParts.isEmpty ? L("Turn on at least one part")
                                                                         : L("Limits, sessions and memory at a glance")) {
                MiniSwitch(on: $store.desktopCard, label: L("Desktop card"))
            }
            RowDivider()
            VStack(alignment: .leading, spacing: 0) {
                SettingsRow(symbol: "arrow.up.left.and.arrow.down.right", tint: .indigo, title: L("Size"),
                            note: DeskSize.matching(store.deskSize) == nil
                                ? L("Custom (%d × %d), from dragging the card's corner", Int(store.deskSize.width), Int(store.deskSize.height))
                                : L("Or drag the card's bottom-right corner")) { EmptyView() }
                Picker("", selection: store.deskPreset) {
                    ForEach(DeskSize.allCases) { Text($0.title).tag(Optional($0)) }
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(maxWidth: .infinity)
                .padding(.leading, 40).padding(.trailing, 10).padding(.bottom, 8)
            }
            .disabled(!store.desktopCard)
            ForEach(DeskPart.allCases) { p in
                RowDivider()
                SettingsRow(symbol: p.symbol, tint: p.tint, title: p.title, note: p.note) {
                    MiniSwitch(on: store.deskShows(p), label: p.title)
                }
                .disabled(!store.desktopCard)
            }
        }
    }
}

/// The panel's settings page (gear in the header): what the menu bar shows, which sections the panel
/// shows and in what order, and the switches that also live in the right-click menu.
struct SettingsView: View {
    @ObservedObject var store: UsageStore
    var popover: Bool

    func groupTitle(_ text: String, _ hint: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            SectionTitle(text: text)
            Spacer()
            if let hint { Text(hint).font(.system(size: 10)).opacity(0.6) }
        }.padding(.horizontal, 4)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if popover {
                groupTitle(L("MENU BAR"))
                SettingsCard {
                    MenuBarPreview(store: store)
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 12, topTrailingRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 6) {
                        Picker("", selection: $store.menuBarShows) {
                            Text(L("Session")).tag("session")
                            Text(L("Week")).tag("weekly")
                            Text(L("Both")).tag("both")
                            Text(L("Icon")).tag("icon")
                        }.pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(maxWidth: .infinity)
                        Text(menuBarHint).font(.system(size: 10)).opacity(0.65).fixedSize(horizontal: false, vertical: true)
                    }.padding(.horizontal, 10).padding(.vertical, 8)
                    RowDivider()
                    SettingsRow(symbol: "bolt.fill", tint: .green, title: L("Working sessions"),
                                note: L("Count after the icon: ●2")) {
                        MiniSwitch(on: $store.menuBarBusy, label: L("Working sessions"))
                    }
                }
                Spacer().frame(height: 8)
            }

            groupTitle(L("PANEL"), L("drag ☰ to reorder"))
            SectionOrderList(store: store)
            Text(L("The limit rings always stay on top."))
                .font(.system(size: 10)).opacity(0.6).padding(.horizontal, 4)
            Spacer().frame(height: 8)

            groupTitle(L("NOTIFICATIONS"))
            NotificationSettings(store: store)
            Spacer().frame(height: 8)

            groupTitle(L("DESKTOP CARD"), L("drag it anywhere"))
            DesktopCardSettings(store: store)
            Spacer().frame(height: 8)

            groupTitle(L("GENERAL"))
            SettingsCard {
                if popover {
                    SettingsRow(symbol: "command", tint: Color(white: 0.45), title: L("Shortcut ⌃⌥U"),
                                note: store.hotKeyTaken ? L("Taken by another app") : L("Opens the panel from anywhere")) {
                        MiniSwitch(on: $store.hotKeyOn, label: L("Shortcut ⌃⌥U")).disabled(store.hotKeyTaken)
                    }
                }
                if popover { RowDivider() }
                SettingsRow(symbol: "apple.terminal.fill", tint: Color(white: 0.3), title: L("Terminal"),
                            note: L("Opens session folders")) {
                    Picker("", selection: $store.terminalApp) {
                        ForEach(store.installedTerminals, id: \.id) { Text($0.name).tag($0.id) }
                    }.pickerStyle(.menu).labelsHidden().controlSize(.small).fixedSize()
                }
                RowDivider()
                SettingsRow(symbol: "arrow.down.circle.fill", tint: .blue, title: L("Check for updates"),
                            note: L("Once a day on GitHub")) {
                    MiniSwitch(on: $store.checkUpdates, label: L("Check for updates"))
                }
                if popover {
                    RowDivider()
                    SettingsRow(symbol: "power", tint: .green, title: L("Open at login")) {
                        MiniSwitch(on: Binding(get: { store.launchAtLogin }, set: { store.setLaunchAtLogin($0) }), label: L("Open at login"))
                    }
                    if store.loginNeedsApproval || store.loginFailed {
                        VStack(alignment: .leading, spacing: 3) {
                            if store.loginNeedsApproval {
                                Button(L("Allow it in Settings → Login Items")) {
                                    SMAppService.openSystemSettingsLoginItems()
                                }.buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(.orange)
                            }
                            if store.loginFailed {
                                Text(L("macOS refused the change. Set it in Settings → Login Items.")).font(.system(size: 10)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                            }
                        }.padding(.leading, 40).padding(.bottom, 7)
                    }
                }
                RowDivider()
                SettingsRow(symbol: "globe", tint: .teal, title: L("Language")) {
                    LanguagePicker(store: store).pickerStyle(.menu).labelsHidden().controlSize(.small).fixedSize()
                }
            }

            HStack {
                Button {
                    withAnimation(.snappy) { store.resetAppearance() }
                } label: {
                    Label(L("Default look"), systemImage: "arrow.counterclockwise")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .buttonStyle(.plain).foregroundStyle(usageColor(0))
                .opacity(store.appearanceIsDefault ? 0 : 1).disabled(store.appearanceIsDefault)
                .help(L("Menu bar, section order and visibility as after install"))
                Spacer()
                Text("Claude usage widget \(appVersion)").font(.system(size: 10)).opacity(0.6)
            }.padding(.horizontal, 4).padding(.top, 6)
        }
    }

    var menuBarHint: String {
        switch store.menuBarShows {
        case "weekly": return L("The weekly limit in %%.")
        case "both": return L("The session and the weekly limit in %%.")
        case "icon": return L("Just the icon. Warnings (▲ memory, ⚠︎ limit) still show.")
        default: return L("The 5-hour session limit in %%.")
        }
    }
}

struct CardBackground: ViewModifier {
    let popover: Bool
    func body(content: Content) -> some View {
        if popover {
            content   // the menu-bar popover brings its own background (Liquid Glass on macOS 26)
        } else {
            content.modifier(GlassCard(cornerRadius: 30)).padding(12)
        }
    }
}

/// The card's background with white text on top: Liquid Glass on macOS 26 (dark, as its window always
/// has the dark appearance); before it (macOS 15) a
/// dark translucent material with a thin light edge, which keeps the white text readable on any
/// wallpaper.
struct GlassCard: ViewModifier {
    let cornerRadius: CGFloat
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(shape.fill(.regularMaterial).environment(\.colorScheme, .dark))
                .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
        }
    }
}

struct WidgetView: View {
    @ObservedObject var store: UsageStore
    var popover = false

    /// The popover never grows past the screen: taller content scrolls. The measured height lives
    /// in the store because @State needs the macro plugin (Xcode).
    /// `.id(language)`: a new language rebuilds every view. SwiftUI skips a view whose input is unchanged,
    /// so a ring with the same numbers kept its texts in the old language.
    var body: some View {
        if popover {
            let maxH = store.popoverMaxHeight
            ScrollView(.vertical) {
                panel.id(store.language).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    if abs(store.panelHeight - h) > 0.5 { store.panelHeight = h }
                }
            }
            .scrollIndicators(.automatic)
            .frame(width: 320, height: min(store.panelHeight, maxH))
        } else {
            panel.id(store.language)
        }
    }

    @ViewBuilder func section(_ sec: PanelSection, rings: [LimitItem], bars: [LimitItem]) -> some View {
        switch sec {
        case .weekChart:
            if let week = rings.first(where: { $0.id.hasSuffix("weekly_all") }) { WeekChart(item: week) }
        case .modelLimits:
            VStack(spacing: 10) { ForEach(bars) { Bar(item: $0, showForecast: store.error == nil) } }.opacity(store.error == nil ? 1 : 0.4)
        case .today:
            TodaySection(local: store.local)
        case .breakdown:
            BreakdownSection(store: store)
        case .tips:
            TipsSection(tips: store.tips)
        case .sessions:
            SessionsSection(store: store)
        case .memory:
            MemorySection(store: store)
        }
    }

    @ViewBuilder var panel: some View {
        let rings = store.limits.filter { $0.id.hasSuffix("session") || $0.id.hasSuffix("weekly_all") }
        let bars = store.limits.filter { !rings.map(\.id).contains($0.id) }

        VStack(alignment: .leading, spacing: 16) {
            if store.settingsOpen {
                HStack(spacing: 8) {
                    Button { withAnimation(.snappy) { store.settingsOpen = false } } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold)).foregroundStyle(usageColor(0))
                            Text(L("Settings")).font(.system(size: 15, weight: .bold))
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).keyboardShortcut(.cancelAction).help(L("Back to the panel"))
                    Spacer()
                    Button(L("Done")) { withAnimation(.snappy) { store.settingsOpen = false } }
                        .buttonStyle(.plain).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(usageColor(0))
                }
            } else {
            HStack(spacing: 8) {
                Image(systemName: "sparkle").font(.system(size: 14, weight: .bold)).foregroundStyle(usageColor(0))
                Text("Claude").font(.system(size: 15, weight: .bold))
                if !store.plan.isEmpty {
                    Text(store.plan).font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Color.primary.opacity(0.12), in: Capsule())
                }
                Spacer()
                Button { store.refresh() } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold))
                }.buttonStyle(.plain).opacity(0.6).help(L("Refresh")).accessibilityLabel(L("Refresh"))
                Button { withAnimation(.snappy) { store.settingsOpen = true } } label: {
                    Image(systemName: "gearshape").font(.system(size: 11, weight: .semibold))
                }.buttonStyle(.plain).opacity(0.6).help(L("Settings")).accessibilityLabel(L("Settings"))
                Button { store.notificationsOn.toggle() } label: {
                    Image(systemName: store.notificationsOn ? "bell.fill" : "bell.slash").font(.system(size: 11, weight: .semibold))
                }.buttonStyle(.plain).opacity(0.6).help(store.notificationsOn ? L("Notifications on") : L("Notifications off"))
                .accessibilityLabel(L("Notifications")).accessibilityValue(store.notificationsOn ? L("on") : L("off"))
                Menu {
                    LanguagePicker(store: store).pickerStyle(.inline)
                } label: {
                    Image(systemName: "globe").font(.system(size: 11, weight: .semibold))
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .opacity(0.6).help(L("Language")).accessibilityLabel(L("Language"))
                if popover {
                    Button { NSApp.terminate(nil) } label: {
                        Image(systemName: "power").font(.system(size: 11, weight: .semibold))
                    }.buttonStyle(.plain).opacity(0.6).help(L("Quit")).accessibilityLabel(L("Quit"))
                }
            }
            }

            if store.settingsOpen {
                SettingsView(store: store, popover: popover)
            } else {
            if rings.isEmpty {
                if let e = store.error {
                    NoLimits(store: store, error: e)
                } else {
                    Text(L("Loading…")).font(.system(size: 12)).opacity(0.7)
                        .frame(maxWidth: .infinity, minHeight: 120)
                }
            } else {
                HStack(alignment: .top, spacing: 8) { ForEach(rings) { Ring(item: $0, showForecast: store.error == nil) } }.opacity(store.error == nil ? 1 : 0.4)
                if let e = store.error {
                    StaleBanner(error: e, updated: store.updated)
                    if store.needsLogin { LimitsHelp(store: store) }
                }
            }

            // the sections in the user's order; a section with nothing to show takes no place
            let visible = store.sectionOrder.filter { sec in
                guard store.shows(sec) else { return false }
                switch sec {
                case .weekChart: return store.error == nil && rings.contains { $0.id.hasSuffix("weekly_all") }
                case .modelLimits: return !bars.isEmpty
                case .tips: return !store.tips.isEmpty
                default: return true
                }
            }
            ForEach(Array(visible.enumerated()), id: \.element) { i, sec in
                // week progress and per-model limits sit right under the rings, without a line between
                if !(sec.isLimitDetail && (i == 0 || visible[i - 1].isLimitDetail)) {
                    Divider().overlay(Color.primary.opacity(0.2))
                }
                section(sec, rings: rings, bars: bars)
            }

            if let r = store.newRelease { UpdateBanner(release: r) }

            HStack {
                if store.local.topModel != "—" {
                    Text(L("Mostly %@ today", store.local.topModel)).font(.system(size: 10)).lineLimit(1)
                }
                Spacer()
                if let e = store.error, !rings.isEmpty {
                    Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 10))
                } else if let u = store.updated {
                    Text(L("updated %@", u.shown())).font(.system(size: 10))
                }
            }.opacity(0.6)
            }
        }
        .foregroundStyle(popover ? Color.primary : .white)
        .padding(popover ? 18 : 20)
        .frame(width: 320)
        .modifier(CardBackground(popover: popover))
        .contextMenu {
            Button(L("Refresh")) { store.refresh() }
            Button(L("Settings…")) { store.settingsOpen = true }
            Menu(L("Language")) { LanguagePicker(store: store).pickerStyle(.inline) }
            if popover {
                Button(store.hotKeyTaken ? L("Shortcut ⌃⌥U is taken by another app")
                       : store.hotKeyOn ? L("Turn off shortcut ⌃⌥U")
                       : L("Turn on shortcut ⌃⌥U")) {
                    store.hotKeyOn.toggle()
                }.disabled(store.hotKeyTaken)
                Button(store.launchAtLogin ? L("Don't open at login")
                                           : L("Open at login")) {
                    store.setLaunchAtLogin(!store.launchAtLogin)
                }
            }
            Button(store.checkUpdates ? L("Don't check for updates")
                                      : L("Check for updates")) { store.checkUpdates.toggle() }
            Divider()
            Text("Claude usage widget \(appVersion)")
            Button(L("Quit widget")) { NSApp.terminate(nil) }
        }
    }
}

// MARK: - App

/// A system-wide shortcut through Carbon's RegisterEventHotKey: no Accessibility permission needed.
/// nil when another app already owns the combination.
final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    init?(keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        self.action = action
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, me in
            let hk = Unmanaged<HotKey>.fromOpaque(me!).takeUnretainedValue()
            if GetEventKind(event) == UInt32(kEventHotKeyReleased) { hk.down = false; return noErr }
            hk.pressed()
            return noErr
        }, 2, &specs, Unmanaged.passUnretained(self).toOpaque(), &handler)
        let id = EventHotKeyID(signature: OSType(0x434C5553), id: 1)   // 'CLUS'
        guard RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &ref) == noErr else {
            if let handler { RemoveEventHandler(handler) }
            return nil
        }
    }

    /// Held keys repeat the press: act once per press, until the keys are let go. A release that
    /// never arrives blocks presses only for a second.
    private var down = false
    private var lastPress = Date.distantPast
    private func pressed() {
        let now = Date()
        defer { lastPress = now }
        if down, now.timeIntervalSince(lastPress) < 1 { return }
        down = true
        action()
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let store = UsageStore()
    var bag: AnyCancellable?
    // menu bar mode
    var statusItem: NSStatusItem!
    var popover: NSPopover!
    /// Invisible window under the menu bar icon that the popover hangs from. On macOS 26 the status
    /// button's own window reports a frame off every screen; the popover opens fine from a click, but
    /// when it resizes (expanding sessions) AppKit re-anchors it to that frame and pushes it to a
    /// screen edge. A window of our own stays where the icon was clicked.
    var anchor: NSWindow?
    var hotKey: HotKey?
    let watchdog = MainThreadWatchdog()
    /// Where the icon was the last time a click opened the panel; the shortcut opens it there.
    var lastIconRect: NSRect? {
        get { prefs.string(forKey: "lastIconRect").map(NSRectFromString) }
        set { prefs.set(newValue.map(NSStringFromRect), forKey: "lastIconRect") }
    }
    // desktop card
    var cardWindow: NSWindow?
    var cardHost: NSHostingView<DesktopCard>?
    var cardBag: AnyCancellable?
    // desktop mode (--desktop)
    var window: NSWindow!
    var host: NSHostingView<WidgetView>!

    func applicationDidFinishLaunching(_ n: Notification) {
        if store.demo { store.loadDemo() }
        if CommandLine.arguments.contains("--desktop") { setUpDesktop() } else { setUpMenuBar() }
        cardBag = store.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.syncDesktopCard() }
        }
        syncDesktopCard()
        if store.demo { return }
        watchdog.start()
        diag.notice("started \(appVersion), screens: \(Self.screensText())")
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            diag.notice("screens changed: \(AppDelegate.screensText())")
        }
        UsageStore.restoreLoginItem()
        store.setLaunchAtLoginState()
        Notifier.shared.setUp()
        Notifier.shared.onShowSession = { [weak self] sid in self?.showSession(sid) }
        store.start()
        // after sleep the limits can be up to 5 minutes old exactly when you look; fetch once the
        // network is back (a few seconds after waking)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            diag.notice("woke from sleep")
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self?.store.refresh() }
        }
    }

    // MARK: menu bar

    func setUpMenuBar() {
        // The menu bar here is full and new items land behind the notch: ask for a slot near the clock
        // (position = points from the right edge). ⌘-dragging the icon later overrides this.
        // AppKit keeps these in the app's own domain; the demo uses its own name so it never moves yours.
        let itemName = isDemo ? "ClaudeUsageDemo" : "ClaudeUsage"
        let posKey = "NSStatusItem Preferred Position \(itemName)"
        if isDemo { UserDefaults.standard.register(defaults: [posKey: 300]) }   // in memory only
        else if UserDefaults.standard.object(forKey: posKey) == nil { UserDefaults.standard.set(300, forKey: posKey) }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = itemName
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.animates = true
        let vc = NSHostingController(rootView: WidgetView(store: store, popover: true))
        vc.sizingOptions = [.preferredContentSize]
        popover.contentViewController = vc

        updateStatusTitle()
        bag = store.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateStatusTitle(); self?.syncHotKey() }
        }
        syncHotKey()
    }

    /// ⌃⌥U opens and closes the panel; switched in the right-click menu.
    func syncHotKey() {
        if store.hotKeyOn, hotKey == nil {
            hotKey = HotKey(keyCode: kVK_ANSI_U, modifiers: controlKey | optionKey) { [weak self] in
                NSApp.activate(ignoringOtherApps: true)
                self?.showOrHidePopover(fromKeyboard: true)
            }
            if store.hotKeyTaken != (hotKey == nil) { store.hotKeyTaken = hotKey == nil }
        } else if !store.hotKeyOn, hotKey != nil {
            hotKey = nil
        }
    }

    @objc func togglePopover() { showOrHidePopover(fromKeyboard: false) }

    /// From a notification: open the panel with the session (if any) unfolded.
    func showSession(_ id: String?) {
        if let id, store.sessions.contains(where: { $0.id == id }) {
            store.sessionsOpen = true
            store.openSessions.insert(id)
        }
        NSApp.activate(ignoringOtherApps: true)
        guard statusItem != nil else { window?.makeKeyAndOrderFront(nil); return }   // --desktop
        if !(popover.isShown && popover.contentViewController?.view.window?.isVisible == true) {
            showOrHidePopover(fromKeyboard: true)
        }
    }

    /// When the last close began. NSPopover reports isShown until its closing animation ends, while the
    /// panel is already gone from the screen.
    var closingSince: Date?

    func showOrHidePopover(fromKeyboard: Bool) {
        guard let button = statusItem.button else { return }
        let panelVisible = popover.contentViewController?.view.window?.isVisible ?? false
        diag.notice("panel \(fromKeyboard ? "shortcut" : "click"): shown=\(self.popover.isShown) visible=\(panelVisible)")
        if popover.isShown, panelVisible {
            popover.performClose(nil)
            return
        }
        if popover.isShown {
            // Shown but not on screen: either this very click is closing it (a click on the icon closes a
            // transient popover before the button's action runs), or a close never finished and every
            // click and ⌃⌥U would only "close" it again, so the panel never came back. Finish that one now.
            if let since = closingSince, Date().timeIntervalSince(since) < 1 { return }
            diag.error("panel was stuck half-closed; closing it and opening again")
            store.refreshSessions()
            store.refreshOnOpen()
            reopenPanel(at: fromKeyboard ? lastIconRect ?? fallbackIconRect(button) : iconRect(button), button: button)
            return
        }
        store.refreshSessions()
        store.refreshOnOpen()
        let rect: NSRect
        if fromKeyboard {
            rect = lastIconRect ?? fallbackIconRect(button)
        } else {
            rect = iconRect(button)
            lastIconRect = rect
        }
        openPanel(at: rect, button: button, retried: false)
    }

    /// Counts the opens, so a check scheduled by one open never judges (and closes) a later one.
    var openCount = 0
    /// What to do once the current close has finished (see reopenPanel).
    var afterClose: (() -> Void)?

    /// Closes the panel and opens it again when the close is done. NSPopover ignores a show() during its
    /// closing animation, so close() and show() in one go leave no panel at all.
    func reopenPanel(at rect: NSRect, button: NSStatusBarButton) {
        let count = openCount
        afterClose = { [weak self] in
            guard let self, self.openCount == count else { return }   // opened by a click meanwhile
            self.openPanel(at: rect, button: button, retried: true)
        }
        popover.close()
        // a close that never reports its end must not leave you without the panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.runAfterClose() }
    }

    func runAfterClose() {
        let open = afterClose
        afterClose = nil
        open?()
    }

    func openPanel(at rect: NSRect, button: NSStatusBarButton, retried: Bool) {
        openCount += 1
        afterClose = nil
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) }
        // visibleFrame already excludes the menu bar; leave room for the popover arrow and a margin
        if let s = screen ?? NSScreen.main { store.popoverMaxHeight = s.visibleFrame.height - 50 }
        let w = anchor ?? makeAnchor()
        w.setFrame(rect, display: false)
        w.orderFrontRegardless()
        popover.show(relativeTo: w.contentView!.bounds, of: w.contentView!, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        diag.notice("panel open at \(Self.describe(rect)) on \(screen?.localizedName ?? "no screen")\(retried ? " (retry)" : "")")
        checkPanel(open: openCount, button: button, retried: retried, again: false)
    }

    /// Did the panel really appear? Logs what its window looks like, and opens it once more under the menu
    /// bar strip if it is shown but not on any screen, so a bad anchor doesn't leave you with nothing.
    /// It looks twice before that: macOS can report a panel as covered for a moment.
    func checkPanel(open: Int, button: NSStatusBarButton, retried: Bool, again: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            // closed, closing or opened anew meanwhile
            guard let self, self.openCount == open, self.popover.isShown, self.closingSince == nil else { return }
            let win = self.popover.contentViewController?.view.window
            let onScreen = (win?.isVisible ?? false) && win?.screen != nil && (win?.occlusionState.contains(.visible) ?? false)
            let detail = "visible=\(win?.isVisible ?? false) onScreen=\(onScreen) screen=\(win?.screen?.localizedName ?? "none") activeSpace=\(win?.isOnActiveSpace ?? false) frame=\(win.map { Self.describe($0.frame) } ?? "none") alpha=\(win?.alphaValue ?? 0)"
            if onScreen { diag.notice("panel appeared: " + detail); return }
            diag.error("panel did not appear\(again ? "" : " yet"): " + detail)
            guard again else { self.checkPanel(open: open, button: button, retried: retried, again: true); return }
            guard !retried else { return }
            self.reopenPanel(at: self.fallbackIconRect(button), button: button)
        }
    }

    static func screensText() -> String {
        NSScreen.screens.map { "\($0.localizedName) \(describe($0.frame))" }.joined(separator: "; ")
    }

    static func describe(_ r: NSRect) -> String { "x=\(Int(r.minX)) y=\(Int(r.minY)) w=\(Int(r.width)) h=\(Int(r.height))" }

    /// Where the icon really is, in screen coordinates. The button's window frame when it is on a screen
    /// and under the click, else the menu bar strip under the mouse (the icon was just clicked there).
    func iconRect(_ button: NSStatusBarButton) -> NSRect {
        let mouse = NSEvent.mouseLocation
        if let bw = button.window, bw.screen != nil {
            let r = bw.convertToScreen(button.convert(button.bounds, to: nil))
            if r.insetBy(dx: -4, dy: -4).contains(mouse) { return r }
        }
        guard let s = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) else { return NSRect(origin: mouse, size: .zero) }
        let top = s.frame.maxY, bottom = min(s.visibleFrame.maxY, top - 24)
        return NSRect(x: mouse.x - 12, y: bottom, width: 24, height: top - bottom)
    }

    /// Before the first click: the button's frame when it is on a screen, else near the clock on the
    /// screen with the menu bar (the slot the widget asks for).
    func fallbackIconRect(_ button: NSStatusBarButton) -> NSRect {
        if let bw = button.window, bw.screen != nil { return bw.convertToScreen(button.convert(button.bounds, to: nil)) }
        let s = NSScreen.screens.first ?? NSScreen.main!
        let top = s.frame.maxY, bottom = min(s.visibleFrame.maxY, top - 24)
        return NSRect(x: s.frame.maxX - 300, y: bottom, width: 24, height: top - bottom)
    }

    func makeAnchor() -> NSWindow {
        let w = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false
        w.ignoresMouseEvents = true; w.isReleasedWhenClosed = false
        w.level = .statusBar
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        anchor = w
        return w
    }

    func popoverWillClose(_ notification: Notification) { closingSince = Date() }

    func popoverDidClose(_ notification: Notification) {
        closingSince = nil
        store.settingsOpen = false   // the next open shows the panel, not the settings
        // a close that ends after the panel was opened again must not pull the anchor from under it
        if !popover.isShown { anchor?.orderOut(nil) }
        // on the next turn: NSPopover is still finishing the close while it calls this
        if afterClose != nil { DispatchQueue.main.async { [weak self] in self?.runAfterClose() } }
    }

    /// "✳ 6 %  ●2": session limit (or weekly, both, none: settings) + number of sessions currently working.
    func updateStatusTitle() {
        guard let button = statusItem?.button else { return }
        let session = store.limits.first { $0.id.hasSuffix("session") }
        let weekly = store.limits.first { $0.id.hasSuffix("weekly_all") }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        let title = NSMutableAttributedString()
        for p in store.menuBarParts {
            switch p.kind {
            case .text: title.append(NSAttributedString(string: p.text, attributes: [.font: font, .foregroundColor: p.color]))
            case .mark: title.append(NSAttributedString(string: p.text, attributes: [.font: NSFont.systemFont(ofSize: 8), .foregroundColor: p.color, .baselineOffset: 1.5]))
            case .dot: title.append(NSAttributedString(string: p.text, attributes: [.font: NSFont.systemFont(ofSize: 7), .foregroundColor: p.color, .baselineOffset: 1.5]))
            }
        }
        let img = NSImage(systemSymbolName: "sparkle", accessibilityDescription: "Claude")?
            .withSymbolConfiguration(.init(pointSize: 12.5, weight: .semibold))
        img?.isTemplate = true
        // every store change lands here; re-setting an equal title still re-lays out the status item
        if button.image == nil { button.image = img }
        button.imagePosition = title.length == 0 ? .imageOnly : .imageLeading
        if !button.attributedTitle.isEqual(to: title) { button.attributedTitle = title }
        if store.error != nil { button.toolTip = store.error } else {
            button.toolTip = [session.map { L("Session %d%%", Int($0.percent)) }, weekly.map { L("Week %d%%", Int($0.percent)) }]
                .compactMap { $0 }.joined(separator: " · ").nonEmpty ?? "Claude usage"
        }
    }

    // MARK: desktop card

    /// Shows, hides and sizes the desktop card. Its saved position keeps the name of the memory-only
    /// card it grew from, so an update leaves it where the user put it.
    func syncDesktopCard() {
        guard store.desktopCard, !store.deskParts.isEmpty else { cardWindow?.orderOut(nil); return }
        if cardWindow == nil {
            let host = NSHostingView(rootView: DesktopCard(store: store))
            // the card has the size the user chose and only syncDesktopCard sizes the window, keeping
            // its top-left corner: left to itself the hosting view resizes it from the bottom
            host.sizingOptions = []
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 270, height: 260), styleMask: [.borderless], backing: .buffered, defer: false)
            w.contentView = host
            w.appearance = NSAppearance(named: .darkAqua)   // white text: in light mode the glass would be white too
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.isMovableByWindowBackground = true
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            // the demo doesn't remember where its card was, so it never moves yours
            if !isDemo { w.setFrameAutosaveName("MemoryWidget") }
            if !(!isDemo && w.setFrameUsingName("MemoryWidget") && w.frame.width > 10), let s = (NSScreen.screens.first { $0.localizedName.contains("Built-in") } ?? NSScreen.screens.first)?.visibleFrame {
                // under the system widgets (calendar/weather + photos) in the left column
                w.setFrame(NSRect(x: s.minX + 4, y: s.maxY - 370 - 260, width: 270, height: 260), display: false)
            }
            cardWindow = w; cardHost = host
        }
        guard let w = cardWindow else { return }
        // the card's size plus the 10 pt margin around its glass
        let size = CGSize(width: store.deskSize.width + 20, height: store.deskSize.height + 20)
        if size != w.frame.size {
            let top = NSPoint(x: w.frame.minX, y: w.frame.maxY)
            w.setContentSize(size); w.setFrameTopLeftPoint(top)
        }
        if !w.isVisible { w.orderFrontRegardless() }
    }

    // MARK: desktop

    // Grow/shrink with the content while keeping the top-left corner fixed.
    func fitToContent() {
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        let top = NSPoint(x: window.frame.minX, y: window.frame.maxY)
        window.setContentSize(size)
        window.setFrameTopLeftPoint(top)
    }

    func setUpDesktop() {
        host = NSHostingView(rootView: WidgetView(store: store))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 344, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.appearance = NSAppearance(named: .darkAqua)   // white text, see syncDesktopCard
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isMovableByWindowBackground = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if !isDemo { window.setFrameAutosaveName("ClaudeUsageWidget") }
        let restored = !isDemo && window.setFrameUsingName("ClaudeUsageWidget") && window.frame.width > 10
        if !restored, let s = NSScreen.main?.visibleFrame {
            // below the system widgets in the top-left column
            window.setFrame(NSRect(x: s.minX + 4, y: s.maxY - 300 - 300, width: 344, height: 300), display: false)
        }
        fitToContent()
        window.orderFrontRegardless()
        bag = store.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.fitToContent() }
        }
    }
}

@main
struct Main {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--version") { print("Claude usage widget \(appVersion)"); return }
        // --statusline [--no-color]: one line for Claude Code's status line, from the widget's limits cache
        if CommandLine.arguments.contains("--statusline") { StatusLine.run(arguments: CommandLine.arguments); return }
        // --open-at-login on|off|status: the panel's Open at login switch, for scripts (install.sh)
        if let i = CommandLine.arguments.firstIndex(of: "--open-at-login") {
            let arg = CommandLine.arguments.dropFirst(i + 1).first ?? "status"
            do {
                if arg == "on" || arg == "off" { prefs.set(arg == "on", forKey: "openAtLogin") }
                if arg == "on" { try SMAppService.mainApp.register() }
                if arg == "off" { try SMAppService.mainApp.unregister() }
            } catch {
                FileHandle.standardError.write("open at login: \(error.localizedDescription)\n".data(using: .utf8)!)
                exit(1)
            }
            let s = SMAppService.mainApp.status
            print("open at login: " + (s == .enabled ? "on" : s == .requiresApproval ? "needs approval in System Settings → Login Items" : "off"))
            exit(s == .requiresApproval ? 2 : 0)
        }
        // --strings [code]: the English keys, or a language's file to fill in; --check-translations [folder]
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--strings") {
            TranslationTools.printStrings(code: args.dropFirst(i + 1).first.flatMap { $0.hasPrefix("-") ? nil : $0 })
            return
        }
        if let i = args.firstIndex(of: "--check-translations") {
            exit(TranslationTools.check(folder: args.dropFirst(i + 1).first.map { URL(fileURLWithPath: $0) } ?? Lang.folder))
        }
        if CommandLine.arguments.contains("--dump") {   // print what the widget sees, for debugging
            let scanStart = Date()
            let local = LocalScanner.scan()
            print(String(format: "log scan %.2f s", Date().timeIntervalSince(scanStart)))
            let sessions = SessionScanner.scan()
            for x in sessions {
                print("\(x.status)\t\(x.name)\t\(x.folder)\tup \(duration(Date().timeIntervalSince(x.startedAt)))\t\(compact(local.perSession[x.id] ?? 0)) tok\t\(x.subagents.count) agents\tctx \(compact(x.context.tokens))/\(compact(x.context.limit)) \(Int(x.contextPercent))% ttl \(Int(x.context.cacheTTL/60))m\(x.cacheExpired ? " EXPIRED" : "")")
                for a in x.subagents.prefix(3) {
                    print("    \(a.running ? "RUN" : "done")\t\(a.title)\t\(a.model)\t\(a.start.map { duration((a.end ?? $0).timeIntervalSince($0)) } ?? "-")\t\(compact(a.tokens)) tok\t\(a.toolCalls) tools")
                }
            }
            let hs = Date()
            let handoffs = HandoffScanner.scan(sessions)
            print(String(format: "handoffs (%.2f s):", Date().timeIntervalSince(hs)))
            for h in handoffs {
                print("  \(h.fileName)\t\(h.ready ? "" : "[being written] ")\(h.title)\n    from \(h.sourceName ?? "?") → \(h.nextName ?? "not picked up yet")")
            }
            print("today \(compact(local.todayTokens)) tok, week \(compact(local.weekTokens))")
            print("7 days by project: " + local.byProject.prefix(8).map { "\($0.id) \(compact($0.tokens))" }.joined(separator: ", "))
            print("7 days by model: " + local.byModel.map { "\($0.id) \(compact($0.tokens))" }.joined(separator: ", "))
            let login: [SMAppService.Status: String] = [.enabled: "on", .notRegistered: "off", .requiresApproval: "needs approval in Settings", .notFound: "off (never registered)"]
            print("open at login: \(login[SMAppService.mainApp.status] ?? "?")")
            print("version \(appVersion)")
            print("shortcut ⌃⌥U: " + (HotKey(keyCode: kVK_ANSI_U, modifiers: controlKey | optionKey) {} != nil ? "registers" : "can't be registered (another app holds it)"))
            let m = MemScanner.scan()
            print("mem used \(gb(m.used))/\(gb(m.total)) app \(gb(m.app)) wired \(gb(m.wired)) compr \(gb(m.compressed)) swap \(gb(m.swap)) pressure \(m.pressure) unreadable \(m.unreadable)")
            for a in m.apps.prefix(10) { print("  \(gb(a.bytes))\t\(a.processes)x\t\(a.name)") }
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                switch await RemoteUsage.fetch() {
                case .success(let r): for l in r.limits {
                    let budget = dailyBudget(l).map { $0.text() + ($0.over ? " (last 24 h used more)" : "") } ?? "-"
                    print("limit \(l.kind)\t\(l.model ?? "-")\t\(Int(l.percent))%\t\(forecast(l) ?? "no forecast yet")\tbudget \(budget)\t\(LimitHistory.window(l).count) samples")
                }
                case .failure(let e): print("limits ERROR: \(e.message)")
                }
                if let c = LimitsCache.read() {
                    print("limits cache for --statusline: fetched \(duration(Date().timeIntervalSince(c.fetchedAt))) ago, \(c.limits.count) limits")
                } else {
                    print("limits cache for --statusline: none yet (the running widget writes it after a fetch)")
                }
                if let r = await UpdateCheck.latest() {
                    print("latest release \(r.version): " + (UpdateCheck.isNewer(r.version, than: appVersion) ? "update available" : "up to date"))
                } else {
                    print("latest release: none found (offline or not published yet)")
                }
                done.signal()
            }
            done.wait()
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
