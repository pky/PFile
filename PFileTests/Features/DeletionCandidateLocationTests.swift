@testable import PFile
import Testing

struct DeletionCandidateLocationTests {

    @Test("ホストが未設定または空なら接続先キーを作れない")
    func key_missingHost_returnsNil() {
        #expect(DeletionCandidateLocation.key(host: nil, port: 445, shareName: "share") == nil)
        #expect(DeletionCandidateLocation.key(host: "", port: 445, shareName: "share") == nil)
    }

    @Test("ホストと共有名の大文字・小文字および共有名の前後のスラッシュを同一視する")
    func key_hostAndShareNormalizesCaseAndSlashes() {
        let normalized = DeletionCandidateLocation.key(host: "NAS.Example.Local", port: 445, shareName: "//ShArE//")
        let canonical = DeletionCandidateLocation.key(host: "nas.example.local", port: 445, shareName: "share")

        #expect(normalized == canonical)
        #expect(canonical == "nas.example.local|445|share")
    }

    @Test("ポート未指定は445と同じ接続先キーになる")
    func key_unspecifiedPort_matchesPort445() {
        let implicit = DeletionCandidateLocation.key(host: "nas.example.local", port: nil, shareName: "share")
        let explicit = DeletionCandidateLocation.key(host: "nas.example.local", port: 445, shareName: "share")

        #expect(implicit == explicit)
        #expect(explicit == "nas.example.local|445|share")
    }

    @Test("空の共有名とルートを表すスラッシュは同じ接続先キーになる")
    func key_emptyAndRootShare_match() {
        let empty = DeletionCandidateLocation.key(host: "nas.example.local", port: 445, shareName: "")
        let root = DeletionCandidateLocation.key(host: "nas.example.local", port: 445, shareName: "/")

        #expect(empty == root)
        #expect(empty == "nas.example.local|445|")
    }

    @Test("ホスト、ポート、共有名のどれか一つが違えば接続先キーも変わる")
    func key_changedHostPortOrShare_differs() throws {
        let original = try #require(DeletionCandidateLocation.key(host: "nas.example.local", port: 445, shareName: "share"))
        let otherHost = try #require(DeletionCandidateLocation.key(host: "other.example.local", port: 445, shareName: "share"))
        let otherPort = try #require(DeletionCandidateLocation.key(host: "nas.example.local", port: 1445, shareName: "share"))
        let otherShare = try #require(DeletionCandidateLocation.key(host: "nas.example.local", port: 445, shareName: "other-share"))

        #expect(original != otherHost)
        #expect(original != otherPort)
        #expect(original != otherShare)
    }
}
