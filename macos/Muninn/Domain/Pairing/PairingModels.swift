import Foundation

struct PairRecord: Codable, Equatable {
    let secret: String
    let model: String
}

protocol PairStore {
    func load() throws -> PairRecord?
    func save(_ record: PairRecord) throws
    func revoke() throws
}

/// This flag contains no credential. It prevents an interrupted deletion from restoring trust.
protocol PruneGuard: AnyObject {
    var pending: Bool { get }
    func setPending(_ value: Bool) throws
}

final class MemoryPruneGuard: PruneGuard {
    private(set) var pending = false
    func setPending(_ value: Bool) throws { pending = value }
}

struct PairPrompt: Identifiable {
    let id = UUID()
    let central: UUID
    let model: String
}
