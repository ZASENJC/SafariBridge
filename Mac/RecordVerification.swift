import CloudKit
import Foundation

// Read only the system fields already cached by Safari. CKRecord(coder:) does
// not access a container or issue a CloudKit request. Never decode Safari's
// private object classes, log record names, or persist the actual change tags.
struct RecordVerification: Codable {
    var bookmarks = 0
    var folders = 0
    var firstFavorite = false
    var firstFavoriteModified: Int?
    var distinctRecords = 0
    var firstModified: Int?
    var lastModified: Int?
    var sinceBatchStarted: Int?
    var firstFavoriteSinceBatch: Bool?
    var missingByTopLevelFolder: [Int: Int] = [:]

    private static func plist(_ bytes: Data) -> Plist? {
        guard bytes.starts(with: "bplist".utf8) else { return nil }
        return try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? Plist
    }

    static func serverDate(_ item: Plist) -> (String, Int)? {
        guard let (id, date, _) = serverVersion(item) else { return nil }
        return (id, date)
    }

    static func serverVersion(_ item: Plist) -> (String, Int, String)? {
        guard let id = ServerCoverage.serverID(item),
            let data = ServerCoverage.syncData(item), data.count <= 1_048_576,
            let archive = plist(data), archive["$archiver"] as? String == "NSKeyedArchiver",
            let objects = archive["$objects"] as? [Any],
            objects.contains(where: { ($0 as? Plist)?["EncodedCKRecordSystemFields"] != nil })
        else { return nil }
        for obj in objects {
            guard let bytes = (obj as? Plist)?["NS.data"] as? Data,
                let fields = plist(bytes), let top = fields["$top"] as? Plist,
                top["KnownToServer"] as? Bool == true, top["RecordID"] != nil,
                top["ETag"] != nil, top["RecordMtime"] != nil,
                let decoder = try? NSKeyedUnarchiver(forReadingFrom: bytes)
            else { continue }
            decoder.requiresSecureCoding = true
            decoder.decodingFailurePolicy = .setErrorAndReturn
            defer { decoder.finishDecoding() }
            guard let record = CKRecord(coder: decoder), decoder.error == nil,
                record.recordID.recordName == id, let version = record.recordChangeTag, !version.isEmpty,
                let date = record.modificationDate?.timeIntervalSince1970,
                let epoch = Int(exactly: date.rounded(.down)), epoch > 0
            else { continue }
            return (id, epoch, version)
        }
        return nil
    }

    init(_ document: SafariDocument, since: Int?) throws {
        var records = Set<String>()
        var recent = 0
        for (i, root) in (document.bar + document.other + document.mobile).enumerated() {
            var isFirst = i == 0 && !document.bar.isEmpty
            try ServerCoverage.walk([root]) { item in
                defer { isFirst = false }
                guard let (id, epoch) = Self.serverDate(item), records.insert(id).inserted else {
                    missingByTopLevelFolder[i, default: 0] += 1
                    return
                }
                if isFirst {
                    firstFavorite = true
                    firstFavoriteModified = epoch
                }
                if let since, epoch >= since {
                    recent += 1
                    if isFirst { firstFavoriteSinceBatch = true }
                }
                if item["URLString"] != nil {
                    bookmarks += 1
                } else {
                    folders += 1
                }
                firstModified = min(firstModified ?? epoch, epoch)
                lastModified = max(lastModified ?? epoch, epoch)
            }
        }
        distinctRecords = records.count
        if since != nil {
            sinceBatchStarted = recent
            firstFavoriteSinceBatch = firstFavoriteSinceBatch ?? false
        }
    }
}
