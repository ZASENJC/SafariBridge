import Darwin
// The extension can only poll a fixed local outbox. The host never opens a browser file.
import Foundation

umask(0o077)
guard CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "chrome-extension://" + extensionID + "/"
else { exit(64) }
#if ISOLATED_TEST
    let testRoot = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    guard testRoot.lastPathComponent.hasPrefix("SafariBridge-E2E-") else { exit(64) }
    let paths = Paths(testRoot.appendingPathComponent("Library"))
#else
    let paths = Paths()
#endif
func take(_ count: Int) throws -> Data {
    var data = Data()
    while data.count < count {
        guard let part = try FileHandle.standardInput.read(upToCount: count - data.count), !part.isEmpty else {
            throw Problem("EOF")
        }
        data.append(part)
    }
    return data
}
while true {
    do {
        let bytes = try take(4)
        let n = bytes.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self).littleEndian) }
        guard n > 0, n <= 65_536 else { exit(65) }
        let packet = try JSONDecoder().decode(Packet.self, from: take(n))
        let payload = try JSONEncoder().encode(hostResponse(paths, packet))
        guard payload.count <= 1_040_000 else { exit(65) }
        var length = UInt32(payload.count).littleEndian
        try FileHandle.standardOutput.write(contentsOf: Data(bytes: &length, count: 4) + payload)
    } catch { exit(0) }
}
