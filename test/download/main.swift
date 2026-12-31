import CryptoKit
import Foundation

// Gets a firmware file as the app does, is interrupted twice on the way, and says how fast it was.
// Usage: download <url> <sha1> <folder>

enum FirmwareDownloadError: Error { case server(Int) }

final class Seen: @unchecked Sendable { var bytes: Int64 = 0, waits = 0 }

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
let file = URL(fileURLWithPath: arguments[3]).appendingPathComponent("firmware")

func get(for seconds: Double?) async throws {
    let seen = Seen(), before = FileDownload.received(of: file), start = Date()
    let task = Task {
        try await FileDownload.run(URL(string: arguments[1])!, to: file) { seen.waits += 1 } progress: { seen.bytes = $0 }
    }
    if let seconds {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
        task.cancel()
        _ = await task.result
    } else {
        try await task.value
    }
    let now = FileDownload.received(of: file), time = Date().timeIntervalSince(start)
    print("\(before) -> \(now) bytes, \((Double(now - before) / time / 1e5).rounded() / 10) MB/s, \(seen.waits) waits")
    guard now > before else { throw URLError(.cannotLoadFromNetwork) }
}

try await get(for: 3)
try await get(for: 3)
try await get(for: nil)

var hash = Insecure.SHA1()
let handle = try FileHandle(forReadingFrom: file)
while let data = try handle.read(upToCount: 4 << 20), !data.isEmpty { hash.update(data: data) }
let sum = hash.finalize().map { String(format: "%02x", $0) }.joined()
print(sum == arguments[2] ? "It arrived intact." : "Its checksum is \(sum).")
exit(sum == arguments[2] ? 0 : 1)
