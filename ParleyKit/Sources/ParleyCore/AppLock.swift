/// Whether the app is locked. It starts locked, and only a check begun since it was last locked
/// can open it.
public struct AppLock: Sendable, Equatable {
    /// One check of who is holding the device.
    public struct Attempt: Sendable, Equatable {
        fileprivate let round: Int
    }

    public private(set) var isLocked = true
    private var round = 0

    public init() {}

    public func begin() -> Attempt { Attempt(round: round) }

    public mutating func finish(_ attempt: Attempt, succeeded: Bool) {
        if succeeded, attempt.round == round { isLocked = false }
    }

    public mutating func lock() {
        isLocked = true
        round += 1
    }
}
