import CryptoKit
import Foundation

/// One of the files which the developer of the emulated iPod publishes.
struct FirmwareFile {
    enum Kind { case bootrom, nor, nand }

    let kind: Kind
    let name: String
    let size: Int64
    let sha256: String
    var release = "n72ap_v1"

    var url: URL {
        URL(string: "https://github.com/devos50/qemu-ios/releases/download/\(release)/\(name)")!
    }

    static let all = [
        FirmwareFile(kind: .bootrom, name: "bootrom_240_4", size: 65_536,
                     sha256: "55f4d8ea2791ba51dd89934168f38f0fb21ce8762ff614c1e742407c0d3ca054"),
        FirmwareFile(kind: .nor, name: "nor_n72ap.bin", size: 1_048_576,
                     sha256: "c2284d53fd45ef430415921cf7017aef03e2352dcd2490cd52799204c252868f"),
        FirmwareFile(kind: .nand, name: "nand_n72ap.zip", size: 259_137_615,
                     sha256: "2dd19b16f8a90e0a333f7ea28311ab4cd64b4f2a122f451ed69ef04e8d441412")
    ]

    /// For the devices of Light Touch's engine
    static let bootROMs = [
        all[0],
        FirmwareFile(kind: .bootrom, name: "bootrom_s5l8900", size: 65_536,
                     sha256: "220027d6f8ea24603f8c5ad5e920ab553d85a9cd809d79c7e6f6f0eefdc2bc95",
                     release: "n45ap_v1")
    ]

    /// The NAND archive has many small files, each of which takes up two blocks.
    static let unpackedNANDSize: Int64 = 128_060 * 8_192
}

enum FirmwareDownloadError: LocalizedError {
    case server(Int)
    case wrongContents(String)
    case archive(String)

    var errorDescription: String? {
        switch self {
        case let .server(code): return "The server answered with error \(code)."
        case let .wrongContents(name): return "\(name) did not arrive intact. Try again."
        case let .archive(message): return message
        }
    }
}

/// Downloads a file and reports how much of it has arrived. What has is in a file next to the destination, so that the
/// next try continues from there: after the connection was lost, and also after the app was closed.
final class FileDownload: NSObject, URLSessionDataDelegate {
    /// What of a download has arrived so far
    static func part(of destination: URL) -> URL { destination.appendingPathExtension("part") }
    /// Which version of the server's file that is
    private static func mark(of destination: URL) -> URL { destination.appendingPathExtension("mark") }

