import Foundation

/// Gets single files out of a firmware archive on a server, without the rest of it.
struct FirmwareParts {
    struct Failure: LocalizedError { var errorDescription: String? }

    /// Returns these bytes of the archive.
    var load: @Sendable (Range<Int64>) async throws -> Data
    var size: Int64

    private struct Member { var name: String, offset: Int64, end: Int64 }

    /// Makes an archive at destination as long as the one on the server, in which the members with the names, in any
    /// folder, are in their places, and the list of all. The rest is empty and takes no space.
    func save(_ names: [String], to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let tailStart = max(0, size - 256 * 1024), tail = try await bytes(tailStart..<size)
        let members = try Self.members(in: tail, from: tailStart)
        let wanted = try names.map { name in
            guard let member = members.first(where: { $0.name == name || $0.name.hasSuffix("/" + name) }) else {
                throw Failure(errorDescription: "The firmware has no \(name).")
            }
            return member
        }
        let total = Double(max(1, wanted.reduce(0) { $0 + $1.end - $1.offset }))
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let file = try FileHandle(forWritingTo: destination)
        defer { try? file.close() }
        try file.truncate(atOffset: UInt64(size))
        try file.seek(toOffset: UInt64(tailStart))
        try file.write(contentsOf: tail)
        var done = 0.0
        for member in wanted {
            for start in stride(from: member.offset, to: member.end, by: 4 << 20) {
                let range = start..<min(member.end, start + 4 << 20)
                let data = try await bytes(range)
                try file.seek(toOffset: UInt64(start))
                try file.write(contentsOf: data)
                done += Double(range.count)
                progress(done / total)
            }
        }
    }

    private func bytes(_ range: Range<Int64>) async throws -> Data {
        try Task.checkCancellation()
        let data = try await load(range)
        guard data.count == range.count else { throw Failure(errorDescription: "The firmware's server sent something else.") }
        return data
    }

    /// Reads the list at the end of an archive. Each member ends where the next one, or the list, starts.
    private static func members(in tail: Data, from start: Int64) throws -> [Member] {
        let data = [UInt8](tail), damaged = Failure(errorDescription: "The list of the firmware's files could not be read.")
        func number(_ at: Int, _ count: Int) throws -> Int {
            guard at >= 0, at + count <= data.count else { throw damaged }
            return data[at..<at + count].reversed().reduce(0) { $0 << 8 | Int($1) }
        }
        guard let end = stride(from: data.count - 22, through: 0, by: -1).first(where: { data[$0..<$0 + 4].elementsEqual([0x50, 0x4b, 5, 6]) })
        else { throw damaged }
        let count = try number(end + 10, 2), list = Int64(try number(end + 16, 4))
        guard list >= start else { throw damaged }
        var at = Int(list - start), found: [(name: String, offset: Int64)] = []
        for _ in 0..<count {
            guard try number(at, 4) == 0x0201_4b50 else { throw damaged }
            let sizes = try (number(at + 28, 2), number(at + 30, 2), number(at + 32, 2))
            guard at + 46 + sizes.0 <= data.count else { throw damaged }
            found.append((String(decoding: data[at + 46..<at + 46 + sizes.0], as: UTF8.self), Int64(try number(at + 42, 4))))
            at += 46 + sizes.0 + sizes.1 + sizes.2
        }
        let starts = (found.map(\.offset) + [list]).sorted()
        return found.map { member in Member(name: member.name, offset: member.offset, end: starts.first { $0 > member.offset } ?? list) }
    }
}
