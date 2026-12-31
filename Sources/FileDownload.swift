import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Downloads a file in pieces, several at a time, as each connection to a server only gets so much. What has arrived is
/// in a file next to the destination, so that the next try continues from there: after the connection was lost, and
/// also after the app was closed.
enum FileDownload {
    private static let connections = 8

    /// What of a download has arrived so far. Between the pieces there can be gaps.
    static func part(of destination: URL) -> URL { destination.appendingPathExtension("part") }
    fileprivate static func mark(of destination: URL) -> URL { destination.appendingPathExtension("mark") }

    static func size(of file: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// How much of a file is here
    static func received(of destination: URL) -> Int64 {
        max(size(of: destination), Pieces.State.load(for: destination)?.received ?? size(of: part(of: destination)))
    }

    /// - Parameter waiting: is called when a connection was lost, before it tries again.
    static func run(
        _ url: URL, to destination: URL, waiting: @escaping @Sendable () -> Void = {},
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        var changes = 0
        while true {
            do {
                try await get(url, to: destination, waiting: waiting, progress: progress)
                break
            } catch is Changed {
                // The server has another file now, so what is here is of no use.
                for file in [part(of: destination), mark(of: destination)] { try? FileManager.default.removeItem(at: file) }
                changes += 1
                guard changes <= 3 else { throw URLError(.badServerResponse) }
            }
        }
        try FileManager.default.moveItem(at: part(of: destination), to: destination)
        try? FileManager.default.removeItem(at: mark(of: destination))
    }

    fileprivate struct Changed: Error {}

    private static func get(
        _ url: URL, to destination: URL, waiting: @escaping @Sendable () -> Void, progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let pieces = try Pieces(for: destination, progress: progress)
        var isDone = false
        defer { pieces.close(isDone: isDone) }
        // The first answer tells how long the file is, and whether the server gives pieces of it.
        if !pieces.isKnown {
            try await untilItWorks(waiting: waiting, received: { pieces.received }) {
                try await Request(url, .start, pieces).run()
            }
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0 ..< connections {
                group.addTask {
                    // Each has its own session: one session could send all of them through a single connection.
                    let session = Request.session()
                    defer { session.finishTasksAndInvalidate() }
                    while let piece = pieces.next() {
                        try await untilItWorks(waiting: waiting, received: { pieces.received(of: piece) }) {
                            guard !pieces.isComplete(piece) else { return }
                            try await Request(url, .piece(piece), pieces, session).run()
                        }
                    }
                }
            }
            // The first that fails for good ends the others.
            for try await _ in group {}
        }
        isDone = true
    }

    /// iOS ends the connections when the app is in the background for a while. That is no reason to give up.
    private static func untilItWorks(waiting: () -> Void, received: () -> Int64, _ body: () async throws -> Void) async throws {
        var failures = 0
        while true {
            let before = received()
            do {
                return try await body()
            } catch let error as URLError where error.code != .cancelled && !Task.isCancelled {
                failures = received() > before ? 1 : failures + 1
                guard failures <= 5 else { throw error }
                waiting()
                try await Task.sleep(nanoseconds: UInt64(failures) * 2_000_000_000)
            }
        }
    }
}

/// The file that is being downloaded, and what of it is here
private final class Pieces: @unchecked Sendable {
    struct State: Codable {
        static let pieceSize: Int64 = 16 << 20

        /// Which version of the server's file this is
        let mark: String
        let size: Int64
        let pieceSize: Int64
        /// How much of each piece is here
        var pieces: [Int64]

        var received: Int64 { pieces.reduce(0, +) }

        func length(of piece: Int) -> Int64 { min(pieceSize, size - Int64(piece) * pieceSize) }

        init(mark: String, size: Int64) {
            self.mark = mark
            self.size = size
            pieceSize = Self.pieceSize
            pieces = Array(repeating: 0, count: Int((size + pieceSize - 1) / pieceSize))
        }

        static func load(for destination: URL) -> State? {
            guard let data = try? Data(contentsOf: FileDownload.mark(of: destination)),
                  let state = try? JSONDecoder().decode(State.self, from: data),
                  state.size > 0, state.pieceSize > 0,
                  Int64(state.pieces.count) == (state.size + state.pieceSize - 1) / state.pieceSize,
                  state.pieces.indices.allSatisfy({ 0 ... state.length(of: $0) ~= state.pieces[$0] }),
                  FileManager.default.fileExists(atPath: FileDownload.part(of: destination).path) else { return nil }
            return state
        }
    }

