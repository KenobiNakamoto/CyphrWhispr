import Foundation
import os.lock

/// Single-producer / single-consumer ring buffer of Float32 samples.
/// Producer is the audio engine tap thread; consumer is the transcription task.
final class AudioRingBuffer: @unchecked Sendable {
    private let capacity: Int
    private var storage: UnsafeMutablePointer<Float>
    private var head: Int = 0
    private var tail: Int = 0
    private var storedCount: Int = 0
    private var lock = os_unfair_lock()

    init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
        self.storage = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
        self.storage.initialize(repeating: 0, count: capacity)
    }

    deinit {
        storage.deinitialize(count: capacity)
        storage.deallocate()
    }

    func write(_ samples: UnsafePointer<Float>, count: Int) {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }

        guard count > 0 else { return }
        // Retain the newest capacity samples, including on oversized writes.
        // Explicit occupancy distinguishes a full buffer from an empty one.
        let retainedCount = min(count, capacity)
        let source = samples + (count - retainedCount)
        let overflow = max(0, storedCount + retainedCount - capacity)
        tail = (tail + overflow) % capacity
        let firstCount = min(retainedCount, capacity - head)
        (storage + head).update(from: source, count: firstCount)
        if firstCount < retainedCount {
            storage.update(from: source + firstCount, count: retainedCount - firstCount)
        }
        head = (head + retainedCount) % capacity
        storedCount = min(capacity, storedCount + retainedCount)
    }

    func readAll() -> [Float] {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }

        let firstCount = min(storedCount, capacity - tail)
        var out = Array(UnsafeBufferPointer(start: storage + tail, count: firstCount))
        if firstCount < storedCount {
            out.append(contentsOf: UnsafeBufferPointer(start: storage, count: storedCount - firstCount))
        }
        tail = head
        storedCount = 0
        return out
    }

    func reset() {
        os_unfair_lock_lock(&lock)
        head = 0
        tail = 0
        storedCount = 0
        os_unfair_lock_unlock(&lock)
    }
}
