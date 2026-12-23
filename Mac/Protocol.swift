import Foundation

// Missing direction is the original (1.2) two-way policy. Unknown values
// fail decoding in both the engine and the independent native host.
enum SyncDirection: String, Codable, CaseIterable {
    case toSafari, both, toChrome
    var writesSafari: Bool { self != .toChrome }
    var writesChrome: Bool { self != .toSafari }
    var title: String {
        switch self {
        case .toSafari: return "Chrome → Safari"
        case .both: return "双向同步"
        case .toChrome: return "Safari → Chrome"
        }
    }
    func permits(source: String) -> Bool {
        (source == "chrome" && writesSafari) || (source == "safari" && writesChrome)
    }
}
private struct HostPolicy: Decodable {
    let direction: SyncDirection?
    let instance: String?
}

struct Hello: Codable {
    let instance: String
    let digest: String
    var failure: String?
    var uiVersion: Int?
}
struct Sent: Codable {
    let key: String
    let time: Double  // Unix milliseconds from Chrome
}
struct Receipt: Codable {
    let id: String
    let instance: String
    let digest: String
    let sent: [Sent]
    var failure: String?
}
struct Packet: Codable {
    let hello: Hello
    let receipt: Receipt?
    var showDashboard: Bool?
    var settingsOpened: String?
}
struct OutVisit: Codable {
    let key: String
    let url: String
}
struct Command: Codable {
    let id: String
    let instance: String
    let expected: String
    let target: String?
    let tree: Tree?
    let items: [OutVisit]
}
struct Response: Codable {
    var active = false
    var command: Command?
    var status: PopupStatus?
    var settingsID: String?
}
// Fixed controls only. Neither side accepts arbitrary URLs, commands or filenames.
struct SettingsRequest: Codable {
    let instance: String
    let id: String
}
struct PopupStatus: Codable {
    let phase: String
    let direction: SyncDirection?
    let bookmarks: Int?
    let queued: Int?
    init(_ report: Report) {
        phase = report.phase
        direction = report.direction
        bookmarks = report.counts["bookmarks"]
        queued = report.counts["queued"]
    }
}
extension Paths {
    var online: URL { channel.appendingPathComponent("online") }
    var hello: URL { channel.appendingPathComponent("hello.json") }
    var receipt: URL { channel.appendingPathComponent("receipt.json") }
    var out: URL { channel.appendingPathComponent("out.json") }
    var showDashboard: URL { channel.appendingPathComponent("show-dashboard") }
    var openSettings: URL { channel.appendingPathComponent("open-settings.json") }
    var openedSettings: URL { channel.appendingPathComponent("opened-settings.json") }
}
func fresh(_ url: URL, _ seconds: TimeInterval = 10) -> Bool {
    guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    else { return false }
    return abs(date.timeIntervalSinceNow) < seconds
}
func touch(_ url: URL) throws {
    if exists(url) {
        try regular(url)
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    } else {
        try writeData(Data(), to: url)
    }
}
func hostResponse(_ p: Paths, _ packet: Packet) throws -> Response {
    let h = packet.hello
    guard UUID(uuidString: h.instance) != nil, h.digest.count == 64, h.digest.allSatisfy({ $0.isHexDigit })
    else { throw Problem("无效的扩展握手") }
    try privateDir(p.channel)
    if (try? read(Hello.self, p.hello).instance) != h.instance, fresh(p.hello, 6) {
        throw Problem("同时运行了多个 Chrome 扩展实例")
    }
    if let previous = try? read(Hello.self, p.hello), previous.digest == h.digest,
        previous.instance == h.instance, previous.uiVersion == h.uiVersion
    {
        try touch(p.hello)
    } else {
        try save(h, p.hello)
    }
    if let ack = packet.receipt, let cmd = try? read(Command.self, p.out), ack.id == cmd.id,
        ack.instance == cmd.instance, ack.instance == h.instance, ack.sent.count <= cmd.items.count
    {
        try save(ack, p.receipt)
    }
    var response = Response()
    let policy = try? read(HostPolicy.self, p.state)
    if h.uiVersion == 1 {
        let allowed = policy?.instance == h.instance || (!exists(p.initialDone) && !exists(p.state))
        if packet.showDashboard == true && allowed { try touch(p.showDashboard) }
        if let opened = packet.settingsOpened, UUID(uuidString: opened) != nil, allowed {
            try save(SettingsRequest(instance: h.instance, id: opened), p.openedSettings)
        }
        if fresh(p.openSettings, 6), let action = try? read(SettingsRequest.self, p.openSettings),
            action.instance == h.instance, UUID(uuidString: action.id) != nil, allowed
        {
            try fm.removeItem(at: p.openSettings)
            response.settingsID = action.id
        }
        if allowed, fresh(p.status, 85), let report = try? read(Report.self, p.status) {
            response.status = PopupStatus(report)
        }
    }
    guard let policy, policy.instance == h.instance, fresh(p.online, 7), !exists(p.paused), !exists(p.journal),
        exists(p.initialDone), exists(p.state)
    else { return response }
    response.active = true
    if let cmd = try? read(Command.self, p.out), cmd.instance == h.instance, !exists(p.receipt),
        (policy.direction ?? .both).writesChrome,
        fresh(p.out, 9),
        cmd.tree == nil || !exists(p.nativePlan)
    {
        response.command = cmd
    }
    return response
}
