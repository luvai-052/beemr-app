import Foundation

/// Finds the number of parallel uploads that fills the connection, like TCP
/// congestion control: add one at a time while throughput keeps rising, step
/// back when it stops helping, and halve when Google says "slow down". This
/// matters because the best number differs a lot between home fibre, hotel
/// Wi-Fi and a phone hotspot at an event.
struct AdaptiveConcurrency {
    private(set) var limit: Int
    let minLimit = 2
    var maxLimit: Int
    private var lastThroughput: Double = 0
    private var lastWasIncrease = false
    private var hold = 0

    init(start: Int = 4, max: Int = 10) {
        limit = start
        maxLimit = max
    }

    /// Call every ~15 seconds with the average bytes/second over that window.
    mutating func evaluate(throughput: Double, throttleEvents: Int) {
        defer { lastThroughput = throughput }
        if throttleEvents > 0 {
            limit = Swift.max(minLimit, limit / 2)
            lastWasIncrease = false
            hold = 3
            return
        }
        if limit > maxLimit { limit = maxLimit }
        if hold > 0 { hold -= 1; return }
        if lastWasIncrease, throughput < lastThroughput * 1.05 {
            // The extra upload didn't buy anything. Step back and stay a while.
            limit = Swift.max(minLimit, limit - 1)
            lastWasIncrease = false
            hold = 4
        } else if limit < maxLimit {
            limit += 1
            lastWasIncrease = true
        }
    }

    /// Chunk size that keeps each request around 4 seconds long: big enough
    /// that per-request overhead is small, small enough that a retry is cheap
    /// and memory stays bounded.
    static func chunkSize(throughput: Double, lanes: Int) -> Int {
        let mb = 1024 * 1024
        let perLane = throughput / Double(Swift.max(1, lanes))
        let target = Int(perLane * 4)
        let clamped = Swift.min(Swift.max(target, 16 * mb), 128 * mb)
        let quantum = 256 * 1024
        return (clamped / quantum) * quantum
    }
}
