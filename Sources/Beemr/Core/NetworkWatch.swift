import Foundation
import Network

/// Tracks whether the Mac is online and whether the link is a hotspot or
/// Low Data Mode, so uploads pause cleanly on a dropped connection at an event
/// and pick up again by themselves.
final class NetworkWatch: @unchecked Sendable {
    static let shared = NetworkWatch()

    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var isOnline = true
    private(set) var isExpensive = false
    private(set) var isConstrained = false
    private var observers: [@Sendable () -> Void] = []

    /// Called on the main queue whenever connectivity changes.
    func observe(_ callback: @escaping @Sendable () -> Void) {
        lock.lock(); observers.append(callback); lock.unlock()
    }

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.lock()
            self.isOnline = path.status == .satisfied
            self.isExpensive = path.isExpensive
            self.isConstrained = path.isConstrained
            var ready: [CheckedContinuation<Void, Never>] = []
            if self.isOnline { ready = self.waiters; self.waiters = [] }
            let callbacks = self.observers
            self.lock.unlock()
            ready.forEach { $0.resume() }
            DispatchQueue.main.async { callbacks.forEach { $0() } }
        }
        monitor.start(queue: DispatchQueue(label: "beemr.network"))
    }

    func waitUntilOnline() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            if isOnline {
                lock.unlock()
                cont.resume()
            } else {
                waiters.append(cont)
                lock.unlock()
            }
        }
    }
}

/// Counts "slow down" answers from the server. The concurrency controller
/// reads this to back off.
final class ThrottleCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func record() { lock.lock(); count += 1; lock.unlock() }

    /// Returns events since the last call and resets.
    func drain() -> Int { lock.lock(); defer { count = 0; lock.unlock() }; return count }
}
