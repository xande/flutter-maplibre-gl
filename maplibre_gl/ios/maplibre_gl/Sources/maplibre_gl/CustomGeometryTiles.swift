import Foundation
import MapLibre

/// Why a tile of a custom geometry source was drawn empty.
enum TileErrorKind {
    case timeout
    case replyError
    case malformedReply
}

/// The tile requests of one custom geometry source: MapLibre's worker threads
/// ask Dart through `ask` and wait for the reply, never longer than
/// `timeout`.
///
/// `main` runs work on the platform thread, where `ask` and `onError` are
/// called. `ask` hands its reply to the given callback, on any thread, at
/// most once. A request made on the platform thread itself or after `close`
/// gives an empty tile at once and reports nothing. A late reply is dropped.
final class CustomGeometryTiles {
    typealias Reply = Result<Data?, Error>
    typealias Ask = (_ z: Int, _ x: Int, _ y: Int, _ reply: @escaping (Reply) -> Void) -> Void
    typealias OnError = (_ z: Int, _ x: Int, _ y: Int, _ kind: TileErrorKind, _ message: String) -> Void

    /// A request that waits for its reply; released at most once.
    private final class Waiting {
        let done = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var released = false
        private var reply: Reply?

        var isReleased: Bool {
            lock.lock()
            defer { lock.unlock() }
            return released
        }

        /// Records `reply`, nil for none, unless the request was released
        /// already. True when this call released it.
        @discardableResult
        func release(_ reply: Reply?) -> Bool {
            lock.lock()
            if released {
                lock.unlock()
                return false
            }
            released = true
            self.reply = reply
            lock.unlock()
            done.signal()
            return true
        }

        /// The reply once released; nil when released by close or a timeout.
        var outcome: Reply? {
            lock.lock()
            defer { lock.unlock() }
            return reply
        }
    }

    private let timeout: TimeInterval
    private let main: (@escaping () -> Void) -> Void
    private let isMainThread: () -> Bool
    private let ask: Ask
    private let onError: OnError

    private let lock = NSLock()
    private var closed = false
    private var waiting: [ObjectIdentifier: Waiting] = [:]

    init(
        timeout: TimeInterval,
        main: @escaping (@escaping () -> Void) -> Void,
        isMainThread: @escaping () -> Bool,
        ask: @escaping Ask,
        onError: @escaping OnError
    ) {
        self.timeout = timeout
        self.main = main
        self.isMainThread = isMainThread
        self.ask = ask
        self.onError = onError
    }

    /// The features of tile `z`/`x`/`y`. Called on a MapLibre worker thread; it
    /// blocks that thread for at most `timeout`.
    func features(z: Int, x: Int, y: Int) -> [CustomGeometryFeature] {
        if isMainThread() { return [] }
        let request = Waiting()
        let key = ObjectIdentifier(request)
        lock.lock()
        if closed {
            lock.unlock()
            return []
        }
        waiting[key] = request
        lock.unlock()
        defer {
            lock.lock()
            waiting.removeValue(forKey: key)
            lock.unlock()
        }

        let ask = self.ask
        main {
            // Released before the platform thread got to it: nothing to ask.
            if request.isReleased { return }
            ask(z, x, y) { request.release($0) }
        }
        if request.done.wait(timeout: .now() + timeout) == .timedOut {
            // A reply that comes now is dropped.
            if request.release(nil) {
                report(z, x, y, .timeout, "no reply within \(Int(timeout * 1000)) ms")
                return []
            }
        }
        // Released by close, with no reply.
        guard let reply = request.outcome else { return [] }
        let data: Data?
        switch reply {
        case let .success(value): data = value
        case let .failure(error):
            report(z, x, y, .replyError, Self.message(of: error))
            return []
        }
        guard let data = data else { return [] }
        do {
            return try CustomGeometryReply.read(data)
        } catch let error as MalformedReplyError {
            report(z, x, y, .malformedReply, error.description)
            return []
        } catch {
            report(z, x, y, .malformedReply, "\(error)")
            return []
        }
    }

    /// Ends every waiting request with an empty tile, and every later one at once.
    func close() {
        lock.lock()
        closed = true
        let released = Array(waiting.values)
        lock.unlock()
        for request in released { request.release(nil) }
    }

    private func report(_ z: Int, _ x: Int, _ y: Int, _ kind: TileErrorKind, _ message: String) {
        if isClosed { return }
        let onError = self.onError
        main { [weak self] in
            // Checked again: close may have come while this waited its turn.
            guard let self = self, !self.isClosed else { return }
            onError(z, x, y, kind, message)
        }
    }

    private var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    private static func message(of error: Error) -> String {
        if let error = error as? PigeonError {
            return error.message ?? error.code
        }
        return "\(error)"
    }
}
