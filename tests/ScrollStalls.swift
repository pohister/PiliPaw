import Darwin
import Foundation
import QuartzCore

// Test-only. A background queue reads the main thread's public Mach counters
// without suspending it. RUNNING includes both executing and ready to run.
// Compare with ScrollMeter's CPU time at the exact callback boundaries.
final class ScrollStalls {
    private struct Sample {
        let time: Double
        let cpu: Double
        let state: Int32
    }

    private let thread: mach_port_t
    private let queue = DispatchQueue(label: "scroll-check.sampler", qos: .userInitiated)
    private lazy var timer = DispatchSource.makeTimerSource(queue: queue)
    private var samples: [Sample] = []
    private var failure: kern_return_t?

    @MainActor init() {
        precondition(Thread.isMainThread)
        thread = pthread_mach_thread_np(pthread_self())
    }

    @MainActor func start() {
        samples.reserveCapacity(3200)
        timer.setEventHandler { [weak self] in self?.sample() }
        timer.schedule(deadline: .now(), repeating: .milliseconds(2), leeway: .microseconds(200))
        timer.resume()
    }

    private func sample() {
        var info = thread_basic_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS else {
            failure = status
            timer.cancel()
            return
        }
        func milliseconds(_ t: time_value_t) -> Double {
            Double(t.seconds) * 1000 + Double(t.microseconds) / 1000
        }
        samples.append(Sample(time: CACurrentMediaTime(), cpu: milliseconds(info.user_time) + milliseconds(info.system_time),
                              state: info.run_state))
    }

    @MainActor func report(_ frames: [(Double, Double, Double, Double)]) {
        timer.cancel()
        let data = queue.sync { () -> [Sample] in
            if let failure { fatalError("main thread_info failed (Mach error \(failure))") }
            return samples
        }
        guard let first = frames.first else { return }
        let start = first.0 - first.1 / 1000
        print("thread samples", data.count, "interval target 2 ms")
        for frame in frames where frame.1 > 25 {
            let begin = frame.0 - frame.1 / 1000
            let points = data.filter { $0.time >= begin && $0.time < frame.0 }
            let times = [begin] + points.map(\.time) + [frame.0]
            let maxGap = zip(times, times.dropFirst()).map { ($1 - $0) * 1000 }.max()!
            let ready = points.filter { $0.state == TH_STATE_RUNNING }.count
            let waiting = points.filter { $0.state == TH_STATE_WAITING }.count
            let blocked = points.filter { $0.state == TH_STATE_UNINTERRUPTIBLE }.count
            // Do not extrapolate thread state across sampler gaps.
            var line = String(format: "thread at %.3f wall %.2f ms samples %d runnable %d waiting %d uninterruptible %d other %d maxProbeGap %.2f ms",
                              frame.0 - start, frame.1, points.count, ready, waiting, blocked,
                              points.count - ready - waiting - blocked, maxGap)
            if let a = points.first, let b = points.last, b.time > a.time {
                line += String(format: " sampledCPU %.2f ms over %.2f ms", b.cpu - a.cpu, (b.time - a.time) * 1000)
            }
            print(line)
        }
    }
}
