import SwiftUI
import AppKit
import Combine
import UserNotifications
import ServiceManagement
import Carbon.HIToolbox
import os

/// The released version (also written into Info.plist by build.sh) and where releases live.
let appVersion = "1.1.2"
let repoSlug = "jandolecekk/claude-usage-widget"

/// Diagnostics in the macOS unified log (Console, or `log show --predicate 'subsystem == "com.jandolecek.claude-usage"'`):
/// panel open/close, shortcut, limit fetches and main-thread stalls. Never tokens, never session names.
let diag = Logger(subsystem: "com.jandolecek.claude-usage", category: "widget")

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

// MARK: - Data

/// UI language: the system's until the CZ/EN switch in the panel is used (persisted).
enum Lang {
    /// The CZ/EN choice from the panel; until one is made, Czech only for a Czech system language.
    static var english: Bool {
        get {
            if CommandLine.arguments.contains("--en") { return true }   // this run only, nothing saved (screenshots)
            if let saved = UserDefaults.standard.string(forKey: "language") { return saved == "en" }
            return !(Locale.preferredLanguages.first ?? "en").hasPrefix("cs")
        }
        set { UserDefaults.standard.set(newValue ? "en" : "cs", forKey: "language") }
    }
}

func tr(_ cs: String, _ en: String) -> String { Lang.english ? en : cs }

struct LimitItem: Identifiable {
    let id: String
    let kind: String
    let model: String?      // per-model weekly limits
    let percent: Double
    let resetsAt: Date?
    let severity: String

    var label: String {
        switch kind {
        case "session": return "Session (5 h)"
        case "weekly_all": return tr("Týden – vše", "Week – all")
        default: return tr("Týden – ", "Week – ") + (model ?? kind)
        }
    }
}

struct LocalStats {
    var todayTokens = 0, todayOutput = 0, todayMessages = 0, todaySessions = 0
    var weekTokens = 0
    var daily: [Int] = Array(repeating: 0, count: 7)   // oldest → today
    var topModel = "—"
    var perSession: [String: Int] = [:]   // sessionId → tokens in last 7 days (incl. subagents)
}

struct SubagentInfo: Identifiable {
    let id: String
    let description: String, type: String, model: String
    let start: Date?, end: Date?
    let running: Bool
    let tokens: Int, toolCalls: Int
}

struct SessionInfo: Identifiable {
    let id: String          // sessionId
    let pid: Int32
    let name: String, folder: String, cwd: String
    let status: String, kind: String
    let startedAt: Date, updatedAt: Date
    var subagents: [SubagentInfo]
    var context = ContextInfo()

    var contextPercent: Double { context.limit > 0 ? Double(context.tokens) / Double(context.limit) * 100 : 0 }
    var idleFor: TimeInterval { status == "idle" ? Date().timeIntervalSince(updatedAt) : 0 }
    /// Prompt cache has expired, so the next message re-reads the whole context at full price.
    var cacheExpired: Bool { status == "idle" && context.tokens > 0 && idleFor > context.cacheTTL }
}

struct ContextInfo {
    var tokens = 0          // size of the last request sent = current context
    var limit = 0
    var model = ""
    var cacheTTL: TimeInterval = 300
}

/// Context window per model. Not stored in the logs: 1M is what Claude Code uses for the 5.x Opus/Fable/Sonnet
/// models here (sessions reached 966k, auto-compact fired at 976k); Haiku stays at 200k.
func contextLimit(for model: String) -> Int {
    model.contains("haiku") ? 200_000 : 1_000_000
}

enum SessionScanner {
    private static var cache: [String: (Date, SubagentInfo)] = [:]   // path → (mtime, parsed)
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
        var out: [SessionInfo] = []
        for f in files where f.pathExtension == "json" {
            guard let d = try? Data(contentsOf: f),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let pid = (o["pid"] as? NSNumber)?.int32Value, kill(pid, 0) == 0,
                  let sid = o["sessionId"] as? String, let cwd = o["cwd"] as? String else { continue }
            func ms(_ k: String) -> Date { Date(timeIntervalSince1970: ((o[k] as? NSNumber)?.doubleValue ?? 0) / 1000) }
            let subDir = home.appendingPathComponent("projects/\(projectDir(for: cwd))/\(sid)/subagents")
            out.append(SessionInfo(id: sid, pid: pid,
                                   name: o["name"] as? String ?? String(sid.prefix(8)),
                                   folder: (cwd as NSString).lastPathComponent, cwd: cwd,
                                   status: o["status"] as? String ?? "?", kind: o["kind"] as? String ?? "",
                                   startedAt: ms("startedAt"), updatedAt: ms("updatedAt"),
                                   subagents: subagents(in: subDir),
                                   context: context(of: home.appendingPathComponent("projects/\(projectDir(for: cwd))/\(sid).jsonl"))))
        }
        let rank = ["busy": 0, "shell": 1]
        return out.sorted { (rank[$0.status] ?? 2, -$0.updatedAt.timeIntervalSince1970) < (rank[$1.status] ?? 2, -$1.updatedAt.timeIntervalSince1970) }
    }

    /// Reads the tail of the main transcript and takes the last main-thread request's input size.
    static func context(of url: URL) -> ContextInfo {
        guard let h = try? FileHandle(forReadingFrom: url) else { return ContextInfo() }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > 1_000_000 ? size - 1_000_000 : 0)
        guard let data = try? h.readToEnd(), let text = String(data: data, encoding: .utf8) else { return ContextInfo() }
        for line in text.split(separator: "\n").reversed() where line.contains("\"type\":\"assistant\"") {
            guard !line.contains("\"isSidechain\":true"),
                  let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let msg = o["message"] as? [String: Any], let u = msg["usage"] as? [String: Any],
                  let model = msg["model"] as? String, model != "<synthetic>" else { continue }
            func n(_ k: String) -> Int { (u[k] as? NSNumber)?.intValue ?? 0 }
            let cc = u["cache_creation"] as? [String: Any]
            let oneHour = ((cc?["ephemeral_1h_input_tokens"] as? NSNumber)?.intValue ?? 0) > 0
            return ContextInfo(tokens: n("input_tokens") + n("cache_creation_input_tokens") + n("cache_read_input_tokens"),
                               limit: contextLimit(for: model), model: prettyModel(model),
                               cacheTTL: oneHour ? 3600 : 300)
        }
        return ContextInfo()
    }

    static func subagents(in dir: URL) -> [SubagentInfo] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        var list: [SubagentInfo] = []
        for f in files where f.pathExtension == "jsonl" {
            guard let mtime = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { continue }
            let running = Date().timeIntervalSince(mtime) < 90
            if let c = cache[f.path], c.0 == mtime {
                let a = c.1
                list.append(SubagentInfo(id: a.id, description: a.description, type: a.type, model: a.model,
                                         start: a.start, end: a.end, running: running, tokens: a.tokens, toolCalls: a.toolCalls))
                continue
            }
            var meta: [String: Any] = [:]
            let metaURL = f.deletingPathExtension().appendingPathExtension("meta.json")
            if let d = try? Data(contentsOf: metaURL), let m = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { meta = m }
            var start: Date?, end: Date?, tokens = 0, tools = 0, model = meta["model"] as? String ?? ""
            var seen = Set<String>()
            if let text = try? String(contentsOf: f, encoding: .utf8) {
                text.enumerateLines { line, _ in
                    guard let d = line.data(using: .utf8),
                          let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
                    if let ts = o["timestamp"] as? String, let t = iso.date(from: ts) {
                        if start == nil { start = t }; end = t
                    }
                    guard o["type"] as? String == "assistant", let msg = o["message"] as? [String: Any] else { return }
                    if let m = msg["model"] as? String { model = m }
                    if let content = msg["content"] as? [[String: Any]] {
                        tools += content.filter { $0["type"] as? String == "tool_use" }.count
                    }
                    let key = (o["requestId"] as? String ?? "") + (msg["id"] as? String ?? "")
                    guard let u = msg["usage"] as? [String: Any], seen.insert(key).inserted else { return }
                    for k in ["input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"] {
                        tokens += (u[k] as? NSNumber)?.intValue ?? 0
                    }
                }
            }
            let a = SubagentInfo(id: f.lastPathComponent,
                                 description: meta["description"] as? String ?? "subagent",
                                 type: meta["agentType"] as? String ?? "", model: prettyModel(model),
                                 start: start, end: end, running: running, tokens: tokens, toolCalls: tools)
            cache[f.path] = (mtime, a)
            list.append(a)
        }
        return list.sorted { ($0.running ? 1 : 0, $0.start ?? .distantPast) > ($1.running ? 1 : 0, $1.start ?? .distantPast) }
    }
}

