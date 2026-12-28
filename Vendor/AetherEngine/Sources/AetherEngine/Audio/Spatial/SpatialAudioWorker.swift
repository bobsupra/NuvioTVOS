#if TrueHDObjectAudio || DTSXObjectAudio
import Foundation
import Darwin
import AetherLibavcodec

/// One pump's bounded, ordered queue for the expensive spatial decode/render/feed step.
/// The pump owns result consumption and muxing; this thread only calls the supplied feed closure.
final class SpatialAudioWorker: @unchecked Sendable {
    struct Result {
        fileprivate let id: UInt64
        let sourcePacketNumber: Int
        let packets: [UnsafeMutablePointer<AVPacket>]
        let error: Error?
        fileprivate let outputBytes: Int
    }

    typealias Feed = @Sendable (UnsafePointer<AVPacket>) throws -> [UnsafeMutablePointer<AVPacket>]

    enum Submission: Equatable {
        case submitted
        case full
        case closed
    }

    private struct Job {
        let id: UInt64
        let sourcePacketNumber: Int
        let packet: UnsafeMutablePointer<AVPacket>
        let inputBytes: Int
    }

    private let condition = NSCondition()
    private let feed: Feed
    private let maximumOutstandingPackets: Int
    private let maximumResidentBytes: Int
    private var thread: Thread?
    private var desiredQoS: qos_class_t = QOS_CLASS_USER_INITIATED
    private var queued: [Job] = []
    private var results: [Result] = []
    private var deliveredBytes: [UInt64: Int] = [:]
    private var outstandingPackets = 0
    private var residentBytes = 0
    private var residentOutputBytes = 0
    private var inFlight: Job?
    private var nextID: UInt64 = 0
    private var accepting = true
    private var cancelled = false
    private var exited = false

    init(
        name: String = "AetherEngine.SpatialAudioWorker",
        maximumOutstandingPackets: Int = 32,
        maximumResidentBytes: Int = 16 << 20,
        feed: @escaping Feed
    ) {
        self.maximumOutstandingPackets = max(1, maximumOutstandingPackets)
        self.maximumResidentBytes = max(1, maximumResidentBytes)
        self.feed = feed
        let thread = Thread { [weak self] in self?.run() }
        thread.name = name
        thread.stackSize = 1 << 20
        thread.qualityOfService = .userInitiated
        self.thread = thread
        thread.start()
    }

    /// Transfers ownership only on success. A full result lets the pump consume one result and retry;
    /// the pump never waits here because it is also the only result consumer.
    func submit(_ packet: inout UnsafeMutablePointer<AVPacket>?, sourcePacketNumber: Int) -> Submission {
        guard let owned = packet else { return .closed }
        let bytes = max(0, Int(owned.pointee.size))
        condition.lock()
        guard accepting, !cancelled else {
            condition.unlock()
            return .closed
        }
        if outstandingPackets >= maximumOutstandingPackets ||
            (outstandingPackets > 0 && residentBytes + bytes > maximumResidentBytes) {
            condition.unlock()
            return .full
        }
        let id = nextID
        nextID &+= 1
        queued.append(Job(id: id, sourcePacketNumber: sourcePacketNumber, packet: owned, inputBytes: bytes))
        outstandingPackets += 1
        residentBytes += bytes
        packet = nil
        condition.broadcast()
        condition.unlock()
        return .submitted
    }

    /// Returns completed feeds in source order. A returned result continues to occupy its capacity
    /// until `complete(_:)` runs after the pump has muxed or discarded its packets.
    func takeResult(waitUntilAvailable: Bool) -> Result? {
        condition.lock()
        while waitUntilAvailable && results.isEmpty && outstandingPackets > 0 && !cancelled {
            condition.wait()
        }
        guard !results.isEmpty else {
            condition.unlock()
            return nil
        }
        let result = results.removeFirst()
        deliveredBytes[result.id] = result.outputBytes
        condition.unlock()
        return result
    }

    func complete(_ result: Result) {
        condition.lock()
        if let bytes = deliveredBytes.removeValue(forKey: result.id) {
            residentBytes = max(0, residentBytes - bytes)
            residentOutputBytes = max(0, residentOutputBytes - bytes)
            outstandingPackets = max(0, outstandingPackets - 1)
            condition.broadcast()
        }
        condition.unlock()
    }