    private let lock = NSLock()
    private let destination: URL
    private let file: FileHandle
    private let progress: (Int64) -> Void
    private var state: State?
    /// Up to 0.25.0 the app got a file from its beginning to its end, and the mark was only that.
    private var old: (mark: String, size: Int64)?
    /// For a server that does not give pieces
    private var whole: Int64?
    private var following = 0
    private var lastReport = Date.distantPast
    private var lastSave = Date.distantPast

    init(for destination: URL, progress: @escaping (Int64) -> Void) throws {
        self.destination = destination
        self.progress = progress
        let part = FileDownload.part(of: destination)
        state = State.load(for: destination)
        if state == nil {
            let size = FileDownload.size(of: part)
            if size > 0, let mark = try? String(contentsOf: FileDownload.mark(of: destination), encoding: .utf8), !mark.hasPrefix("{") {
                old = (mark, size)
            } else {
                guard FileManager.default.createFile(atPath: part.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            }
        }
        file = try FileHandle(forWritingTo: part)
    }

    private func locked<Result>(_ body: () throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    var isKnown: Bool { locked { state != nil } }
    var received: Int64 { locked { state?.received ?? whole ?? 0 } }
    var mark: String? { locked { state?.mark } }
    func isSize(_ size: Int64) -> Bool { locked { state?.size == size } }

    func received(of piece: Int) -> Int64 { locked { state!.pieces[piece] } }
    func isComplete(_ piece: Int) -> Bool { locked { state!.pieces[piece] == state!.length(of: piece) } }

    /// A piece that nobody has taken yet
    func next() -> Int? {
        locked {
            guard let state else { return nil }
            while following < state.pieces.count {
                defer { following += 1 }
                if state.pieces[following] < state.length(of: following) { return following }
            }
            return nil
        }
    }

    /// The bytes that a request for the rest of this piece asks for
    func missing(of piece: Int) -> ClosedRange<Int64> {
        locked {
            let start = Int64(piece) * state!.pieceSize
            return start + state!.pieces[piece] ... start + state!.length(of: piece) - 1
        }
    }

    func begin(mark: String, size: Int64) throws {
        try locked {
            var new = State(mark: mark, size: size)
            if let old, old.mark == mark, old.size <= size {
                for piece in new.pieces.indices {
                    new.pieces[piece] = min(max(0, old.size - Int64(piece) * new.pieceSize), new.length(of: piece))
                }
            } else {
                try file.truncate(atOffset: 0)
            }
            state = new
            try save()
        }
    }

    func beginWhole() throws {
        try locked {
            try? FileManager.default.removeItem(at: FileDownload.mark(of: destination))
            try file.truncate(atOffset: 0)
            whole = 0
        }
    }

    /// Takes what has arrived of a piece, or of the whole file.
    func add(_ data: Data, to piece: Int?) throws {
        let count = Int64(data.count)
        let position: Int64 = try locked {
            guard let piece else { return whole! }
            // More than the piece is no answer to the request.
            guard state!.pieces[piece] + count <= state!.length(of: piece) else { throw URLError(.badServerResponse) }
            return Int64(piece) * state!.pieceSize + state!.pieces[piece]
        }
        // Only one connection writes to a piece, and it says so after it has.
        try data.withUnsafeBytes { bytes in
            var written = 0
            while written < bytes.count {
                let step = pwrite(file.fileDescriptor, bytes.baseAddress! + written, bytes.count - written, off_t(position) + off_t(written))
                if step < 0, errno == EINTR { continue }
                guard step > 0 else { throw CocoaError(errno == ENOSPC ? .fileWriteOutOfSpace : .fileWriteUnknown) }
                written += step
            }
        }
        let report: Int64? = try locked {
            if let piece { state!.pieces[piece] += count } else { whole! += count }
            let now = Date()
            if now.timeIntervalSince(lastSave) >= 0.25 { try save() }
            guard now.timeIntervalSince(lastReport) >= 0.1 else { return nil }
            lastReport = now
            return state?.received ?? whole!
        }
        if let report { progress(report) }
    }

    private func save() throws {
        guard let state else { return }
        lastSave = Date()
        try JSONEncoder().encode(state).write(to: FileDownload.mark(of: destination), options: .atomic)
    }

    func close(isDone: Bool) {
        locked {
            try? save()
            try? file.close()
            // Nothing that the next try could continue with
            if !isDone, state == nil, old == nil { try? FileManager.default.removeItem(at: FileDownload.part(of: destination)) }
        }
    }
}

/// One request to the server
private final class Request: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Kind { case start, piece(Int) }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        #if !canImport(FoundationNetworking)
        configuration.waitsForConnectivity = true
        #endif
        configuration.timeoutIntervalForRequest = 60
        // Its delegate passes everything on to the request that a task belongs to.
        return URLSession(configuration: configuration, delegate: Switchboard(), delegateQueue: nil)
    }

