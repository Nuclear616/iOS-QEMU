import FirmwareKit
import Foundation

/// The files of the running iPhone 4S or 5. They encrypt their data, so only their own helper can read them.
actor GuestAgent: DiskAccess {
    static var isThere: Bool { lighttouch_has_agent() }

    nonisolated let savesAtOnce = true
    let version: String
    private var isBusy = false

    init(version: String) { self.version = version }

    // MARK: Requests

    private static let program = "/usr/local/bin/it_agent"
    /// The engine takes requests up to 256 KB, with their first line.
    private static let partSize = 240 * 1024

    /// Asks the helper for something, and waits for its answer. It does one thing at a time.
    private func ask(_ operation: String, _ arguments: String = "", body: Data = Data(), timeout: TimeInterval = 60)
        async throws -> (status: Int, output: Data) {
        while isBusy { try await Task.sleep(for: .milliseconds(20)) }
        isBusy = true
        defer { isBusy = false }
        guard Self.isThere else {
            throw LightTouchDevices.Failure("The device is not ready yet. Try again when it shows its Home screen.")
        }
        let id = UUID().uuidString
        guard lighttouch_ask_agent("\(id) \(operation) \(arguments)\n\(body.base64EncodedString())") else {
            throw LightTouchDevices.Failure("The device did not take the request.")
        }
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if let pointer = lighttouch_agent_answer() {
                defer { free(pointer) }
                // Copying a long string only to look at its first line would take a while.
                let answer = String(cString: pointer)
                guard answer.hasPrefix(id), let newline = answer.firstIndex(of: "\n"),
                      let status = Int(answer[..<newline].dropFirst(id.count + 1)) else { continue }
                return (status, Data(base64Encoded: String(answer[answer.index(after: newline)...])) ?? Data())
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        lighttouch_cancel_agent(id)
        throw LightTouchDevices.Failure("The device did not answer in time.")
    }

    /// Runs one of the commands of engine/lighttouch/guest/agent-files.h.
    @discardableResult
    private func run(_ command: String..., timeout: TimeInterval = 60) async throws -> Data {
        let words = [Self.program, "--files"] + command
        guard !command.contains(where: { $0.contains("\0") }) else {
            throw LightTouchDevices.Failure("A name can’t have this character.")
        }
        let (status, output) = try await ask("spawn", body: Data(words.map { $0 + "\0" }.joined().utf8), timeout: timeout)
        guard status == 0 else {
            let text = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw LightTouchDevices.Failure(text.isEmpty ? "The device could not do that (\(status))." : text)
        }
        return output
    }

    private static func check(_ status: Int, _ path: String) throws {
        guard status != 0 else { return }
        throw LightTouchDevices.Failure("\(path): \(status < 0 ? String(cString: strerror(Int32(-status))) : "error \(status)")")
    }

    // MARK: Files

    func open() async throws { _ = try await run("space", "/") }
    func save() async throws {}
    func close() {}

    private static func items(_ output: Data, in folder: String) -> [DeviceDisk.Item] {
        var parts = output.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }[...]
        var items: [DeviceDisk.Item] = []
        while let line = parts.popFirst(), !line.isEmpty {
            let words = line.split(separator: " ", maxSplits: 6, omittingEmptySubsequences: false)
            guard words.count == 7 else { break }
            let isLink = words[0] == "l"
            items.append(DeviceDisk.Item(
                path: folder == "/" ? "/" + words[6] : folder + "/" + words[6],
                kind: isLink ? .symlink : words[0] == "d" ? .folder : .file, size: UInt64(words[4]) ?? 0,
                modified: Date(timeIntervalSince1970: TimeInterval(words[5]) ?? 0), uid: UInt32(words[2]) ?? 0,
                gid: UInt32(words[3]) ?? 0, mode: UInt16(words[1], radix: 8) ?? 0,
                destination: isLink ? parts.popFirst() : nil))
        }
        return items
    }

    func contents(of path: String) async throws -> [DeviceDisk.Item] {
        let folder = String(decoding: try await run("real", path), as: UTF8.self)
        return Self.items(try await run("list", folder), in: folder)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func item(at path: String, followsLast: Bool) async throws -> DeviceDisk.Item? {
        let place = followsLast ? String(decoding: try await run("real", path), as: UTF8.self) : path
        guard place != "/" else { return nil }
        return Self.items(try await run("item", place), in: (place as NSString).deletingLastPathComponent).first
    }

    func read(_ path: String) async throws -> Data {
        // The helper does not read through a link.
        let place = String(decoding: try await run("real", path), as: UTF8.self)
        let piece = 1 << 20
        var data = Data()
        while true {
            let (status, output) = try await ask("getrange", "\(data.count) \(piece) \(place)")
            try Self.check(status, path)
            data.append(output)
            if output.count < piece { return data }
        }
    }

    func write(_ data: Data, to path: String) async throws { try await send(data, to: path) { _ in } }

    func write(contentsOf file: URL, to path: String) async throws {
        try await send(Data(contentsOf: file, options: .mappedIfSafe), to: path) { _ in }
    }

    private func send(_ data: Data, to path: String, progress: (Double) -> Void) async throws {
        var place = path, old: DeviceDisk.Item?
        if let item = try? await item(at: path, followsLast: true) { (place, old) = (item.path, item) }
        let folder = try await item(at: (place as NSString).deletingLastPathComponent, followsLast: true)
        let mode = String(old?.mode ?? 0o644, radix: 8)
        var offset = 0
        repeat {
            let end = min(offset + Self.partSize, data.count)
            let (status, _) = try await ask(
                "putpart", "\(offset) \(end == data.count ? 1 : 0) \(mode) \(place)",
                body: data[(data.startIndex + offset)..<(data.startIndex + end)])
            try Self.check(status, path)
            offset = end
            progress(Double(offset) / Double(max(data.count, 1)))
        } while offset < data.count
        // The helper is root, and so would be the owner.
        let (status, _) = try await ask("chown", "\(old?.uid ?? folder?.uid ?? 0) \(old?.gid ?? folder?.gid ?? 0) \(place)")
        try Self.check(status, path)
    }

    func makeFolder(_ path: String) async throws {
        try await run("mkdir", "755", path)
        guard let folder = try await item(at: (path as NSString).deletingLastPathComponent, followsLast: true) else { return }
        let (status, _) = try await ask("chown", "\(folder.uid) \(folder.gid) \(path)")
        try Self.check(status, path)
    }

    func remove(_ path: String) async throws { try await run("remove", path) }

    func rename(_ path: String, to name: String) async throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else {
            throw LightTouchDevices.Failure("A file can’t have the name “\(name)”.")
        }
        let new = ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(name)
        guard new != path else { return }
        if (try? await item(at: new, followsLast: false)) != nil {
            throw LightTouchDevices.Failure("There already is “\(name)” in this folder.")
        }
        try await run("rename", path, new)
    }

    func setMode(_ path: String, _ mode: UInt16) async throws { try await run("chmod", String(mode, radix: 8), path) }

    // MARK: Apps

    /// iOS 8 and 9 moved them.
    private var appsFolder: String {
        switch Int(version.prefix { $0 != "." }) ?? 0 {
        case ..<8: "/var/mobile/Applications"
        case 8: "/var/mobile/Containers/Bundle/Application"
        default: "/var/containers/Bundle/Application"
        }
    }

    func apps() async throws -> [AppPackage.Installed] {
        // The folder is not there before the first app is.
        guard let folders = try? await contents(of: appsFolder) else { return [] }
        var apps: [AppPackage.Installed] = []
        for folder in folders where folder.kind == .folder {
            // Apple's own apps are links there.
            for item in try await contents(of: folder.path) where item.kind == .folder && item.name.hasSuffix(".app") {
                if let info = try? await read(item.path + "/Info.plist"),
                   let app = AppPackage.Installed(path: item.path, info: info) { apps.append(app) }
            }
        }
        return apps
    }

    func install(_ app: AppPackage, from file: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let place = "/private/var/mobile/Media/ios-qemu-import.ipa"
        try await send(Data(contentsOf: file, options: .mappedIfSafe), to: place) { progress($0 * 0.9) }
        do {
            try await run("install", place, app.bundleID, timeout: 600)
            try await run("remove", place)
        } catch {
            _ = try? await run("remove", place)
            throw error
        }
        progress(1)
    }

    func uninstall(_ app: AppPackage.Installed) async throws { try await run("uninstall", app.bundleID, timeout: 120) }
}
