import Foundation

@MainActor
protocol DeletionCandidateRepository {
    /// 指定した接続の候補を追加日時の昇順で返す。
    func fetch(connectionId: UUID) async throws -> [DeletionCandidate]
    func contains(connectionId: UUID, path: String) async throws -> Bool
    /// 同じ接続とパスの候補があれば何もしない。
    func add(connectionId: UUID, locationKey: String, item: DirectoryItem) async throws
    /// 指定した接続とパスの候補がなければ何もしない。
    func remove(connectionId: UUID, path: String) async throws
}
