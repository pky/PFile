import Foundation

enum DeletionCandidateLocation {
    static func key(host: String?, port: Int?, shareName: String) -> String? {
        guard let host, !host.isEmpty else { return nil }
        let normalizedShare = shareName.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        return "\(host.lowercased())|\(port ?? 445)|\(normalizedShare)"
    }

    static func key(for connection: RemoteConnection, clientManager: SMBClientManager) -> String? {
        guard let credential = try? clientManager.loadCredential(for: connection) else { return nil }
        return key(host: connection.host, port: connection.port, shareName: credential.shareName)
    }
}