struct AppMem: Identifiable {
    let id: String          // display name
    let bytes: UInt64
    let processes: Int
    let isClaudeCode: Bool
}

struct MemStats {
    var total: UInt64 = 0, used: UInt64 = 0, app: UInt64 = 0, wired: UInt64 = 0
    var compressed: UInt64 = 0, cached: UInt64 = 0, swap: UInt64 = 0
    var pressure: Int32 = 1          // kern.memorystatus_vm_pressure_level: 1 normal, 2 warning, 4 critical
    var apps: [AppMem] = []
    var perPid: [Int32: UInt64] = [:] // footprint incl. child processes, for Claude Code sessions
    var unreadable = 0

    var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
    var pressureText: String { pressure >= 4 ? tr("kritické", "critical") : pressure >= 2 ? tr("zvýšené", "elevated") : tr("normální", "normal") }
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
        if path.hasSuffix("com.apple.Virtualization.VirtualMachine") { return tr("Virtuální stroj (Claude Cowork)", "Virtual machine (Claude Cowork)") }
        if let r = path.range(of: ".app/") {
            let app = String(path[..<r.lowerBound])
            return (app as NSString).lastPathComponent
        }
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? "?" : name
    }
}

func gb(_ b: UInt64) -> String {
    let g = Double(b) / 1_073_741_824
    return g >= 1 ? String(format: "%.1f GB", g) : String(format: "%.0f MB", Double(b) / 1_048_576)
}

