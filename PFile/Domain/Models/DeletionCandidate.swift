import Foundation
import SwiftData

@Model
final class DeletionCandidate {
    @Attribute(.unique) var id: UUID
    var connectionId: UUID
    var path: String
    var name: String
    var fileSize: Int64?
    var addedAt: Date

    init(
        id: UUID = UUID(),
        connectionId: UUID,
        path: String,
        name: String,
        fileSize: Int64? = nil,
        addedAt: Date = Date()
    ) {
        self.id = id
        self.connectionId = connectionId
        self.path = path
        self.name = name
        self.fileSize = fileSize
        self.addedAt = addedAt
    }
}
