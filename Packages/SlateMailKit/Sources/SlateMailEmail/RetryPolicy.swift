import Foundation

/// Waits between retries. Injected so tests run instantly and can observe the delays.
public protocol Sleeper: Sendable {
    func sleep(seconds: TimeInterval) async throws
}

public struct TaskSleeper: Sleeper {
    public init() {}

    public func sleep(seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }
}

/// What one attempt of a retried operation produced.
public enum RetryOutcome<Value: Sendable>: Sendable {
    case success(Value)
    /// Retry after a backoff delay. `after` is a server-provided minimum (e.g. `Retry-After`).
    case retry(after: TimeInterval?, error: MailProviderError)
}

/// Exponential backoff with jitter, for HTTP 429 and 5xx responses and transient network errors.
///
/// Delay for attempt *n* (1-based) is `min(maxDelay, baseDelay · 2^(n-1))`, of which the upper half is randomised
/// ("equal jitter"): clients that failed together don't retry together, but the delay still grows.
public struct RetryPolicy: Sendable {
    public var maxAttempts: Int
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval
    /// Upper bound applied to server-provided `Retry-After` values.
    public var maxServerDelay: TimeInterval
    /// Returns a value in `0...1`. Injected for deterministic tests.
    public var random: @Sendable () -> Double

    public init(maxAttempts: Int = 5, baseDelay: TimeInterval = 1, maxDelay: TimeInterval = 32,
                maxServerDelay: TimeInterval = 120, random: @escaping @Sendable () -> Double = { Double.random(in: 0...1) }) {
        self.maxAttempts = max(1, maxAttempts)
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.maxServerDelay = maxServerDelay
        self.random = random
    }

    public static let `default` = RetryPolicy()

    /// The wait before retrying after failed attempt `attempt` (1-based).
    public func delay(afterAttempt attempt: Int, serverDelay: TimeInterval? = nil) -> TimeInterval {
        let exponential = min(maxDelay, baseDelay * pow(2, Double(max(0, attempt - 1))))
        let jittered = exponential / 2 + (exponential / 2) * min(1, max(0, random()))
        if let serverDelay {
            return max(jittered, min(serverDelay, maxServerDelay))
        }
        return jittered
    }

    /// Runs `attempt` until it succeeds, throws, or `maxAttempts` is reached.
    public func execute<Value: Sendable>(
        sleeper: any Sleeper,
        _ attempt: (_ attemptNumber: Int) async throws(MailProviderError) -> RetryOutcome<Value>
    ) async throws(MailProviderError) -> Value {
        var attemptNumber = 1
        while true {
            switch try await attempt(attemptNumber) {
            case .success(let value):
                return value
            case .retry(let serverDelay, let error):
                guard attemptNumber < maxAttempts else { throw error }
                do {
                    try await sleeper.sleep(seconds: delay(afterAttempt: attemptNumber, serverDelay: serverDelay))
                } catch {
                    throw .cancelled
                }
                attemptNumber += 1
            }
        }
    }
}
