import Foundation
import SwiftData

@Model
final class DeletionCandidate {
    @Attribute(.unique) var id: UUID
    var connectionId: UUID
    // 既存の候補は空の接続先で移行し、照合で削除対象から外す。
    var locationKey: String = ""
    var path: String
    var name: String
    var fileSize: Int64?
    var fileId: UInt64?
    var addedAt: Date

    init(
        id: UUID = UUID(),
        connectionId: UUID,
        locationKey: String,
        path: String,
        name: String,
        fileSize: Int64? = nil,
        fileId: UInt64? = nil,
        addedAt: Date = Date()
    ) {
        self.id = id
        self.connectionId = connectionId
        self.locationKey = locationKey
        self.path = path
        self.name = name
        self.fileSize = fileSize
        self.fileId = fileId
        self.addedAt = addedAt
    }
}
