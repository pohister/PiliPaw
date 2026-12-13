import Foundation
import QuartzCore

/// A trigger can revoke a forecast without knowing the model's result type.
@MainActor final class PageWarmup {
    fileprivate let started = CACurrentMediaTime()
    fileprivate var revoke: ((PageWarmup) -> Void)?
    var onDiscard: (() -> Void)?
    var elapsed: TimeInterval?
    func cancel() { revoke?(self) }
}

/// Owned by one list, with at most one speculative read. No shared response cache.
@MainActor final class PageBuffer<Value> {
    private var entry: (key: AnyHashable, ticket: PageWarmup, work: Task<Value, Error>)?

    func prepare(key: AnyHashable, read: @escaping @MainActor (PageWarmup) async throws -> Value) -> PageWarmup {
        if let entry, entry.key == key { return entry.ticket }
        cancel()
        let ticket = PageWarmup()
        ticket.revoke = { [weak self] token in
            if self?.entry?.ticket === token { self?.cancel() }
        }
        let work = Task {
            try Task.checkCancellation()
            let page = try await read(ticket)
            try Task.checkCancellation()
            ticket.elapsed = CACurrentMediaTime() - ticket.started
            return page
        }
        entry = (key, ticket, work)
        return ticket
    }

    func value(key: AnyHashable, read: @MainActor () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        guard let entry, entry.key == key, CACurrentMediaTime() - entry.ticket.started < 30 else {
            cancel()
            return try await read()
        }
        // Transfer ownership before suspending. A subsequent view reset cannot
        // cancel the committed read, but the consumer itself still can.
        self.entry = nil
        let work = entry.work
        return try await withTaskCancellationHandler {
            let page = try await work.value
            try Task.checkCancellation()
            return page
        } onCancel: {
            work.cancel()
        }
    }

    func cancel() {
        entry?.work.cancel()
        entry?.ticket.onDiscard?()
        entry = nil
    }
}