    private let kind: Kind
    private let pieces: Pieces
    private let session: URLSession
    private let ownsSession: Bool
    private let task: URLSessionDataTask
    private let range: ClosedRange<Int64>
    private var continuation: CheckedContinuation<Void, Error>?
    /// What ended it, if that was not the connection
    private var failure: Error?
    private var isDone = false
    private var takes = false

    init(_ url: URL, _ kind: Kind, _ pieces: Pieces, _ session: URLSession? = nil) {
        self.kind = kind
        self.pieces = pieces
        self.session = session ?? Self.session()
        ownsSession = session == nil
        var request = URLRequest(url: url)
        // A compressed answer would have other positions.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        switch kind {
        case .start:
            range = 0 ... 0
        case let .piece(piece):
            range = pieces.missing(of: piece)
            request.setValue(pieces.mark, forHTTPHeaderField: "If-Range")
        }
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        task = self.session.dataTask(with: request)
    }

    func run() async throws {
        defer { if ownsSession { session.finishTasksAndInvalidate() } }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                self.continuation = continuation
                (session.delegate as! Switchboard).request = self
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    fileprivate func answers(_ response: URLResponse) -> URLSession.ResponseDisposition {
        do {
            let answer = response as? HTTPURLResponse, code = answer?.statusCode ?? 200
            // "bytes 0-0/3017069797"
            let place = answer?.value(forHTTPHeaderField: "Content-Range")
            let size = place?.split(separator: "/").last.flatMap { Int64($0) }
            let isRange = code == 206 && place?.hasPrefix("bytes \(range.lowerBound)-") == true
            switch kind {
            case .start:
                // An ETag that starts with W/ says too little to put a file together with.
                let mark = answer?.value(forHTTPHeaderField: "ETag").flatMap { $0.hasPrefix("W/") ? nil : $0 }
                    ?? answer?.value(forHTTPHeaderField: "Last-Modified")
                if isRange, let size, size > 0, let mark {
                    try pieces.begin(mark: mark, size: size)
                    isDone = true
                    return .cancel
                }
                // In one go then, and from the beginning after each interruption
                guard code == 200 else { throw FirmwareDownloadError.server(code) }
                try pieces.beginWhole()
            case .piece:
                guard [200, 206, 416].contains(code) else { throw FirmwareDownloadError.server(code) }
                guard isRange, size.map(pieces.isSize) ?? true else { throw FileDownload.Changed() }
            }
            takes = true
            return .allow
        } catch {
            failure = error
            task.cancel()
            return .cancel
        }
    }

    fileprivate func receives(_ data: Data) {
        guard takes, failure == nil else { return }
        do {
            if case let .piece(piece) = kind { try pieces.add(data, to: piece) } else { try pieces.add(data, to: nil) }
        } catch {
            failure = error
            task.cancel()
        }
    }

    fileprivate func ends(_ error: Error?) {
        var error = isDone ? nil : failure ?? error
        // Also a connection that ends as if everything had arrived
        if error == nil, case let .piece(piece) = kind, !pieces.isComplete(piece) { error = URLError(.networkConnectionLost) }
        if let error { continuation?.resume(throwing: error) } else { continuation?.resume() }
        continuation = nil
    }
}

private final class Switchboard: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// One after the other
    var request: Request?

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        completionHandler(request?.answers(response) ?? .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { request?.receives(data) }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let request = request
        self.request = nil
        request?.ends(error)
    }
}