    static func size(of file: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private let destination: URL
    private let progress: (Int64) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var file: FileHandle?
    private var received: Int64
    private var lastReport = Date.distantPast
    private var fileError: Error?

    private init(to destination: URL, progress: @escaping (Int64) -> Void) {
        self.destination = destination
        self.progress = progress
        received = Self.size(of: Self.part(of: destination))
    }

    /// - Parameter waiting: is called when the connection was lost, before it tries again.
    static func run(_ url: URL, to destination: URL, waiting: () -> Void = {}, progress: @escaping (Int64) -> Void) async throws {
        var failures = 0
        while true {
            let before = size(of: part(of: destination))
            do {
                try await FileDownload(to: destination, progress: progress).run(url)
                break
            } catch let error as URLError where error.code != .cancelled && !Task.isCancelled {
                // iOS ends the connection when the app is in the background for a while. That is no reason to give up.
                failures = size(of: part(of: destination)) > before ? 1 : failures + 1
                guard failures <= 5 else { throw error }
                waiting()
                try await Task.sleep(nanoseconds: UInt64(failures) * 2_000_000_000)
            }
        }
        try FileManager.default.moveItem(at: part(of: destination), to: destination)
        try? FileManager.default.removeItem(at: mark(of: destination))
    }

    private func run(_ url: URL) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 60
        var request = URLRequest(url: url)
        // A compressed answer would have other positions.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if received > 0 {
            if let mark = try? String(contentsOf: Self.mark(of: destination), encoding: .utf8) {
                request.setValue("bytes=\(received)-", forHTTPHeaderField: "Range")
                request.setValue(mark, forHTTPHeaderField: "If-Range")
            } else {
                received = 0
            }
        }
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        // The session keeps its delegate until then.
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                self.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        do {
            let answer = response as? HTTPURLResponse, code = answer?.statusCode ?? 200
            let part = Self.part(of: destination), manager = FileManager.default
            switch code {
            case 200:
                // From the beginning, also if the file has changed, or the server can't do anything else.
                received = 0
                try? manager.removeItem(at: Self.mark(of: destination))
                guard manager.createFile(atPath: part.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
                // An ETag that starts with W/ says too little to continue with.
                if let mark = answer?.value(forHTTPHeaderField: "ETag").flatMap({ $0.hasPrefix("W/") ? nil : $0 })
                    ?? answer?.value(forHTTPHeaderField: "Last-Modified") {
                    try mark.write(to: Self.mark(of: destination), atomically: true, encoding: .utf8)
                }
            case 206 where answer?.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes \(received)-") == true:
                break
            default:
                // 416: there is nothing after what is here already. Its checksum tells whether that is the file.
                if code == 416, received > 0 { return completionHandler(.cancel) }
                throw FirmwareDownloadError.server(code)
            }
            file = try FileHandle(forWritingTo: part)
            try file?.seekToEnd()
            completionHandler(.allow)
        } catch {
            fileError = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard fileError == nil else { return }
        do {
            try file?.write(contentsOf: data)
            received += Int64(data.count)
            guard Date().timeIntervalSince(lastReport) >= 0.1 else { return }
            lastReport = Date()
            progress(received)
        } catch {
            fileError = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? file?.close()
        let hasAll = (task.response as? HTTPURLResponse)?.statusCode == 416 && fileError == nil
        if let error = fileError ?? (hasAll ? nil : error) {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume()
        }
        continuation = nil
    }
}

enum FirmwareInstaller {
    /// Downloads a file to the folder, unpacked if it is the NAND. Nothing with the
    /// final name exists there before it is complete.
    static func install(_ file: FirmwareFile, in folder: URL, progress: @escaping (String, Double) -> Void) async throws {
        let manager = FileManager.default
        // Hidden, and on the same volume. What is left of an earlier attempt goes away.
        let work = folder.appendingPathComponent(".download", isDirectory: true)
        try? manager.removeItem(at: work)
        try manager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: work) }

        let download = work.appendingPathComponent(file.name)
        let isNAND = file.kind == .nand
        let downloadShare = isNAND ? 0.8 : 1
        try await FileDownload.run(file.url, to: download) { received in
            progress("Downloading \(file.name)…", downloadShare * min(1, Double(received) / Double(file.size)))
        }
        progress("Checking \(file.name)…", downloadShare)
        guard try sha256(of: download) == file.sha256 else {
            throw FirmwareDownloadError.wrongContents(file.name)
        }
        try Task.checkCancellation()

        guard isNAND else {
            try manager.moveItem(at: download, to: folder.appendingPathComponent(file.name))
            return
        }
        let unpacked = work.appendingPathComponent("nand", isDirectory: true)
        try unpack(download, to: unpacked) { fraction in
            progress("Unpacking the storage…", downloadShare + (1 - downloadShare) * fraction)
        }
        try manager.moveItem(at: unpacked, to: folder.appendingPathComponent("nand", isDirectory: true))
    }

    private static func sha256(of url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while try autoreleasepool(invoking: {
            let chunk = try file.read(upToCount: 4 * 1024 * 1024) ?? Data()
            hash.update(data: chunk)
            return !chunk.isEmpty
        }) {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func unpack(_ archive: URL, to folder: URL, progress: @escaping (Double) -> Void) throws {
        final class Box {
            let progress: (Double) -> Void
            init(_ progress: @escaping (Double) -> Void) { self.progress = progress }
        }
        let box = Box(progress)
        var message = [CChar](repeating: 0, count: 256)
        let result = withExtendedLifetime(box) {
            nand_archive_unpack(archive.path, folder.path, { fraction, context in
                Unmanaged<Box>.fromOpaque(context!).takeUnretainedValue().progress(fraction)
                return !Task.isCancelled
            }, Unmanaged.passUnretained(box).toOpaque(), &message, message.count)
        }
        try Task.checkCancellation()
        guard result == 0 else { throw FirmwareDownloadError.archive(String(cString: message)) }
    }
}
