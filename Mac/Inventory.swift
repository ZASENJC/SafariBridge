import Foundation

struct Report: Codable {
    var message: String
    var phase = "waiting"
    var updated = Int(Date().timeIntervalSince1970)
    var profile = ""
    var counts = [String: Int]()
    var fields = [String: [String]]()
    var extensionConnected = false
    var direction: SyncDirection?
    var incrementalStart: Bool?
    var mode: SyncDirection { direction ?? .both }
}
