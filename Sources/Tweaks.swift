import FirmwareKit
import Foundation
#if canImport(IOS64Disk)
import IOS64Disk // The app has it in its bridging header.
#endif

/// What loads tweaks on iOS 11 and later: ElleKit, which takes the place of MobileSubstrate, and PreferenceLoader. Both are
/// among the packages for Sileo and Cydia that guest/make-sileo.py and guest/make-cydia.py put together. There is no change to launchd or the
/// kernel. Instead, iOS's own apps load ElleKit's library when they start.
enum Tweaks {
    private static let springBoard = "System/Library/CoreServices/SpringBoard.app/SpringBoard"

    /// Where the jailbreak's files are, on the volume and for the programs
    private static func root(_ system: Int) -> (volume: String, programs: String) {
        system < 15 ? ("", "") : ("private/var/jb/", "/var/jb")
    }

    /// The program with one more library to load, or nil if it can't have one. It starts as usual when the library isn't there.
    static func changed(_ program: Data, system: Int) -> Data? {
        var program = program
        let library = root(system).programs + "/usr/lib/TweakInject.dylib"
        return program.withUnsafeMutableBytes { i64_load_library($0.baseAddress, $0.count, library) && i64_sign($0.baseAddress, $0.count) }
            ? program : nil
    }

    /// SpringBoard, what installs apps (for AppSync Unified), and the programs of all apps of iOS
    static func programs(system: Int, list: (String) throws -> [String], read: (String) throws -> Data) throws -> [String] {
        var programs = [springBoard, "usr/libexec/installd"]
        for app in try list("Applications") where app.hasSuffix(".app") && !["Sileo.app", "Cydia.app"].contains(app) {
            guard let info = try? PropertyListSerialization.propertyList(from: read("Applications/\(app)/Info.plist"), format: nil),
                  let name = (info as? [String: Any])?["CFBundleExecutable"] as? String else { continue }
            programs.append("Applications/\(app)/\(name)")
        }
        return programs
    }

    /// What installs apps that Apple hasn't signed: AppSync Unified, appinst, and what its script signs apps with (guest/make-sileo.py)
    private static let installer = ["libplist3", "ldid", "zip", "unzip", "ai.akemi.appsyncunified", "ai.akemi.appinst"]

    /// Adds all of it to a device that was set up with Sileo or Cydia before the app had this. Nothing may use the disk.
    /// - Returns: Whether something was missing.
    @discardableResult
    static func add(to disk: URL, system: Int, packages archive: URL) throws -> Bool {
        try HFSPlusJournal.replay(disk)
        let volume = try HFSPlusWriter(disk)
        volume.owner = (0, 0)
        let root = root(system).volume, status = root + "Library/dpkg/status"
        // Without one of them, there is nothing to install tweaks with.
        guard let known = try? String(decoding: volume.contents(at: status), as: UTF8.self) else { return false }
        // Somebody may have another program that loads them, too.
        let hasLoader = try known.contains("\nProvides: mobilesubstrate") || known.contains("Package: mobilesubstrate\n")
            || volume.item(at: root + "usr/lib/TweakInject.dylib") != nil
        let packages = ((hasLoader ? [] : [system < 12 ? "mobilesubstrate" : "ellekit", "preferenceloader"]) + installer)
            .filter { !known.contains("Package: \($0)\n") }
        guard !packages.isEmpty else { return false }
        let files = try entries(of: archive)
        func contents(_ name: String) -> Data? { files.first { $0.name == name }?.contents }
        guard let all = contents(status) else { throw VirtualPhone.Failure("The packages aren't complete.") }
        let added = String(decoding: all, as: UTF8.self).components(separatedBy: "\n\n").filter { entry in
            packages.contains { entry.hasPrefix("Package: \($0)\n") }
        }
        // What the script at each start needs: the shell has this name only on iOS 11.
        var own = Set(packages.contains("ai.akemi.appinst") ? [root + "usr/libexec/ios-qemu-start", root + "usr/bin/sh"] : [])
        for package in packages {
            let list = "\(root)Library/dpkg/info/\(package).list"
            guard let names = contents(list) else { throw VirtualPhone.Failure("The packages aren't complete.") }
            own.insert(list)
            own.formUnion(String(decoding: names, as: UTF8.self).split(separator: "\n").map {
                let name = String($0.dropFirst())
                return name.hasPrefix("var/") ? "private/" + name : name
            })
        }
        for file in files where own.contains(file.name) {
            if try volume.item(at: file.name) != nil, file.kind != .file { continue }
            let folder = file.name.split(separator: "/").dropLast().joined(separator: "/")
            switch file.kind {
            case .folder:
                try volume.makeDirectory(file.name, mode: file.mode)
            case .link:
                try volume.makeDirectory(folder)
                try volume.makeSymlink(file.name, to: file.target)
            case .file:
                try volume.makeDirectory(folder)
                try volume.put(file.contents, at: file.name, mode: file.mode)
            }
        }
        try volume.put(Data((known.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + added.joined(separator: "\n\n") + "\n\n").utf8), at: status)
        for program in try programs(system: system, list: volume.contentsOfDirectory, read: volume.contents) {
            guard let old = try? volume.contents(at: program), let new = changed(old, system: system) else { continue }
            try volume.put(new, at: program)
        }
        if system < 12 { // The later ones had the script from the start.
            let list = "System/Library/Caches/com.apple.xpcd/xpcd_cache.dylib"
            if let new = try Services.withStartOfSileo(volume.contents(at: list)) { try volume.put(new, at: list, mode: 0o755) }
        }
        try volume.close()
        return true
    }

    private struct Entry {
        enum Kind { case file, folder, link }
        var name: String, target: String, kind: Kind, mode: UInt16, contents: Data
    }

    /// What is in an archive of make-sileo.py
    private static func entries(of archive: URL) throws -> [Entry] {
        let packed = try Data(contentsOf: archive, options: .alwaysMapped)
        var size = 0
        guard let unpacked = packed.withUnsafeBytes({ i64_gunzip($0.baseAddress, $0.count, &size) }) else {
            throw VirtualPhone.Failure("The packages are damaged.")
        }
        let tar = Data(bytesNoCopy: unpacked, count: size, deallocator: .free)
        func text(_ range: Range<Int>) -> String { String(decoding: tar[range].prefix { $0 != 0 }, as: UTF8.self) }
        func number(_ range: Range<Int>) -> Int { Int(text(range).trimmingCharacters(in: .whitespaces), radix: 8) ?? 0 }
        var entries: [Entry] = []
        var at = 0
        while at + 512 <= size, tar[at] != 0 {
            let length = number(at + 124..<at + 136), begin = at + 512
            guard length >= 0, begin + length <= size else { throw VirtualPhone.Failure("The packages are damaged.") }
            let folder = text(at + 345..<at + 500)
            var name = (folder.isEmpty ? "" : folder + "/") + text(at..<at + 100)
            while name.hasSuffix("/") { name.removeLast() }
            let kind: Entry.Kind? = [0x30: .file, 0x35: .folder, 0x32: .link][tar[at + 156]]
            if let kind {
                entries.append(Entry(name: name, target: text(at + 157..<at + 257), kind: kind, mode: UInt16(number(at + 100..<at + 108) & 0o7777),
                                     contents: tar.subdata(in: begin..<begin + length)))
            }
            at = begin + (length + 511) / 512 * 512
        }
        return entries
    }
}