    /// Consume completed feeds without holding the condition lock across pump work. Callers use
    /// `maximumResults: 1` when a full submit needs one slot, and the default for cut/EOF barriers.
    func drain(
        waitUntilAvailable: Bool,
        maximumResults: Int? = nil,
        consume: (Result) -> Bool
    ) -> Bool {
        var drained = 0
        while maximumResults.map({ drained < $0 }) ?? true {
            guard let result = takeResult(waitUntilAvailable: waitUntilAvailable) else { return true }
            let shouldContinue = consume(result)
            complete(result)
            drained += 1
            if !shouldContinue { return false }
        }
        return true
    }

    /// Stop accepting new source packets, then let already submitted feeds finish in order.
    func finishSubmissions() {
        condition.lock()
        accepting = false
        condition.broadcast()
        condition.unlock()
    }

    func setQualityOfService(_ qos: qos_class_t) {
        condition.lock()
        desiredQoS = qos
        condition.broadcast()
        condition.unlock()
    }

    /// Discard queued work and unread results promptly. An in-flight feed is allowed to return; its
    /// packets are freed on this worker, which exits without publishing stale output.
    func cancel() {
        condition.lock()
        guard !cancelled else {
            condition.broadcast()
            condition.unlock()
            return
        }
        accepting = false
        cancelled = true
        let abandonedJobs = queued
        let abandonedResults = results
        queued.removeAll(keepingCapacity: false)
        results.removeAll(keepingCapacity: false)
        outstandingPackets = (inFlight == nil ? 0 : 1) + deliveredBytes.count
        residentBytes = (inFlight?.inputBytes ?? 0) + deliveredBytes.values.reduce(0, +)
        residentOutputBytes = deliveredBytes.values.reduce(0, +)
        condition.broadcast()
        condition.unlock()

        for job in abandonedJobs {
            var packet: UnsafeMutablePointer<AVPacket>? = job.packet
            trackedPacketFree(&packet)
        }
        for result in abandonedResults {
            Self.free(result.packets)
        }
    }

    func waitUntilExited() {
        condition.lock()
        while !exited { condition.wait() }
        condition.unlock()
    }

    private func run() {
        var appliedQoS: qos_class_t = QOS_CLASS_USER_INITIATED
        while true {
            condition.lock()
            while !cancelled && (queued.isEmpty ||
                (residentBytes > maximumResidentBytes && residentOutputBytes > 0)) {
                if !accepting && queued.isEmpty { break }
                condition.wait()
            }
            let requestedQoS = desiredQoS
            if requestedQoS != appliedQoS {
                condition.unlock()
                pthread_set_qos_class_self_np(requestedQoS, 0)
                appliedQoS = requestedQoS
                condition.lock()
            }
            guard !cancelled, !queued.isEmpty else {
                if !accepting || cancelled {
                    exited = true
                    condition.broadcast()
                    condition.unlock()
                    return
                }
                condition.unlock()
                continue
            }
            let job = queued.removeFirst()
            inFlight = job
            condition.unlock()

            var packets: [UnsafeMutablePointer<AVPacket>] = []
            var error: Error?
            do {
                packets = try feed(UnsafePointer(job.packet))
            } catch let feedError {
                error = feedError
            }
            var input: UnsafeMutablePointer<AVPacket>? = job.packet
            trackedPacketFree(&input)
            let outputBytes = packets.reduce(0) { $0 + max(0, Int($1.pointee.size)) }

            condition.lock()
            inFlight = nil
            residentBytes = max(0, residentBytes - job.inputBytes)
            if cancelled {
                outstandingPackets = deliveredBytes.count
                residentBytes = deliveredBytes.values.reduce(0, +)
                residentOutputBytes = residentBytes
                condition.broadcast()
                condition.unlock()
                Self.free(packets)
                continue
            }
            residentBytes += outputBytes
            residentOutputBytes += outputBytes
            results.append(Result(id: job.id, sourcePacketNumber: job.sourcePacketNumber,
                                  packets: packets, error: error, outputBytes: outputBytes))
            condition.broadcast()
            condition.unlock()
        }
    }

    private static func free(_ packets: [UnsafeMutablePointer<AVPacket>]) {
        for packet in packets {
            var owned: UnsafeMutablePointer<AVPacket>? = packet
            trackedPacketFree(&owned)
        }
    }
}
#endif
