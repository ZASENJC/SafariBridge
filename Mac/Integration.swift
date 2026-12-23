import Foundation

struct NativeManifest: Codable, Equatable {
    let name: String
    let description: String
    let path: String
    let type: String
    let allowedOrigins: [String]
    enum CodingKeys: String, CodingKey {
        case name, description, path, type
        case allowedOrigins = "allowed_origins"
    }
}
func registerHost(_ paths: Paths, executable: URL) throws {
    let directory = paths.chrome.appendingPathComponent("NativeMessagingHosts")
    let url = directory.appendingPathComponent(hostName + ".json")
    let manifest = NativeManifest(
        name: hostName, description: "SafariBridge", path: executable.path, type: "stdio",
        allowedOrigins: ["chrome-extension://" + extensionID + "/"])
    guard fm.isExecutableFile(atPath: executable.path) else { throw Problem("缺少本机通信组件") }
    try fm.createDirectory(
        at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    if exists(url) {
        try regular(url)
        let prior = try read(NativeManifest.self, url)
        guard prior.name == hostName && prior.allowedOrigins == manifest.allowedOrigins else {
            throw Problem("存在同名的其他本机服务，已保留原配置")
        }
        if prior == manifest { return }
    }
    try save(manifest, url)
}