@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    private let defaults = UserDefaults.standard
    private var inBundle: Bool { Bundle.main.bundleIdentifier != nil }

    var enabled: Bool {
        get { defaults.object(forKey: "notificationsEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "notificationsEnabled") }
    }

    func setUp() {
        guard inBundle else { return }   // UNUserNotificationCenter needs an .app bundle
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        c.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Fires at most once per `key` (persisted, so restarts don't repeat alerts).
    func send(key: String? = nil, title: String, body: String) {
        guard enabled else { return }
        if let key {
            // oldest first, so trimming to 300 drops the oldest keys (a Set kept a random 300 and
            // forgot recent ones, which then fired again)
            var fired = defaults.stringArray(forKey: "firedAlerts") ?? []
            guard !fired.contains(key) else { return }
            fired.append(key)
            defaults.set(Array(fired.suffix(300)), forKey: "firedAlerts")
        }
        if inBundle {
            let c = UNMutableNotificationContent()
            c.title = title; c.body = body; c.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        } else {
            let esc = { (x: String) in x.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "'") }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", "display notification \"\(esc(body))\" with title \"\(esc(title))\""]
            try? p.run()
        }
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
    @Published var error: String?
    @Published var sessions: [SessionInfo] = []
    @Published var sessionsOpen = false
    @Published var openSessions = Set<String>()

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
    @Published var memDesktop = UserDefaults.standard.object(forKey: "memDesktop") as? Bool ?? true {
        didSet { UserDefaults.standard.set(memDesktop, forKey: "memDesktop") }
    }
    private var scanningMem = false

    // Start at login via the system's Login Items (SMAppService), for the app at its current path.
    @Published var hotKeyOn = UserDefaults.standard.object(forKey: "hotKey") as? Bool ?? true {
        didSet { UserDefaults.standard.set(hotKeyOn, forKey: "hotKey") }
    }
    @Published var hotKeyTaken = false   // another app owns ⌃⌥U

    @Published var checkUpdates = UserDefaults.standard.object(forKey: "checkUpdates") as? Bool ?? true {
        didSet { UserDefaults.standard.set(checkUpdates, forKey: "checkUpdates"); if checkUpdates { checkForUpdate(force: true) } else { newRelease = nil } }
    }
    @Published var newRelease: UpdateCheck.Release?

    func checkForUpdate(force: Bool = false) {
        guard checkUpdates, !demo else { return }
        let last = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date ?? .distantPast
        guard force || Date().timeIntervalSince(last) > 86400 else { return }
        UserDefaults.standard.set(Date(), forKey: "lastUpdateCheck")
        Task {
            guard let r = await UpdateCheck.latest() else { return }   // offline or no release yet: say nothing
            newRelease = UpdateCheck.isNewer(r.version, than: appVersion) ? r : nil
        }
    }

    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var loginNeedsApproval = SMAppService.mainApp.status == .requiresApproval
    @Published var loginError: String?

    func setLaunchAtLogin(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "openAtLogin")   // the choice itself (see restoreLoginItem)
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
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
        guard UserDefaults.standard.bool(forKey: "openAtLogin"), SMAppService.mainApp.status != .enabled else { return }
        try? SMAppService.mainApp.register()
    }

    /// --demo: made-up data for screenshots; nothing is read from this Mac or sent anywhere.
    let demo = CommandLine.arguments.contains("--demo")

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
                    Notifier.shared.send(key: "mem-\(hour)", title: tr("Kritické zatížení paměti", "Critical memory pressure"),
                                         body: tr("Nejvíc bere \(top.id) (\(gb(top.bytes))). Swap \(gb(m.swap)).",
                                                  "\(top.id) uses the most (\(gb(top.bytes))). Swap \(gb(m.swap))."))
                }
            }
        }
    }

    @Published var notificationsOn = Notifier.shared.enabled { didSet { Notifier.shared.enabled = notificationsOn } }
    // refresh() re-creates error texts in the new language
    @Published var english = Lang.english { didSet { Lang.english = english; refresh() } }
    private var lastStatus: [String: String] = [:]
    private var busySince: [String: Date] = [:]   // sessionId → when it last started working
    /// "Waiting for you" only after a longer run: a quick reply you are watching needs no notification.
    static let finishedNoticeAfter: TimeInterval = 120

    func refreshSessions() {
        if demo { return }
        guard !scanningSessions else { return }
        scanningSessions = true
        Task.detached {
            let list = SessionScanner.scan()
            await MainActor.run {
                self.sessionAlerts(list)
                self.sessions = list; self.scanningSessions = false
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
                if worked >= Self.finishedNoticeAfter {
                    Notifier.shared.send(title: tr("\(s.name) čeká na tebe", "\(s.name) is waiting for you"),
                                         body: tr("Session v \(s.folder) dokončila práci po \(duration(worked)).",
                                                  "Session in \(s.folder) finished after \(duration(worked))."))
                }
            }
            for t in [80.0, 90.0] where s.contextPercent >= t {
                Notifier.shared.send(key: "ctx-\(s.id)-\(Int(t))",
                                     title: tr("Kontext \(s.name): \(Int(s.contextPercent)) %", "Context \(s.name): \(Int(s.contextPercent))%"),
                                     body: t >= 90 ? tr("Blíží se auto-compact. Zadej /compact, nebo začni novou session.",
                                                        "Auto-compact is close. Run /compact or start a new session.")
                                                   : tr("Na nový úkol je lepší nová session (nebo /compact).",
                                                        "A new task is better in a new session (or /compact)."))
            }
        }
        lastStatus = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0.status) })
        busySince = busySince.filter { lastStatus[$0.key] != nil }   // closed sessions
    }

    private func limitAlerts() {
        for l in limits where l.kind != "session" {
            guard let hit = limitHit(l), hit != .distantFuture, hit.timeIntervalSinceNow < 2 * 86400, let f = forecast(l) else { continue }
            let stamp = Int(l.resetsAt?.timeIntervalSince1970 ?? 0) / 3600
            Notifier.shared.send(key: "pace-\(l.id)-\(stamp)",
                                 title: tr("Týdenní limit dojde před resetem", "Weekly limit will run out before the reset"),
                                 body: f + " · " + resetText(l.resetsAt) + ".")
        }
        for l in limits where l.id.hasSuffix("session") || l.id.hasSuffix("weekly_all") {
            let stamp = Int(l.resetsAt?.timeIntervalSince1970 ?? 0) / 3600
            for t in [80.0, 95.0] where l.percent >= t {
                Notifier.shared.send(key: "lim-\(l.id)-\(Int(t))-\(stamp)",
                                     title: tr("\(l.label): \(Int(l.percent)) % limitu", "\(l.label): \(Int(l.percent))% of limit"),
                                     body: capFirst(resetText(l.resetsAt)) + ".")
            }
        }
        let d = UserDefaults.standard
        let (state, back) = LimitBack.check(limits, state: d.dictionary(forKey: LimitBack.stateKey) as? [String: Double] ?? [:])
        d.set(state, forKey: LimitBack.stateKey)
        for l in back {
            Notifier.shared.send(title: tr("\(l.label): limit je zpět", "\(l.label): limit is back"),
                                 body: tr("Limit se resetoval, teď je na \(Int(l.percent)) %. Můžeš pokračovat.",
                                          "The limit has reset and is at \(Int(l.percent))% now. You can carry on."))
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
                           text: f + tr(" – zvolni, nebo dej lehčí úkoly menšímu modelu.", " – slow down or give lighter tasks to a smaller model."),
                           urgent: true))
        }
        // the ring already says when the week runs out; the tip only when it is under a day away
        if let w = limits.first(where: { $0.id.hasSuffix("weekly_all") }), let hit = limitHit(w), hit != .distantFuture,
           hit.timeIntervalSinceNow < 86400, let f = forecast(w) {
            out.append(Tip(id: "week-pace", icon: "calendar.badge.exclamationmark",
                           text: f + tr(" (\(resetText(w.resetsAt))). Uber, nebo přesuň práci na menší model.",
                                        " (\(resetText(w.resetsAt))). Ease off or move work to a smaller model."),
                           urgent: true))
        } else if let w = limits.first(where: { $0.id.hasSuffix("weekly_all") }), w.percent >= 70 {
            out.append(Tip(id: "week", icon: "calendar", text: tr("Týdenní limit \(Int(w.percent)) % – \(resetText(w.resetsAt)).",
                                                                 "Weekly limit \(Int(w.percent))% – \(resetText(w.resetsAt))."), urgent: w.percent >= 90))
        }
        for s in sessions {
            if s.contextPercent >= 70 {
                out.append(Tip(id: "ctx-\(s.id)", icon: "rectangle.stack.badge.minus",
                               text: tr("\(s.name): kontext \(Int(s.contextPercent)) % – na nový úkol nová session, jinak /compact.",
                                       "\(s.name): context \(Int(s.contextPercent))% – new task, new session; otherwise /compact."),
                               urgent: s.contextPercent >= 85))
            }
        }
        if mem.pressure >= 2 {
            let idleCC = sessions.filter { $0.status == "idle" && $0.idleFor > 3600 }
            let idleBytes = idleCC.reduce(UInt64(0)) { $0 + (mem.perPid[$1.pid] ?? 0) }
            var t = tr("Paměť pod tlakem (\(mem.pressureText), swap \(gb(mem.swap))).", "Memory under pressure (\(mem.pressureText), swap \(gb(mem.swap))).")
            if let top = mem.apps.first { t += tr(" Nejvíc: \(top.id) \(gb(top.bytes)).", " Top: \(top.id) \(gb(top.bytes)).") }
            if idleBytes > 300_000_000 {
                t += tr(" \(idleCC.count) session nečinných přes 1 h drží \(gb(idleBytes)) – zavři je.",
                        " \(idleCC.count) sessions idle for over 1 h hold \(gb(idleBytes)) – close them.")
            }
            out.append(Tip(id: "mem", icon: "memorychip", text: t, urgent: mem.pressure >= 4))
        }
        let cold = sessions.filter { $0.contextPercent < 70 && $0.cacheExpired && $0.context.tokens >= 150_000 }
        if !cold.isEmpty {
            let names = cold.prefix(3).map(\.name).joined(separator: ", ") + (cold.count > 3 ? " +\(cold.count - 3)" : "")
            out.append(Tip(id: "cache", icon: "snowflake",
                           text: tr("Vychladlá cache: \(names). Další zpráva znovu načte celý kontext (150k+). Na nové téma raději novou session.",
                                     "Cold cache: \(names). The next message re-reads the whole context (150k+). For a new topic, start a new session."),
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
        updated = now; error = nil

        var l = LocalStats()
        l.todayTokens = 84_300_000; l.todayOutput = 412_000; l.todayMessages = 386; l.todaySessions = 4
        l.daily = [96, 141, 12, 0, 118, 163, 84].map { $0 * 1_000_000 }
        l.weekTokens = l.daily.reduce(0, +)
        l.topModel = "Opus 5.5"
        local = l

        func sub(_ d: String, _ m: String, mins: Double, running: Bool, tok: Int, tools: Int) -> SubagentInfo {
            SubagentInfo(id: d, description: d, type: "general-purpose", model: m, start: now.addingTimeInterval(-mins * 60),
                         end: running ? nil : now.addingTimeInterval(-mins * 30), running: running, tokens: tok, toolCalls: tools)
        }
        func ses(_ id: String, _ name: String, _ folder: String, _ status: String, up: Double, idle: Double,
                 ctx: Int, tok: Int, subs: [SubagentInfo] = []) -> SessionInfo {
            var x = SessionInfo(id: id, pid: Int32(40_000 + abs(id.hashValue % 9_000)), name: name, folder: folder, cwd: "~/code/" + folder, status: status, kind: "",
                                startedAt: now.addingTimeInterval(-up * 60), updatedAt: now.addingTimeInterval(-idle * 60), subagents: subs)
            x.context = ContextInfo(tokens: ctx, limit: 1_000_000, model: "claude-opus-5-5", cacheTTL: 3600)
            local.perSession[id] = tok
            return x
        }
        sessions = [
            ses("d1", "Checkout redesign", "storefront", "busy", up: 48, idle: 0, ctx: 412_000, tok: 31_400_000,
                subs: [sub("Audit payment form states", "Sonnet 5.5", mins: 6, running: true, tok: 820_000, tools: 23)]),
            ses("d2", "Fix flaky e2e tests", "storefront", "shell", up: 22, idle: 0, ctx: 168_000, tok: 9_800_000),
            ses("d3", "API rate limiter", "gateway", "idle", up: 95, idle: 4, ctx: 286_000, tok: 21_700_000),
            ses("d4", "Release notes 2.4", "docs", "idle", up: 130, idle: 74, ctx: 92_000, tok: 3_100_000)]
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

    func refresh() {
        if demo { return }
        refreshSessions()
        guard !refreshing else { return }
        refreshing = true
        Task.detached {
            let local = LocalScanner.scan()
            let remote = await RemoteUsage.fetch()
            await MainActor.run {
                self.local = local
                switch remote {
                case .success(let r):
                    diag.notice("limits: \(r.limits.map { "\($0.kind) \(Int($0.percent))%" }.joined(separator: ", "), privacy: .public)")
                    LimitHistory.record(r.limits)
                    self.limits = r.limits; self.plan = r.plan
                    self.updated = Date(); self.error = nil
                    self.limitAlerts()
                case .failure(let e):
                    diag.error("limits failed: \(e.message, privacy: .public)")
                    self.error = e.message
                }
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
    let message: String
    var tokenStale = false   // the CLI can fix it by refreshing its token (expired / rejected)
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

    static func planName(_ sub: String?, _ tier: String?) -> String {
        var s = (sub ?? "").capitalized
        if let t = tier, let r = t.range(of: #"max_(\d+)x"#, options: .regularExpression) {
            s += " · Max " + t[r].replacingOccurrences(of: "max_", with: "")
        }
        return s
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
        let at = until.formatted(date: .omitted, time: .shortened)
        return WidgetError(message: tr("Claude teď omezuje dotazy na limity (429). Zkusím to znovu v \(at).",
                                       "Claude is rate-limiting usage requests (429). Trying again at \(at)."))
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

    static func fetchOnce() async -> Swift.Result<Result, WidgetError> {
        let relogin = tr("v Terminálu spusť claude a dej /login", "run claude in Terminal and /login")
        let (login, timedOut) = credentials()
        if timedOut {
            return .failure(WidgetError(message: tr("Klíčenka neodpovídá (možná čeká dialog o přístupu). Zkusím to znovu.",
                                                    "The Keychain isn't answering (maybe an access prompt is waiting). Will try again.")))
        }
        guard let c = login else {
            return .failure(WidgetError(message: tr("Nenalezen login Claude Code – ", "Claude Code login not found – ") + relogin))
        }
        // The desktop app passes its own token to its sessions and doesn't touch the Keychain item,
        // so the CLI login there can end (loginEnded, empty token) while Claude Code keeps working.
        guard let token = c["accessToken"] as? String, !token.isEmpty, c["loginEnded"] == nil else {
            return .failure(WidgetError(message: tr("Login Claude Code CLI skončil – ", "Claude Code CLI login ended – ") + relogin))
        }
        // refresh a little ahead of expiry, so the next 5-minute tick doesn't hit a dead token
        if let exp = c["expiresAt"] as? Double, exp > 0, exp / 1000 < Date().timeIntervalSince1970 + 300 {
            if exp / 1000 < Date().timeIntervalSince1970 {
                return .failure(WidgetError(message: tr("Token vypršel – ", "Token expired – ") + relogin, tokenStale: true))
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
                return .failure(WidgetError(message: tr("Token odmítnut (401) – ", "Token rejected (401) – ") + relogin, tokenStale: true))
            }
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let arr = json["limits"] as? [[String: Any]] else {
                return .failure(WidgetError(message: "API HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)"))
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
            return .failure(WidgetError(message: "Offline"))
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
    }

    nonisolated(unsafe) private static var files: [String: FileState] = [:]
    nonisolated(unsafe) private static var loaded = false
    private static let lock = NSLock()   // the timer and a manual refresh can scan at the same time

    /// The parsed state survives restarts, so a launch reads only what was logged since the widget last
    /// ran instead of the whole week. Same data as the logs (session ids, models, token counts), local only.
    private static let cacheURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ClaudeUsage/log-scan-cache.plist")
    private static let cacheFormat = 1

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
        for path in order {
            for e in files[path]?.entries ?? [] {
                if !e.key.isEmpty, !seen.insert(e.key).inserted { continue }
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
        text.enumerateLines { line, _ in
            guard line.contains("\"type\":\"assistant\""), line.contains("\"usage\""),
                  let d = line.data(using: .utf8),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let ts = o["timestamp"] as? String, let date = iso.date(from: ts),
                  let msg = o["message"] as? [String: Any], let u = msg["usage"] as? [String: Any] else { return }
            func n(_ k: String) -> Int { (u[k] as? NSNumber)?.intValue ?? 0 }
            let out = n("output_tokens")
            parsed.append(Entry(key: (o["requestId"] as? String ?? "") + (msg["id"] as? String ?? ""),
                                    date: date, session: o["sessionId"] as? String, model: msg["model"] as? String,
                                    total: n("input_tokens") + out + n("cache_creation_input_tokens") + n("cache_read_input_tokens"),
                                    output: out))
        }
        st.entries += parsed
    }
}

// MARK: - Formatting

func compact(_ n: Int) -> String {
    let d = Double(n)
    if d >= 1e9 { return String(format: "%.1fB", d / 1e9) }
    if d >= 1e6 { return String(format: "%.1fM", d / 1e6) }
    if d >= 1e3 { return String(format: "%.0fk", d / 1e3) }
    return "\(n)"
}

func resetText(_ d: Date?) -> String {
    guard let d else { return "" }
    let secs = Int(d.timeIntervalSinceNow)
    if secs <= 0 { return tr("reset teď", "resets now") }
    if secs < 86400 {
        let h = secs / 3600, m = (secs % 3600) / 60
        let left = h > 0 ? "\(h) h \(m) min" : "\(m) min"
        return tr("reset za ", "resets in ") + left
    }
    let f = DateFormatter(); f.locale = Locale(identifier: Lang.english ? "en_US" : "cs_CZ"); f.dateFormat = "EEE H:mm"
    return tr("reset ", "resets ") + f.string(from: d)
}

func capFirst(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

func duration(_ secs: TimeInterval) -> String {
    let t = Int(max(0, secs))
    if t < 60 { return "\(t) s" }
    if t < 3600 { return "\(t / 60) min" }
    if t < 86400 { return "\(t / 3600) h \((t % 3600) / 60) min" }
    return "\(t / 86400) d \((t % 86400) / 3600) h"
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

func windowLength(_ l: LimitItem) -> TimeInterval { l.kind == "session" ? 5 * 3600 : 7 * 86400 }

/// When the limit runs out at the current pace (.distantFuture = lasts until the reset, nil = not enough
/// data yet). Session: the average since the window started. Weekly limits: the pace of the last 24 h
/// from the stored history (once it covers 6 h), else the average since the week started.
func limitHit(_ item: LimitItem, now: Date = Date()) -> Date? {
    guard let reset = item.resetsAt, item.percent >= 1 else { return nil }
    let elapsed = now.timeIntervalSince(reset.addingTimeInterval(-windowLength(item)))
    var rate: Double?   // percent per second
    if item.kind != "session",
       let first = LimitHistory.window(item).first(where: { $0.t >= now.addingTimeInterval(-86400) }),
       now.timeIntervalSince(first.t) >= 6 * 3600 {
        rate = max(0, item.percent - first.p) / now.timeIntervalSince(first.t)
    }
    if rate == nil {
        guard elapsed > (item.kind == "session" ? 600 : 6 * 3600) else { return nil }
        rate = item.percent / elapsed
    }
    guard let r = rate, r > 0 else { return .distantFuture }
    let hitAt = now.addingTimeInterval((100 - item.percent) / r)
    return hitAt >= reset ? .distantFuture : hitAt
}

/// One line under a ring or bar: whether this limit lasts until its reset at the current pace.
/// (text, runs out before the reset)
func shortForecast(_ item: LimitItem) -> (String, Bool)? {
    guard let hit = limitHit(item) else { return nil }
    if hit == .distantFuture { return (tr("tímto tempem vystačí", "lasts at this pace"), false) }
    if item.kind == "session" { return (tr("dojde v ", "runs out at ") + hit.formatted(date: .omitted, time: .shortened), true) }
    let f = DateFormatter(); f.locale = Locale(identifier: Lang.english ? "en_US" : "cs_CZ"); f.dateFormat = "EEE H:mm"
    return (tr("dojde ", "runs out ") + f.string(from: hit), true)
}

func forecast(_ item: LimitItem) -> String? {
    guard let hit = limitHit(item) else { return nil }
    if hit == .distantFuture { return tr("Tímto tempem vystačíš do resetu", "At this pace you'll last until the reset") }
    if item.kind == "session" {
        return tr("Tímto tempem limit v ", "At this pace you'll hit the limit at ") + hit.formatted(date: .omitted, time: .shortened)
    }
    let f = DateFormatter(); f.locale = Locale(identifier: Lang.english ? "en_US" : "cs_CZ"); f.dateFormat = "EEE H:mm"
    let name = item.model.map { tr("týdenní limit \($0)", "the weekly \($0) limit") } ?? tr("týdenní limit", "the weekly limit")
    return tr("Tímto tempem dojde \(name) v ", "At this pace \(name) runs out on ") + f.string(from: hit)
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
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Shown when the last fetch failed: the numbers above are from `updated`, not now.
struct UpdateBanner: View {
    let release: UpdateCheck.Release
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(tr("Nová verze \(release.version)", "New version \(release.version)"), systemImage: "arrow.down.circle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Button(tr("Co je nového", "What's new")) { NSWorkspace.shared.open(release.url) }
                    .buttonStyle(.plain).font(.system(size: 10.5, weight: .medium)).foregroundStyle(usageColor(0))
            }
            Text(LocalizedStringKey(tr("Aktualizace: v repu `git pull && ./install.sh`, nebo řekni Claudovi „update the Claude usage widget“.",
                                       "To update: `git pull && ./install.sh` in the repo, or ask Claude to \"update the Claude usage widget\".")))
                .font(.system(size: 10)).opacity(0.7).fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct LoginItemRow: View {
    @ObservedObject var store: UsageStore
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(tr("Spouštět po přihlášení", "Open at login"),
                   isOn: Binding(get: { store.launchAtLogin }, set: { store.setLaunchAtLogin($0) }))
                .toggleStyle(.switch).controlSize(.mini).font(.system(size: 10.5))
            if store.loginNeedsApproval {
                Button(tr("Povol v Nastavení → Položky po přihlášení", "Allow it in Settings → Login Items")) {
                    SMAppService.openSystemSettingsLoginItems()
                }.buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(.orange)
            }
            if let e = store.loginError {
                Text(e).font(.system(size: 10)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct StaleBanner: View {
    let error: String
    let updated: Date?
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(updated.map { tr("Limity jsou z ", "Limits are from ") + $0.formatted(date: .abbreviated, time: .shortened) }
                    ?? tr("Limity nejsou aktuální", "Limits are out of date"),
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

struct Bar: View {
    let item: LimitItem
    var showForecast = true
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(item.label).font(.system(size: 11.5, weight: .medium))
                Spacer()
                // bars only speak up when the limit runs out early
                if showForecast, let (text, short) = shortForecast(item), short {
                    Label(text, systemImage: "exclamationmark.triangle.fill").labelStyle(TightLabel())
                        .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(usageColor(90))
                }
                Text("\(Int(item.percent)) %").font(.system(size: 11.5, weight: .semibold, design: .rounded))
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
                    Text(tr("Týden – průběh", "Week – progress")).font(.system(size: 10, weight: .medium)).opacity(0.6)
                    Spacer()
                    Text(tr("- - rovnoměrné tempo", "- - even pace")).font(.system(size: 9.5)).opacity(0.45)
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
                Text(a.description).font(.system(size: 11, weight: .medium)).lineLimit(1)
                Text([a.type, a.model].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 9.5)).opacity(0.5).lineLimit(1)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 1) {
                if let st = a.start {
                    Text(duration((a.running ? Date() : (a.end ?? st)).timeIntervalSince(st)))
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                }
                Text(tr("\(compact(a.tokens)) tok · \(a.toolCalls) nástr.", "\(compact(a.tokens)) tok · \(a.toolCalls) tools")).font(.system(size: 9.5)).opacity(0.5)
            }
        }
    }
}

struct ContextBar: View {
    let s: SessionInfo
    var color: Color {
        s.contextPercent >= 85 ? Color(red: 1, green: 0.38, blue: 0.35) :
        s.contextPercent >= 70 ? Color(red: 1, green: 0.72, blue: 0.3) : Color(red: 0.4, green: 0.75, blue: 1)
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
                .font(.system(size: 9.5, design: .rounded)).opacity(0.6)
            if s.cacheExpired {
                Image(systemName: "snowflake").font(.system(size: 8.5)).opacity(0.5)
                    .help(tr("Cache vypršela – další zpráva znovu načte celý kontext", "Cache expired – the next message re-reads the whole context"))
            }
        }
        .help(tr("Kontext \(Int(s.contextPercent)) %", "Context \(Int(s.contextPercent))%") + " · \(s.context.model) · cache TTL \(Int(s.context.cacheTTL / 60)) min")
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
                    Text(tr("MAC · PAMĚŤ", "MAC · MEMORY")).font(.system(size: 9.5, weight: .semibold)).kerning(0.8).opacity(0.55)
                    Circle().fill(pressureColor).frame(width: 7, height: 7)
                    Text(tr("tlak ", "pressure ") + m.pressureText).font(.system(size: 10.5)).foregroundStyle(pressureColor)
                    Spacer()
                    Text("\(gb(m.used)) / \(gb(m.total))").font(.system(size: 10.5, weight: .semibold, design: .rounded))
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

            HStack(spacing: 10) {
                legend(Color(red: 0.4, green: 0.7, blue: 1), tr("aplikace", "app"), m.app)
                legend(Color(red: 0.75, green: 0.55, blue: 1), tr("pevná", "wired"), m.wired)
                legend(Color(red: 1, green: 0.72, blue: 0.3), tr("komprese", "compressed"), m.compressed)
                Spacer(minLength: 0)
                Text("swap \(gb(m.swap))").font(.system(size: 9.5)).foregroundStyle(m.swap > 4_000_000_000 ? Color.orange : Color.primary.opacity(0.6))
            }

            if store.memOpen {
                MemSparkline(values: store.memHistory)
                VStack(spacing: 6) {
                    ForEach(m.apps.prefix(8)) { a in
                        HStack(spacing: 6) {
                            Text(a.id).font(.system(size: 11, weight: a.isClaudeCode ? .semibold : .regular)).lineLimit(1)
                                .foregroundStyle(a.isClaudeCode ? usageColor(0) : Color.primary)
                            if a.processes > 1 {
                                Text("\(a.processes)×").font(.system(size: 9.5)).opacity(0.45)
                            }
                            Spacer()
                            Text(gb(a.bytes)).font(.system(size: 11, weight: .medium, design: .rounded))
                        }
                    }
                }
                HStack {
                    Text(m.unreadable > 0 ? tr("\(m.unreadable) systémových procesů (root) nelze přečíst", "\(m.unreadable) system processes (root) can't be read") : "").font(.system(size: 9)).opacity(0.4)
                    Spacer()
                    Button(tr("Monitor aktivity", "Activity Monitor")) {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
                    }.buttonStyle(.plain).font(.system(size: 9.5)).foregroundStyle(usageColor(0))
                }
            }
            Toggle(tr("Widget paměti na ploše", "Memory widget on desktop"), isOn: $store.memDesktop)
                .toggleStyle(.switch).controlSize(.mini).font(.system(size: 10.5))
        }
    }

    func legend(_ c: Color, _ label: String, _ b: UInt64) -> some View {
        HStack(spacing: 3) {
            Circle().fill(c).frame(width: 5, height: 5)
            Text("\(label) \(gb(b))").font(.system(size: 9.5)).opacity(0.65)
        }
    }
}

struct MemoryWidget: View {
    @ObservedObject var store: UsageStore
    var body: some View {
        let m = store.mem
        let pc: Color = m.pressure >= 4 ? Color(red: 1, green: 0.38, blue: 0.35)
                      : m.pressure >= 2 ? Color(red: 1, green: 0.72, blue: 0.3) : Color(red: 0.35, green: 0.85, blue: 0.5)
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "memorychip").font(.system(size: 12, weight: .semibold)).foregroundStyle(pc)
                Text(tr("Paměť", "Memory")).font(.system(size: 13, weight: .bold))
                Spacer()
                Text(m.pressureText).font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(pc.opacity(0.25), in: Capsule()).foregroundStyle(pc)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(String(format: "%.1f", Double(m.used) / 1_073_741_824))
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                Text("/ \(Int((Double(m.total) / 1_073_741_824).rounded())) GB").font(.system(size: 12)).opacity(0.6)
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    Text(gb(m.swap)).font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(m.swap > 4_000_000_000 ? Color.orange : Color.white)
                    Text("swap").font(.system(size: 9.5)).opacity(0.6)
                }
            }
            MemSparkline(values: store.memHistory)
            VStack(spacing: 4) {
                ForEach(m.apps.prefix(4)) { a in
                    HStack {
                        Text(a.id).font(.system(size: 10.5)).lineLimit(1)
                            .foregroundStyle(a.isClaudeCode ? usageColor(0) : Color.white)
                        Spacer()
                        Text(gb(a.bytes)).font(.system(size: 10.5, weight: .medium, design: .rounded))
                    }
                }
            }.opacity(0.9)
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(width: 210)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(10)
        .contextMenu {
            Button(tr("Skrýt widget paměti", "Hide memory widget")) { store.memDesktop = false }
            Button(tr("Monitor aktivity", "Activity Monitor")) {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
            }
        }
    }
}

struct TipsSection: View {
    let tips: [Tip]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("DOPORUČENÍ", "TIPS")).font(.system(size: 9.5, weight: .semibold)).kerning(0.8).opacity(0.55)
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

    var statusText: String {
        switch s.status {
        case "busy": return tr("pracuje", "working")
        case "shell": return tr("běží příkaz", "running a command")
        case "idle": return tr("čeká · ", "waiting · ") + duration(Date().timeIntervalSince(s.updatedAt))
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
                            if s.kind == "bg" {
                                Text("BG").font(.system(size: 8, weight: .bold))
                                    .padding(.horizontal, 4).padding(.vertical, 1)
                                    .background(Color.primary.opacity(0.15), in: Capsule())
                            }
                        }
                        Text("\(s.folder) · \(statusText)").font(.system(size: 9.5)).opacity(0.55).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(duration(Date().timeIntervalSince(s.startedAt)) + (ram > 0 ? " · " + gb(ram) : ""))
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        Text(compact(tokens) + " tok" + (s.subagents.isEmpty ? "" : " · \(running > 0 ? "\(running)/" : "")\(s.subagents.count) ag."))
                            .font(.system(size: 9.5)).opacity(0.5)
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

            if open {
                VStack(alignment: .leading, spacing: 7) {
                    if s.subagents.isEmpty {
                        Text(tr("Žádní subagenti", "No subagents")).font(.system(size: 10.5)).opacity(0.5)
                    } else {
                        ForEach(s.subagents.prefix(8)) { SubagentRow(a: $0) }
                        if s.subagents.count > 8 {
                            Text(tr("+ \(s.subagents.count - 8) dalších", "+ \(s.subagents.count - 8) more")).font(.system(size: 9.5)).opacity(0.45)
                        }
                    }
                    HStack(spacing: 12) {
                        Button(tr("Otevřít složku", "Open folder")) { NSWorkspace.shared.open(URL(fileURLWithPath: s.cwd)) }
                        Text("PID \(s.pid)").opacity(0.45)
                    }
                    .font(.system(size: 9.5)).buttonStyle(.plain).foregroundStyle(usageColor(0))
                }
                .padding(.leading, 15)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

struct SessionsSection: View {
    @ObservedObject var store: UsageStore
    var open: Bool { store.sessionsOpen }
    var body: some View {
        let busy = store.sessions.filter { $0.status != "idle" }.count
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(.snappy) { store.sessionsOpen.toggle() } } label: {
                HStack {
                    Text("SESSIONS").font(.system(size: 9.5, weight: .semibold)).kerning(0.8).opacity(0.55)
                    Text(tr("\(store.sessions.count) otevřených · \(busy) aktivních", "\(store.sessions.count) open · \(busy) active")).font(.system(size: 10.5)).opacity(0.75)
                    if let top = store.sessions.map(\.contextPercent).max(), top >= 1 {
                        Text(tr("· max kontext \(Int(top)) %", "· max context \(Int(top))%")).font(.system(size: 10.5))
                            .foregroundStyle(top >= 85 ? Color.red : top >= 70 ? Color.orange : Color.primary.opacity(0.75))
                    }
                    Spacer()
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

struct CardBackground: ViewModifier {
    let popover: Bool
    func body(content: Content) -> some View {
        if popover {
            content   // the menu-bar popover already brings its own Liquid Glass
        } else {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 30, style: .continuous)).padding(12)
        }
    }
}

struct WidgetView: View {
    @ObservedObject var store: UsageStore
    var popover = false

    /// The popover never grows past the screen: taller content scrolls. The measured height lives
    /// in the store because @State needs the macro plugin (Xcode).
    var body: some View {
        if popover {
            let maxH = store.popoverMaxHeight
            ScrollView(.vertical) {
                panel.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    if abs(store.panelHeight - h) > 0.5 { store.panelHeight = h }
                }
            }
            .scrollIndicators(.automatic)
            .frame(width: 320, height: min(store.panelHeight, maxH))
        } else {
            panel
        }
    }

    @ViewBuilder var panel: some View {
        let rings = store.limits.filter { $0.id.hasSuffix("session") || $0.id.hasSuffix("weekly_all") }
        let bars = store.limits.filter { !rings.map(\.id).contains($0.id) }

        VStack(alignment: .leading, spacing: 16) {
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
                }.buttonStyle(.plain).opacity(0.6).help(tr("Obnovit", "Refresh"))
                Button { store.notificationsOn.toggle() } label: {
                    Image(systemName: store.notificationsOn ? "bell.fill" : "bell.slash").font(.system(size: 11, weight: .semibold))
                }.buttonStyle(.plain).opacity(0.6).help(store.notificationsOn ? tr("Notifikace zapnuté", "Notifications on") : tr("Notifikace vypnuté", "Notifications off"))
                Button { store.english.toggle() } label: {
                    Text(store.english ? "CZ" : "EN").font(.system(size: 9.5, weight: .bold))
                }.buttonStyle(.plain).opacity(0.6).help(tr("Switch to English", "Přepnout do češtiny"))
                if popover {
                    Button { NSApp.terminate(nil) } label: {
                        Image(systemName: "power").font(.system(size: 11, weight: .semibold))
                    }.buttonStyle(.plain).opacity(0.6).help(tr("Ukončit", "Quit"))
                }
            }

            if rings.isEmpty {
                Text(store.error ?? tr("Načítám…", "Loading…")).font(.system(size: 12)).opacity(0.7)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                HStack(spacing: 8) { ForEach(rings) { Ring(item: $0, showForecast: store.error == nil) } }.opacity(store.error == nil ? 1 : 0.4)
                if let e = store.error {
                    StaleBanner(error: e, updated: store.updated)
                } else if let week = rings.first(where: { $0.id.hasSuffix("weekly_all") }) {
                    WeekChart(item: week)
                }
            }

            if !bars.isEmpty {
                VStack(spacing: 10) { ForEach(bars) { Bar(item: $0, showForecast: store.error == nil) } }.opacity(store.error == nil ? 1 : 0.4)
            }

            Divider().overlay(Color.primary.opacity(0.2))

            VStack(alignment: .leading, spacing: 10) {
                Text(tr("CLAUDE CODE · DNES", "CLAUDE CODE · TODAY")).font(.system(size: 9.5, weight: .semibold)).kerning(0.8).opacity(0.55)
                HStack {
                    Stat(value: compact(store.local.todayTokens), label: tr("tokenů", "tokens"))
                    Stat(value: compact(store.local.todayOutput), label: "output")
                    Stat(value: "\(store.local.todayMessages)", label: tr("odpovědí", "replies"))
                    Stat(value: "\(store.local.todaySessions)", label: "sessions")
                }
                HStack(alignment: .bottom, spacing: 12) {
                    Sparkline(values: store.local.daily)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(compact(store.local.weekTokens)).font(.system(size: 13, weight: .semibold, design: .rounded))
                        Text(tr("7 dní", "7 days")).font(.system(size: 10)).opacity(0.6)
                    }
                }
            }

            if !store.tips.isEmpty {
                Divider().overlay(Color.primary.opacity(0.2))
                TipsSection(tips: store.tips)
            }
            Divider().overlay(Color.primary.opacity(0.2))
            SessionsSection(store: store)
            Divider().overlay(Color.primary.opacity(0.2))
            MemorySection(store: store)

            if let r = store.newRelease { UpdateBanner(release: r) }
            if popover { LoginItemRow(store: store) }

            HStack {
                Text(store.local.topModel).font(.system(size: 10))
                Spacer()
                if let e = store.error, !rings.isEmpty {
                    Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 10))
                } else if let u = store.updated {
                    Text(tr("aktualizováno ", "updated ") + u.formatted(date: .omitted, time: .shortened)).font(.system(size: 10))
                }
            }.opacity(0.5)
        }
        .foregroundStyle(popover ? Color.primary : .white)
        .padding(popover ? 18 : 20)
        .frame(width: 320)
        .modifier(CardBackground(popover: popover))
        .contextMenu {
            Button(tr("Obnovit", "Refresh")) { store.refresh() }
            Button(tr("Switch to English", "Přepnout do češtiny")) { store.english.toggle() }
            if popover {
                Button(store.hotKeyTaken ? tr("Zkratka ⌃⌥U je obsazená jinou aplikací", "Shortcut ⌃⌥U is taken by another app")
                       : store.hotKeyOn ? tr("Vypnout zkratku ⌃⌥U", "Turn off shortcut ⌃⌥U")
                       : tr("Zapnout zkratku ⌃⌥U", "Turn on shortcut ⌃⌥U")) {
                    store.hotKeyOn.toggle()
                }.disabled(store.hotKeyTaken)
                Button(store.launchAtLogin ? tr("Nespouštět po přihlášení", "Don't open at login")
                                           : tr("Spouštět po přihlášení", "Open at login")) {
                    store.setLaunchAtLogin(!store.launchAtLogin)
                }
            }
            Button(store.checkUpdates ? tr("Nekontrolovat aktualizace", "Don't check for updates")
                                      : tr("Kontrolovat aktualizace", "Check for updates")) { store.checkUpdates.toggle() }
            Divider()
            Text("Claude usage widget \(appVersion)")
            Button(tr("Ukončit widget", "Quit widget")) { NSApp.terminate(nil) }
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
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, me in
            Unmanaged<HotKey>.fromOpaque(me!).takeUnretainedValue().action()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        let id = EventHotKeyID(signature: OSType(0x434C5553), id: 1)   // 'CLUS'
        guard RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &ref) == noErr else {
            if let handler { RemoveEventHandler(handler) }
            return nil
        }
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
        get { UserDefaults.standard.string(forKey: "lastIconRect").map(NSRectFromString) }
        set { UserDefaults.standard.set(newValue.map(NSStringFromRect), forKey: "lastIconRect") }
    }
    // desktop memory card
    var memWindow: NSWindow?
    var memHost: NSHostingView<MemoryWidget>?
    var memBag: AnyCancellable?
    // desktop mode (--desktop)
    var window: NSWindow!
    var host: NSHostingView<WidgetView>!

    func applicationDidFinishLaunching(_ n: Notification) {
        if store.demo { store.loadDemo() }
        if CommandLine.arguments.contains("--desktop") { setUpDesktop() } else { setUpMenuBar() }
        if store.demo { return }
        watchdog.start()
        diag.notice("started \(appVersion, privacy: .public)")
        UsageStore.restoreLoginItem()
        store.setLaunchAtLoginState()
        Notifier.shared.setUp()
        memBag = store.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.syncMemoryWindow() }
        }
        syncMemoryWindow()
        store.start()
    }

    // MARK: menu bar

    func setUpMenuBar() {
        // The menu bar here is full and new items land behind the notch: ask for a slot near the clock
        // (position = points from the right edge). ⌘-dragging the icon later overrides this.
        let posKey = "NSStatusItem Preferred Position ClaudeUsage"
        if UserDefaults.standard.object(forKey: posKey) == nil { UserDefaults.standard.set(300, forKey: posKey) }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "ClaudeUsage"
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

    /// When the last close began. NSPopover reports isShown until its closing animation ends, while the
    /// panel is already gone from the screen.
    var closingSince: Date?

    func showOrHidePopover(fromKeyboard: Bool) {
        guard let button = statusItem.button else { return }
        let panelVisible = popover.contentViewController?.view.window?.isVisible ?? false
        diag.notice("panel \(fromKeyboard ? "shortcut" : "click", privacy: .public): shown=\(self.popover.isShown) visible=\(panelVisible)")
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
            popover.close()
        }
        do {
            store.refreshSessions()
            let rect: NSRect
            if fromKeyboard {
                rect = lastIconRect ?? fallbackIconRect(button)
            } else {
                rect = iconRect(button)
                lastIconRect = rect
            }
            let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) } ?? NSScreen.main
            // visibleFrame already excludes the menu bar; leave room for the popover arrow and a margin
            if let screen { store.popoverMaxHeight = screen.visibleFrame.height - 50 }
            let w = anchor ?? makeAnchor()
            w.setFrame(rect, display: false)
            w.orderFrontRegardless()
            popover.show(relativeTo: w.contentView!.bounds, of: w.contentView!, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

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
        // a close that ends after the panel was opened again must not pull the anchor from under it
        if !popover.isShown { anchor?.orderOut(nil) }
    }

    /// "✳ 6 %  ●2": session limit + number of sessions currently working.
    func updateStatusTitle() {
        guard let button = statusItem?.button else { return }
        let session = store.limits.first { $0.id.hasSuffix("session") }
        let busy = store.sessions.filter { $0.status != "idle" }.count
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        let title = NSMutableAttributedString()
        let stale = store.error != nil
        let pct = (session.map { "\(Int($0.percent))%" } ?? "–") + (stale ? "?" : "")
        var pctColor = NSColor.labelColor
        if stale { pctColor = .tertiaryLabelColor }
        else if let p = session?.percent, p >= 70 { pctColor = NSColor(usageColor(p)) }
        title.append(NSAttributedString(string: " " + pct, attributes: [.font: font, .foregroundColor: pctColor]))
        if store.mem.pressure >= 2 {
            title.append(NSAttributedString(string: " ▲", attributes: [.font: NSFont.systemFont(ofSize: 8),
                .foregroundColor: store.mem.pressure >= 4 ? NSColor.systemRed : NSColor.systemOrange, .baselineOffset: 1.5]))
        }
        if store.tips.contains(where: \.urgent) {
            title.append(NSAttributedString(string: " ⚠︎", attributes: [.font: font, .foregroundColor: NSColor.systemOrange]))
        }
        if busy > 0 {
            title.append(NSAttributedString(string: " ●", attributes: [.font: NSFont.systemFont(ofSize: 7),
                                                                     .foregroundColor: NSColor.systemGreen,
                                                                     .baselineOffset: 1.5]))
            title.append(NSAttributedString(string: "\(busy)", attributes: [.font: font]))
        }
        let img = NSImage(systemSymbolName: "sparkle", accessibilityDescription: "Claude")?
            .withSymbolConfiguration(.init(pointSize: 12.5, weight: .semibold))
        img?.isTemplate = true
        // every store change lands here; re-setting an equal title still re-lays out the status item
        if button.image == nil { button.image = img }
        button.imagePosition = .imageLeading
        if !button.attributedTitle.isEqual(to: title) { button.attributedTitle = title }
        if store.error != nil { button.toolTip = store.error } else { button.toolTip = "Claude usage" }
    }

    // MARK: desktop memory card

    func syncMemoryWindow() {
        guard store.memDesktop else { memWindow?.orderOut(nil); return }
        if memWindow == nil {
            let host = NSHostingView(rootView: MemoryWidget(store: store))
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 230, height: 260), styleMask: [.borderless], backing: .buffered, defer: false)
            w.contentView = host
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.isMovableByWindowBackground = true
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            w.setFrameAutosaveName("MemoryWidget")
            if !(w.setFrameUsingName("MemoryWidget") && w.frame.width > 10), let s = (NSScreen.screens.first { $0.localizedName.contains("Built-in") } ?? NSScreen.screens.first)?.visibleFrame {
                // under the system widgets (calendar/weather + photos) in the left column
                w.setFrame(NSRect(x: s.minX + 4, y: s.maxY - 370 - 260, width: 230, height: 260), display: false)
            }
            memWindow = w; memHost = host
        }
        guard let w = memWindow, let host = memHost else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        if size.width > 0, size.height > 0, size != w.frame.size {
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
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isMovableByWindowBackground = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.setFrameAutosaveName("ClaudeUsageWidget")
        let restored = window.setFrameUsingName("ClaudeUsageWidget") && window.frame.width > 10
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
        // --open-at-login on|off|status: the panel's Open at login switch, for scripts (install.sh)
        if let i = CommandLine.arguments.firstIndex(of: "--open-at-login") {
            let arg = CommandLine.arguments.dropFirst(i + 1).first ?? "status"
            do {
                if arg == "on" || arg == "off" { UserDefaults.standard.set(arg == "on", forKey: "openAtLogin") }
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
        if CommandLine.arguments.contains("--dump") {   // print what the widget sees, for debugging
            let scanStart = Date()
            let local = LocalScanner.scan()
            print(String(format: "log scan %.2f s", Date().timeIntervalSince(scanStart)))
            for x in SessionScanner.scan() {
                print("\(x.status)\t\(x.name)\t\(x.folder)\tup \(duration(Date().timeIntervalSince(x.startedAt)))\t\(compact(local.perSession[x.id] ?? 0)) tok\t\(x.subagents.count) agents\tctx \(compact(x.context.tokens))/\(compact(x.context.limit)) \(Int(x.contextPercent))% ttl \(Int(x.context.cacheTTL/60))m\(x.cacheExpired ? " EXPIRED" : "")")
                for a in x.subagents.prefix(3) {
                    print("    \(a.running ? "RUN" : "done")\t\(a.description)\t\(a.model)\t\(a.start.map { duration((a.end ?? $0).timeIntervalSince($0)) } ?? "-")\t\(compact(a.tokens)) tok\t\(a.toolCalls) tools")
                }
            }
            print("today \(compact(local.todayTokens)) tok, week \(compact(local.weekTokens))")
            let login: [SMAppService.Status: String] = [.enabled: "on", .notRegistered: "off", .requiresApproval: "needs approval in Settings", .notFound: "off (never registered)"]
            print("open at login: \(login[SMAppService.mainApp.status] ?? "?")")
            print("version \(appVersion)")
            print("shortcut ⌃⌥U: " + (HotKey(keyCode: kVK_ANSI_U, modifiers: controlKey | optionKey) {} != nil ? "registers" : "can't be registered (another app holds it)"))
            let m = MemScanner.scan()
            print("mem used \(gb(m.used))/\(gb(m.total)) app \(gb(m.app)) wired \(gb(m.wired)) compr \(gb(m.compressed)) swap \(gb(m.swap)) pressure \(m.pressure) unreadable \(m.unreadable)")
            for a in m.apps.prefix(10) { print("  \(gb(a.bytes))\t\(a.processes)x\t\(a.id)") }
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                switch await RemoteUsage.fetch() {
                case .success(let r): for l in r.limits { print("limit \(l.kind)\t\(l.model ?? "-")\t\(Int(l.percent))%\t\(forecast(l) ?? "no forecast yet")\t\(LimitHistory.window(l).count) samples") }
                case .failure(let e): print("limits ERROR: \(e.message)")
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
