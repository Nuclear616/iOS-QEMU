import FirmwareKit
import Foundation
import HostRuntime
#if canImport(IOS64Disk)
import IOS64Disk // The app has it in its bridging header.
#endif

/// The iPhones with a 64-bit iOS. Light Touch has no such devices. This is QEMU's own machine, with a kernel made from
/// Apple's open source (see engine/ios64), and the system from Apple's firmware file on a disk that the app makes of it.
/// There is nothing of iOS in here, so that a computer can test it.
struct VirtualPhone {
    let board: String
    let name: String
    /// The number of the only version of iOS it is for: the app's changes fit no other.
    let system: Int
    let width, height: Int
    /// For iOS, in bytes
    let memory: UInt64
    let diskSize: UInt64

    static let all = [
        VirtualPhone(board: "n51ap", name: "iPhone 5s", system: 11, width: 640, height: 1136, memory: 2 << 30, diskSize: 64 << 30),
        VirtualPhone(board: "n51ap", name: "iPhone 5s", system: 12, width: 640, height: 1136, memory: 2 << 30, diskSize: 64 << 30),
        VirtualPhone(board: "n69ap", name: "iPhone SE", system: 13, width: 640, height: 1136, memory: 2 << 30, diskSize: 64 << 30),
        VirtualPhone(board: "n69ap", name: "iPhone SE", system: 14, width: 640, height: 1136, memory: 2 << 30, diskSize: 64 << 30),
        VirtualPhone(board: "n69ap", name: "iPhone SE", system: 15, width: 640, height: 1136, memory: 2 << 30, diskSize: 64 << 30),
        VirtualPhone(board: "n69ap", name: "iPhone SE", system: 16, width: 640, height: 1136, memory: 3 << 30, diskSize: 64 << 30),
        VirtualPhone(board: "d201ap", name: "iPhone 8", system: 16, width: 750, height: 1334, memory: 3 << 30, diskSize: 64 << 30)
    ]
    /// Apple never made iOS 16 for the iPhone SE, so it comes from the firmware of the iPhone 8. The emulated devices have our own
    /// kernel and drivers, and the rest of iOS 16 takes what the device tree says: a smaller screen, with fewer pixels to draw.
    private var firmwareBoard: String { board == "n69ap" && system == 16 ? "d201ap" : board }
    /// The name of its device tree among the app's files
    var tree: String { firmwareBoard != board ? "ios16se" : "ios\([12: 11, 14: 13, 15: 13][system] ?? system)" }

    /// The one for a version like 11.4.1
    static func board(_ board: String, version: String) -> VirtualPhone? {
        all.first { $0.board == board && String($0.system) == version.prefix { $0 != "." } }
    }

    var screen: CGSize { CGSize(width: width, height: height) }
    var screenBytes: Int { width * height * 4 }
    static let scale = 2

    typealias Failure = LightTouchDevices.Failure

    /// What the app has for a version of iOS
    struct Parts {
        /// Made by .github/workflows/build-ios16-kernel.yml
        var kernel: URL
        /// tree.bin and changes.bin of engine/ios64/ios11 or ios16
        var tree: URL
        var changes: URL
        /// The driver for sound, see engine/ios64/sound
        var sound: URL?
        var soundInfo: URL?
        /// Cydia, or Sileo from iOS 12 on, and what it needs, for a new device that shall have it
        var cydia: URL?
    }

    /// Follows a start of iOS by its picture.
    struct Start {
        enum Step { case wait, pressHome, turnOff }

        private(set) var sawInterface = false
        private let delay: TimeInterval?
        private var turnOff: Date?
        private var sawLogo = false
        private var colors: [UInt32] = []
        private var lastChange = Date()
        private let screenBytes: Int

        init(_ phone: VirtualPhone, turnOffAfter delay: TimeInterval?) {
            self.delay = delay
            screenBytes = phone.screenBytes
        }

        /// What to do now. screen is the picture, or nil if it hasn't changed.
        mutating func step(_ screen: UnsafeRawPointer?) -> Step {
            let now = Date()
            if sawInterface {
                guard let time = turnOff, now >= time else { return .wait }
                turnOff = nil
                return .turnOff
            }
            if let screen {
                let new = stride(from: 0, to: screenBytes, by: 4 * 45).map {
                    UInt32(littleEndian: screen.load(fromByteOffset: $0, as: UInt32.self)) & 0xf8f8f8
                }
                if new != colors {
                    (colors, lastChange) = (new, now)
                    let count = Set(new).count
                    if count > 1 { sawLogo = true }
                    // Apple's logo and the bar below it have far fewer colors than the Lock screen.
                    if count > 64 {
                        sawInterface = true
                        turnOff = delay.map { now.addingTimeInterval($0) }
                        return .wait
                    }
                }
            }
            // Before the Lock screen is ready, nothing listens to this.
            guard sawLogo, now >= lastChange.addingTimeInterval(10) else { return .wait }
            lastChange = now
            return .pressHome
        }
    }

    enum File {
        static let disk = "disk.img"
        static let tree = "devicetree.im4p"
        static let image = "kernel.img"
        static let start = "start.bin"
    }
    /// What the engine keeps of the memory for the picture
    private static let screenMemory: UInt64 = 128 << 20

    // MARK: Setting up

    /// Makes the files of a device in the folder at destination. work must be empty, and on the same volume. Without
    /// keepsFirmware, the firmware file is deleted as soon as it isn't needed any more, for its space.
    func setUp(
        _ entry: FirmwareEntry, ipsw: URL, keepsFirmware: Bool = true, parts: Parts, at destination: URL, work: URL, console: URL? = nil,
        showsSetupAssistant: Bool = false,
        progress: @escaping @Sendable (_ step: String, _ fraction: Double) -> Void,
        boot: (LightTouchDevices.Run) throws -> (exited: Bool, sawMarker: Bool)
    ) throws {
        progress("Reading the firmware", 0)
        let base = work.appendingPathComponent("device", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let archive = IPSWArchive(ipsw)
        let members = try components(of: archive)
        try archive.read(members.tree).write(to: base.appendingPathComponent(File.tree))
        do {
            // Later versions have parts of the system in images of their own.
            var more: [(image: URL, folder: String)] = []
            for (index, part) in members.more.enumerated() {
                let image = work.appendingPathComponent("system-\(index).dmg"), share = 0.1 / Double(members.more.count)
                try SystemDisk.extract(part.member, from: ipsw, to: image) {
                    progress("Unpacking the system", share * (Double(index) + $0))
                    return !Task.isCancelled
                }
                more.append((image, part.folder))
            }
            let begin = more.isEmpty ? 0.02 : 0.12
            progress("Making the disk", begin)
            let disk = try SystemDisk(ipsw: ipsw, member: members.system)
            let changes = try Data(contentsOf: parts.changes)
            if system >= 16 {
                try prepare16(disk, more: more, build: entry.build, changes: changes, hasSileo: parts.cydia != nil)
            } else {
                try prepareOld(disk, build: entry.build, changes: changes, hasSileo: parts.cydia != nil,
                               assistant: showsSetupAssistant)
            }
            if let cydia = parts.cydia {
                for program in try Tweaks.programs(system: system, list: disk.list, read: disk.read) {
                    guard let old = try? disk.read(program), let new = Tweaks.changed(old, system: system) else { continue }
                    try disk.replace(program, with: new)
                }
                try disk.unpack(Data(contentsOf: cydia, options: .alwaysMapped))
            }
            if !keepsFirmware { disk.deletesImages() }
            try disk.write(to: base.appendingPathComponent(File.disk), size: diskSize) {
                progress("Making the disk", begin + (0.7 - begin) * $0)
                return !Task.isCancelled
            }
            for part in more { try? FileManager.default.removeItem(at: part.image) }
        }
        try Task.checkCancellation()

        progress("Starting iOS for the first time", 0.7)
        // The one of the caller is still there when something goes wrong.
        let serial = console ?? work.appendingPathComponent("serial.log")
        let arguments = try arguments(base: base, changes: nil, parts: parts, serial: serial, work: work)
        let result = try boot(.init(arguments: arguments, serial: serial, powerdown: (marker: "\u{0}", delay: 25), timeout: 2400))
        guard result.sawMarker, result.exited else {
            let place = console.map { " What it wrote is in the Files app, in this app's folder: \($0.pathComponents.suffix(2).joined(separator: "/"))." }
            throw Failure((result.sawMarker ? "iOS did not turn off after its first start." : "iOS did not get to its Lock screen.") + (place ?? ""))
        }
        if let console { try? FileManager.default.removeItem(at: console) }
        if showsSetupAssistant { try Self.showSetupAssistant(on: base.appendingPathComponent(File.disk)) }

        let lock = try DeviceLock(json: [
            "format": 1, "board": entry.board, "build": entry.build, "product_type": entry.productType,
            "product_version": entry.version, "jailbroken": parts.cydia != nil
        ])
        try lock.data().write(to: base.appendingPathComponent(DeviceLock.fileName))
        try FileManager.default.moveItem(at: base, to: destination)
    }

    private typealias Members = (system: String, tree: String, more: [(member: String, folder: String)])

    /// Where the system and the device tree of this board are in the firmware file
    private func components(of archive: IPSWArchive) throws -> Members {
        let manifest = try PropertyListSerialization.propertyList(from: archive.read("BuildManifest.plist"), format: nil)
        let identities = (manifest as? [String: Any])?["BuildIdentities"] as? [[String: Any]] ?? []
        for identity in identities {
            guard ((identity["Info"] as? [String: Any])?["DeviceClass"] as? String)?.lowercased() == firmwareBoard,
                  let parts = identity["Manifest"] as? [String: Any],
                  let system = Self.path(of: "OS", in: parts), let tree = Self.path(of: "DeviceTree", in: parts) else { continue }
            let more = [("Cryptex1,SystemOS", "OS"), ("Cryptex1,AppOS", "App")].compactMap { part, folder in
                Self.path(of: part, in: parts).map { (member: $0, folder: "private/preboot/Cryptexes/" + folder) }
            }
            return (system, tree, more)
        }
        throw Failure("This firmware is not for the \(name).")
    }

    private static func path(of part: String, in manifest: [String: Any]) -> String? {
        ((manifest[part] as? [String: Any])?["Info"] as? [String: Any])?["Path"] as? String
    }

    /// Everything that is different from the system in the firmware
    private func prepareOld(_ disk: SystemDisk, build: String, changes: Data, hasSileo: Bool, assistant: Bool) throws {
        try prepare(disk, build: build)
        if system < 12 {
            // Depending on the country, there is either Videos or TV. A step of the first start removes the other one, and would
            // wait forever, as neither is installed the usual way.
            try disk.remove("private/var/staged_system_apps/Videos.app")
            try disk.remove("System/Library/DataClassMigrators/VideosMigrator.migrator")
        } else {
            // With this file, none of Apple's apps can be deleted. The step of the first start that installs them would ask the
            // App Store for each, and wait.
            try disk.put("System/Library/disableSystemAppDeletion", Data(), mode: 0o644)
            try disk.remove("System/Library/DataClassMigrators/SystemAppMigrator.migrator")
        }
        try installApps(on: disk)
        if system < 14 { // The later ones have none.
            try disk.replace("private/etc/fstab", with: Data("/dev/vblkroot0 / hfs rw 0 1\n".utf8))
        }
        let caches = "System/Library/Caches/com.apple.dyld"
        if system < 15 {
            try disk.changeCache("\(caches)/dyld_shared_cache_arm64", changes)
        } else {
            try disk.remove("\(caches)/dyld_shared_cache_arm64.symbols") // names for debuggers
            try disk.changeCaches(caches, changes)
        }
        if system < 13 {
            try disk.change("System/Library/Caches/com.apple.xpcd/xpcd_cache.dylib") {
                try Services.withoutUnusable($0, system: system, hasSileo: hasSileo, assistant: assistant)
            }
        } else {
            if system == 13 {
                // Apple signed the list of services, so it stays as it is. StartFiles turns some of them off. The program that
                // hands the list to launchd checks the signature, and then asks a service of Apple's kernel whether it trusts it.
                // The other versions have a boot argument against that question, launchd_unsecure_cache.
                try changeProgram("usr/libexec/launchd_cache_loader", on: disk, from: Self.asksForTrust, to: Self.goesOn)
                if hasSileo {
                    // A service that writes down what the kernel said before a crash, once after each start.
                    try disk.put(Services.StartOfSileo.program, Data("#!/usr/bin/sh\nexec /usr/bin/sh /usr/libexec/ios-qemu-start\n".utf8), mode: 0o755)
                }
            } else {
                // iOS mounts folders of the volumes that a real device starts from and has its factory's data on. It stops without them.
                try disk.makeFolder("private/preboot/\(Self.bootHash)/usr/standalone/firmware")
                try disk.makeFolder("private/var/hardware/FactoryData/System/Library/Caches/com.apple.factorydata")
                try changeServices(on: disk, jailbreak: hasSileo ? (system < 15 ? "" : "/var/jb") : nil)
            }
            // These are for a chip that keeps keys, and end whenever they start.
            let tokens = "System/Library/Frameworks/CryptoTokenKit.framework/PlugIns"
            for name in try disk.list(tokens) where ["setoken.appex", "secelemtoken.appex"].contains(name) { try disk.remove("\(tokens)/\(name)") }
            try usePlainPictures(on: disk, in: "Library/Wallpaper")
            if system >= 15 {
                try removeTests(from: disk)
                try usePlainStyles(on: disk)
            }
        }
        // It looks for Bluetooth that isn't there, and has the sound wait for it.
        try disk.remove((system < 15 ? "" : "System/") + "Library/Audio/Plug-Ins/HAL/BTAudioHALPlugin.driver")
        for (name, owner) in [("/Data", 0), ("/Shared", 0)] as [(String, UInt32)] {
            try disk.makeFolder("private/var/containers" + name, owner: owner)
        }
        try addNetwork(to: disk)
    }

    /// As in the device tree that make-tree.py makes, at chosen/boot-manifest-hash
    private static let bootHash = "5CBE36011D7D831515CDF1122A93FFCAD48B05E9194388AD12E9752A1AE4A5A0B934008B37985301041D7E086FFF5205"
    private static let asksForTrust: [UInt32] = [0x5000AD80, 0xD503201F, 0x940003AD] // adr x0, "AppleMobile…"; nop; bl _IOServiceMatching
    private static let goesOn: [UInt32] = [0xF9000BFA, 0xD000003B, 0x14000062] // str x26, [sp, #0x10]; adrp x27; b to the end of the question

    /// Puts other instructions into a program, at the only place that has the old ones, and makes the hashes in its signature again.
    private func changeProgram(_ path: String, on disk: SystemDisk, from old: [UInt32], to new: [UInt32]) throws {
        func bytes(_ code: [UInt32]) -> Data { code.reduce(into: Data()) { data, word in withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) } } }
        try disk.change(path) {
            var program = $0
            guard old.count == new.count, let place = program.range(of: bytes(old)) else { throw Failure("\(path) is not the expected one.") }
            program.replaceSubrange(place, with: bytes(new))
            guard program.withUnsafeMutableBytes({ i64_sign($0.baseAddress, $0.count) }) else { throw Failure("\(path) can't be signed.") }
            return program
        }
    }

    private func prepare16(_ disk: SystemDisk, more: [(image: URL, folder: String)], build: String, changes: Data, hasSileo: Bool) throws {
        try prepare(disk, build: build)
        // On a device, the parts of the system that are in images of their own appear in their places on the start.
        try disk.makeFolder("private/preboot/Cryptexes")
        let cache = "System/Library/Caches/com.apple.dyld"
        for part in more { try disk.attach(part.image, at: part.folder) }
        if let system = more.first?.folder {
            try disk.remove("\(system)/\(cache)/dyld_shared_cache_arm64.symbols") // names for debuggers
            try disk.changeCaches("\(system)/\(cache)", changes)
        }
        for part in more { try disk.nameAgain(part.folder, at: "") }
        try installApps(on: disk)
        try removeTests(from: disk)
        for folder in ["diagnostics", "uuidtext", "diagnostics/timesync"] {
            try disk.makeFolder("private/var/db/" + folder, owner: 272)
            try disk.put("private/var/db/\(folder)/.migrated", Data(), owner: 272, mode: 0o644)
        }

        try changeServices(on: disk, jailbreak: hasSileo ? "/var/jb" : nil)
        // They end whenever they start: voices, a wallpaper that only Metal can draw, and the sound's real driver.
        for part in [
            "System/Library/PrivateFrameworks/MacinTalk.framework/PlugIns/MacinTalkAUSP.appex",
            "System/Library/PrivateFrameworks/SiriTTSService.framework/PlugIns/SiriTTSSynthesizerAU.appex",
            "System/Library/PrivateFrameworks/TextToSpeechKonaSupport.framework/PlugIns/KonaSynthesizer.appex",
            "System/Library/CoreServices/AegirProxyApp.app/PlugIns/AegirPoster.appex",
            // This one looks for Bluetooth that isn't there, and has the sound wait for it.
            "System/Library/Audio/Plug-Ins/HAL/BTAudioHALPlugin.driver"
        ] { try disk.remove(part) }
        let media = "System/Library/Frameworks/MediaToolbox.framework"
        for folder in try disk.list(media).map({ "\(media)/\($0)" }) + [media] {
            let file = folder + "/SubServerConfiguration.plist"
            guard (try? disk.list(folder))?.contains("SubServerConfiguration.plist") == true else { continue }
            try disk.change(file) {
                var list = try PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] ?? [:]
                list["StartRecorderServer"] = false
                return try Self.plist(list, .xml)
            }
        }
        try usePlainStyles(on: disk)
        try usePlainPictures(on: disk, in: "Library/Wallpaper/Collections")
        if firmwareBoard != board { try fitScreen(of: disk) }
        // The Home screen and the page to its left start without widgets. It takes minutes to draw them all, after each
        // start, and the others wait for the weather. Apps from the second page take their places.
        let springBoard = "System/Library/CoreServices/SpringBoard.app"
        for name in try disk.list(springBoard) where name.hasPrefix("DefaultIconState") && name.hasSuffix(".plist") {
            try disk.change("\(springBoard)/\(name)") {
                guard var layout = try PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any],
                      var pages = layout["iconLists"] as? [[Any]], pages.count > 1 else { return $0 }
                pages[0].removeAll { ($0 as? [String: Any])?["iconLists"] == nil && $0 is [String: Any] }
                let room = height < 1200 ? 20 : 24
                let moving = min(max(room - pages[0].count, 0), pages[1].count)
                pages[0] += pages[1].prefix(moving)
                pages[1].removeFirst(moving)
                layout["iconLists"] = pages.filter { !$0.isEmpty }
                layout["today"] = [Any]()
                return try Self.plist(layout)
            }
        }
        // The lock screen's clock has such a matrix from code. This is Apple's own switch for its color alone.
        try disk.setPreferences(".GlobalPreferences", ["BSUIVibrancyEffectViewDisabled": true])
        try disk.setPreferences("com.apple.managedconfiguration.notbackedup", [
            "LockdownActivationIndicatesCloudConfigurationAvailable": false
        ])
        try addNetwork(to: disk)
    }

    /// What iOS 16 only has for the iPhone 8: wallpapers are for a size of the screen, and limits of memory for a device. Which
    /// files these are is known from https://github.com/pwnerblu/iphonese-ios16.
    private func fitScreen(of disk: SystemDisk) throws {
        let collections = "Library/Wallpaper/Collections", key = "logicalScreenClass"
        for collection in try disk.list(collections) where collection.hasSuffix(".wallpaperCollection") {
            let folder = "\(collections)/\(collection)/Wallpapers"
            for wallpaper in (try? disk.list(folder)) ?? [] where wallpaper.contains("375w-667h@2x") {
                try disk.change("\(folder)/\(wallpaper)/Wallpaper.plist") {
                    guard var about = try PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any], about[key] != nil else { return $0 }
                    about[key] = "\(width / Self.scale)w-\(height / Self.scale)h@2x~iphone"
                    return try Self.plist(about)
                }
            }
        }
        let limits = "System/Library/LaunchDaemons/com.apple.jetsamproperties."
        let name = board.dropLast(2).uppercased()
        if (try? disk.read("\(limits)\(name).plist")) == nil {
            try disk.put("\(limits)\(name).plist", disk.read(limits + "D20.plist"), mode: 0o644)
        }
    }

    /// A service that ends must not end the whole system, and some need parts of a real phone. From iOS 14 on, the list of them
    /// is a file of its own.
    /// - Parameter jailbreak: The folder with Sileo's tools, if they are there.
    private func changeServices(on disk: SystemDisk, jailbreak: String?) throws {
        try disk.change("System/Library/xpc/launchd.plist") {
            guard var list = try PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any],
                  var services = list["LaunchDaemons"] as? [String: [String: Any]] else {
                throw Failure("The list of iOS's services can't be read.")
            }
            // Programs of iOS 14 ask for Bluetooth again and again, without a pause, unless its service is there.
            let unusable = Set((["CommCenter", "driverkitd"] + (system < 16 ? [] : ["bluetoothd"])).map { "com.apple." + $0 })
            services = services.filter { !unusable.contains($0.value["Label"] as? String ?? "") }
            for name in services.keys { services[name]?["_PanicOnCrash"] = nil }
            if let jailbreak {
                services[Services.StartOfSileo.path] = Services.StartOfSileo.service(jailbreak: jailbreak)
            }
            list["LaunchDaemons"] = services
            return try Self.plist(list)
        }
    }

    /// The first start makes folders for each app and extension, one after the other, before anything is on the screen. Nearly a
    /// hundred are for the technicians of Apple.
    private func removeTests(from disk: SystemDisk) throws {
        try disk.remove("Applications/DiagnosticsService.app")
        let tests = "System/Library/PrivateFrameworks/DiagnosticExtensions.framework/PlugIns"
        for name in try disk.list(tests) where name.hasSuffix(".appex") { try disk.remove("\(tests)/\(name)") }
    }

    private func usePlainStyles(on disk: SystemDisk) throws {
        let materials = "System/Library/PrivateFrameworks/CoreMaterial.framework"
        for name in try disk.list(materials) where name.hasSuffix(".visualstyleset") || name.hasSuffix(".descendantstyleset") {
            if let plain = try PlainStyles.converted(disk.read("\(materials)/\(name)"), named: name) {
                try disk.replace("\(materials)/\(name)", with: plain)
            }
        }
    }

    /// The pictures of wallpapers are in folders of their own, which have further ones for layers in later versions.
    private func usePlainPictures(on disk: SystemDisk, in folder: String) throws {
        for name in (try? disk.list(folder)) ?? [] {
            let path = "\(folder)/\(name)"
            if name.lowercased().hasSuffix(".heic") {
                guard let png = try PlainPictures.png(disk.read(path)) else { continue }
                try disk.replace(path, with: png)
            } else {
                try usePlainPictures(on: disk, in: path)
            }
        }
    }

    /// It joins the network of the engine on its own, like one that somebody chose in Settings.
    private func addNetwork(to disk: SystemDisk) throws {
        let network: [String: Any] = [
            "SSID": Data("QEMU".utf8), "SSID_STR": "QEMU", "AP_MODE": 2, "enabled": true, "HIDDEN_NETWORK": false,
            "WiFiManagerKnownNetworksEventType": 1, "lastUpdated": Date(), "lastJoined": Date()
        ]
        try disk.makeFolder("private/var/preferences/SystemConfiguration")
        try disk.put("private/var/preferences/SystemConfiguration/com.apple.wifi.plist", Self.plist([
            "AllowEnable": 1, "JoinMode": "Automatic", "Version": 7, "List of known networks": [network]
        ] as [String: Any]), mode: 0o644)
    }

    /// The apps that the user can delete: a device installs them from this folder while it is set up.
    private func installApps(on disk: SystemDisk) throws {
        let folder = "private/var/staged_system_apps/"
        for app in try disk.list(folder) where app.hasSuffix(".app") {
            // As they aren't installed, iOS looks for their own libraries only among those of the system.
            if let libraries = try? disk.list(folder + app + "/Frameworks") {
                for library in libraries where library.hasSuffix(".framework") {
                    let place = "System/Library/Frameworks/" + library
                    try disk.makeFolder(place)
                    try disk.nameAgain(folder + app + "/Frameworks/" + library, at: place)
                }
            }
            try disk.move(folder + app, to: "Applications/" + app)
        }
    }

    /// Has the next start begin with Apple's setup assistant, as on a new iPhone. The first one goes without, since nobody is
    /// there then who could use it.
    static func showSetupAssistant(on disk: URL) throws {
        try HFSPlusJournal.replay(disk)
        let volume = try HFSPlusWriter(disk)
        for name in ["com.apple.purplebuddy", "com.apple.purplebuddy.notbackedup"] {
            let path = "private/var/mobile/Library/Preferences/\(name).plist"
            if try volume.item(at: path) != nil { try volume.put(plist([String: Any]()), at: path) }
        }
        try volume.close()
    }

    /// Whether the setup assistant still has to be finished on the device in these folders. Nothing may use it.
    static func hasAssistant(base: URL, changes: URL?) -> Bool {
        guard let disk = try? changes.map({ try Self.disk(base: base, changes: $0) }) ?? base.appendingPathComponent(File.disk),
              (try? HFSPlusJournal.replay(disk)) != nil, let volume = try? HFSPlusWriter(disk),
              let list = volume.plist(at: "private/var/mobile/Library/Preferences/com.apple.purplebuddy.plist") else { return false }
        return list["SetupDone"] as? Bool != true
    }

    /// What is the same for all versions
    private func prepare(_ disk: SystemDisk, build: String) throws {
        for name in try disk.list("") where [".fseventsd", ".Trashes", ".ba", ".mb"].contains(name) || name.hasPrefix(".HFS+") {
            try disk.remove(name)
        }
        // The keys for the data of the user. There is no chip that could keep them.
        try disk.makeFolder("private/var/keybags", mode: 0o700)
        try disk.put("private/var/keybags/systembag.kb", Self.plist(["KeyBagKeys": Data("SWEET".utf8)], .xml), mode: 0o600)
        for (name, owner) in [("", 0), ("/Bundle", 33), ("/Data/System", 0), ("/Shared/SystemGroup", 0), ("/Temp", 0)] as [(String, UInt32)] {
            try disk.makeFolder("private/var/containers" + name, owner: owner)
        }
        // For the status bar, see StartFiles
        try disk.makeFolder("private/var/mobile/Library/SpringBoard", owner: 501)

        // The first start is not an update, and doesn't lead through the setup assistant.
        try disk.setPreferences("com.apple.migration", [
            "LastSystemVersion": build,
            "DMUserDataDisposition": ["SyntheticDidUpgrade": false, "buildVersion": build] as [String: Any]
        ])
        try disk.setPreferences("com.apple.springboard", [
            "SBLastSystemVersion": build, "BKNoWatchdogs": true, "MCForceShowCloudConfigurationUI": false,
            "FBLaunchWatchdogExceptions": ["com.apple.purplebuddy": 100.0]
        ])
        try disk.setPreferences("com.apple.purplebuddy", [
            "SetupDone": true, "SetupFinishedAllSteps": true, "SetupVersion": 11, "ForceNoBuddy": true, "daemonizeNeedsToRun": false
        ])
        let assistants = ["Diagnostics", "HSA2", "KeychainSync", "Mesa", "Payment", "Standard"].map { "ShouldRun\($0)MiniBuddy" }
        try disk.setPreferences(
            "com.apple.purplebuddy.notbackedup",
            Dictionary(uniqueKeysWithValues: (assistants + ["SilentICDPUpgrade"]).map { ($0, false) }))
    }

    static func plist(_ value: Any, _ format: PropertyListSerialization.PropertyListFormat = .binary) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: value, format: format, options: 0)
    }

    // MARK: Starting

    /// Makes these changes to iOS's libraries on the disk in the folder, if there is one. Nothing may use it.
    func renewLibraries(in folder: URL, _ changes: Data) throws {
        let disk = folder.appendingPathComponent(File.disk)
        guard FileManager.default.fileExists(atPath: disk.path) else { return }
        _ = changes.withUnsafeBytes { i64_renew_cache(disk.path, $0.baseAddress, $0.count) }
    }

    /// The disk with what the device has saved. It is a copy of the one in base.
    static func disk(base: URL, changes: URL) throws -> URL {
        let manager = FileManager.default
        let own = changes.appendingPathComponent(File.disk)
        guard !manager.fileExists(atPath: own.path) else { return own }
        // Both share their contents until one of them changes, as the volumes of iOS can do that.
        try manager.createDirectory(at: changes, withIntermediateDirectories: true)
        let copy = changes.appendingPathComponent(File.disk + ".new")
        try? manager.removeItem(at: copy)
        try manager.copyItem(at: base.appendingPathComponent(File.disk), to: copy)
        try manager.moveItem(at: copy, to: own)
        return own
    }

    /// From iOS 15 on, mount asks Apple's file system for the disk that the device started from. That isn't there, and it asks
    /// 24 times in each start, with a second of sleep after each. Without the sleep, it knows at once that it isn't there.
    /// Nothing may use the disk.
    static func mountWithoutWaiting(_ disk: URL) throws {
        try HFSPlusJournal.replay(disk)
        let volume = try HFSPlusWriter(disk), path = "sbin/mount"
        var program = try volume.contents(at: path)
        let isChanged = program.withUnsafeMutableBytes { bytes -> Bool in
            func word(_ i: Int) -> UInt32 { UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt32.self)) }
            // mov w0, #1; bl _sleep; cmp w…, #2; b.lo
            let places = stride(from: 0, to: bytes.count & ~3 - 16, by: 4).filter {
                word($0) == 0x52800020 && word($0 + 4) >> 26 == 0x25 && word($0 + 8) & 0xFFFFFC1F == 0x7100081F && word($0 + 12) & 0xFF00001F == 0x54000003
            }
            guard places.count == 1 else { return false }
            bytes.storeBytes(of: UInt32(0x52800000).littleEndian, toByteOffset: places[0], as: UInt32.self)
            return i64_sign(bytes.baseAddress, bytes.count)
        }
        guard isChanged else { return }
        try volume.put(program, at: path)
        try volume.close()
    }

    /// The arguments that start the device in the folder at base. What it saves goes to the folder at changes, or to the
    /// base itself without one. work is for files that this start needs.
    func arguments(
        base: URL, changes: URL?, parts: Parts, serial: URL, work: URL, processors: Int = 4,
        files: StartFiles? = nil
    ) throws -> [String] {
        let manager = FileManager.default
        let disk = try changes.map { try Self.disk(base: base, changes: $0) } ?? base.appendingPathComponent(File.disk)
        // Earlier versions of the app made smaller ones. The device uses one that can't grow as it is.
        if !i64_grow(disk.path, diskSize, nil, 0), (try? HFSPlusJournal.replay(disk)) != nil {
            _ = i64_grow(disk.path, diskSize, nil, 0)
        }
        if system >= 15 { try? Self.mountWithoutWaiting(disk) }
        let image = work.appendingPathComponent(File.image), start = work.appendingPathComponent(File.start)
        try manager.createDirectory(at: work, withIntermediateDirectories: true)
        let line = bootArguments(processors: processors)
        var files = files ?? StartFiles(system: system, cellular: Cellular(), symbol: .wiFi)
        if let sound = parts.sound, let info = parts.soundInfo {
            try files.addSound(Data(contentsOf: sound), info: Data(contentsOf: info))
        }
        let kernel = try Data(contentsOf: parts.kernel, options: .alwaysMapped), tree = try Data(contentsOf: parts.tree)
        let appleTree = try Data(contentsOf: base.appendingPathComponent(File.tree))
        var message = [CChar](repeating: 0, count: 256)
        var address: UInt64 = 0, entry: UInt64 = 0
        let isDone = kernel.withUnsafeBytes { kernel in
            tree.withUnsafeBytes { tree in
                appleTree.withUnsafeBytes { appleTree in files.data.withUnsafeBytes {
                    i64_boot_files(kernel.baseAddress, kernel.count, tree.baseAddress, tree.count, appleTree.baseAddress, appleTree.count,
                                   line, $0.baseAddress, $0.count, memory, image.path, start.path, &address, &entry, &message, message.count)
                } }
            }
        }
        guard isDone else { throw Failure("iOS can't be started: \(String(cString: message)).") }
        func hex(_ number: UInt64) -> String { "0x" + String(number, radix: 16) }
        return [
            "qemu-system-aarch64", "-M", "virt,gic-version=3", "-cpu", "cortex-a76", "-smp", String(processors),
            "-m", "\((memory + Self.screenMemory) >> 20)M", "-accel", "tcg,thread=multi,split-wx=on,tb-size=\(engine_code_size() >> 20)",
            "-display", "none", "-monitor", "none", "-parallel", "none", "-serial", "file:" + serial.path, "-nic", "none",
            "-no-reboot", "-device", "ramfb", "-device", "virtio-keyboard-device", "-device", "virtio-tablet-device",
            "-device", "virt-gles", "-global", "virtio-mmio.force-legacy=false",
            "-netdev", "user,id=net0,lan=off", "-device", "virtio-net-device,netdev=net0",
            "-drive", "file=\(Self.escaped(disk)),if=none,id=root,cache=writeback,format=raw,discard=unmap",
            "-device", "virtio-blk-device,drive=root",
            "-device", "loader,file=\(Self.escaped(image)),addr=\(hex(address)),force-raw=on",
            "-device", "loader,file=\(Self.escaped(start)),addr=\(hex(entry)),force-raw=on",
            "-device", "loader,addr=\(hex(entry)),cpu-num=0"
        ]
    }

    /// What Apple's boot loader would tell the kernel, and the settings of the kernel for this machine
    private func bootArguments(processors: Int) -> String {
        """
            debug=0xc serial=3 cpus=\(processors) keepsyms=1 -enable_kprintf_spam -noprogress rd=vblkroot0 vblkrw=1 rootrw=1 \
            unentitled_ios_sim_launch=1 ignition_level=1 wdt_test=no_user_checkin launchd_unsecure_cache=1 wdt=-1 \
            launchd_disable_all_timeouts=1 sweetfb_hz=60 sweetfb_noconsole=1 sweetfb_keepon=1 sweetsample=- sweettop=60000 \
            maxmem=\(memory >> 20)\(system < 16 ? " \(oldUserland)" : "")
            """
    }

    /// For a system that is older than the kernel. backboardd of iOS 11 ends when there is a sensor of the light around the phone,
    /// and only that of iOS 16 waits for one.
    private var oldUserland: String {
        "old_userland=\(system) ipc_control_port_options=0 reply_port_semantics=0 task_exc_guard_default=0 sweetals=0 -disable_aslr"
    }

    /// A path for an option of the engine, where a comma starts the next option
    private static func escaped(_ file: URL) -> String { file.path.replacingOccurrences(of: ",", with: ",,") }
}

/// The system of a firmware file, while the app changes it and writes it to a disk: engine/ios64/disk
final class SystemDisk {
    private typealias Failure = LightTouchDevices.Failure
    private let disk: OpaquePointer

    init(ipsw: URL, member: String) throws {
        var offset: UInt64 = 0, length: UInt64 = 0
        guard i64_stored_member(ipsw.path, member, &offset, &length) else { throw Failure("The firmware file has no \(member).") }
        var message = [CChar](repeating: 0, count: 256)
        guard let disk = i64_open(ipsw.path, offset, length, &message, message.count) else {
            throw Failure("The system in the firmware can't be read: \(String(cString: message)).")
        }
        self.disk = disk
    }

    deinit { i64_close(disk) }

    /// Unpacks a file of the firmware that isn't stored as it is.
    static func extract(_ member: String, from ipsw: URL, to file: URL, progress: @escaping (Double) -> Bool) throws {
        let isDone = withProgress(progress) { i64_extract_member(ipsw.path, member, file.path, $0, $1) }
        try Task.checkCancellation()
        guard isDone else { throw Failure("The firmware file's \(member) can't be unpacked.") }
    }

    /// Adds the contents of one more image as a new folder.
    func attach(_ image: URL, at folder: String) throws { try check(i64_attach(disk, image.path, 0, 0, folder)) }

    /// Lets write delete the files that the system comes from when it is done with them.
    func deletesImages() { i64_consume(disk) }

    /// Gives all files below a folder a second name in another, where there isn't one already.
    func nameAgain(_ folder: String, at other: String) throws { try check(i64_name_again(disk, folder, other)) }

    func move(_ path: String, to other: String) throws { try check(i64_move(disk, path, other)) }

    private func check(_ isDone: Bool) throws {
        guard isDone else { throw Failure("The system can't be changed: \(String(cString: i64_error(disk))).") }
    }

    func list(_ folder: String) throws -> [String] {
        var count = 0
        guard let names = i64_list(disk, folder, &count) else { throw Failure(String(cString: i64_error(disk))) }
        defer { free(names) }
        var name = names
        return (0..<count).map { _ in
            defer { name += strlen(name) + 1 }
            return String(cString: name)
        }
    }

    func read(_ path: String) throws -> Data {
        var size = 0
        guard let contents = i64_read(disk, path, &size) else { throw Failure(String(cString: i64_error(disk))) }
        return Data(bytesNoCopy: contents, count: size, deallocator: .free)
    }

    func remove(_ path: String) throws { try check(i64_remove(disk, path)) }

    func makeFolder(_ path: String, owner: UInt32 = 0, mode: UInt16 = 0o755) throws {
        try check(i64_make_folder(disk, path, owner, owner, mode))
    }

    func put(_ path: String, _ contents: Data, owner: UInt32 = 0, group: UInt32? = nil, mode: UInt16) throws {
        try check(contents.withUnsafeBytes {
            i64_put(disk, path, $0.baseAddress, $0.count, owner, group ?? owner, mode | UInt16(S_IFREG))
        })
    }

    /// Gives a file other contents, which stays as it is otherwise.
    func replace(_ path: String, with contents: Data) throws {
        var info = i64_info()
        try check(i64_stat(disk, path, &info))
        try put(path, contents, owner: info.uid, group: info.gid, mode: info.mode & 0o7777)
    }

    func change(_ path: String, _ change: (Data) throws -> Data) throws { try replace(path, with: change(read(path))) }

    func changeCache(_ path: String, _ changes: Data) throws {
        try check(changes.withUnsafeBytes { i64_change_cache(disk, path, $0.baseAddress, $0.count) })
    }

    func changeCaches(_ folder: String, _ changes: Data) throws {
        try check(changes.withUnsafeBytes { i64_change_caches(disk, folder, $0.baseAddress, $0.count) })
    }

    func unpack(_ archive: Data) throws {
        try check(archive.withUnsafeBytes { i64_unpack(disk, $0.baseAddress, $0.count) })
    }

    /// Adds values to the settings of the user.
    func setPreferences(_ name: String, _ values: [String: Any]) throws {
        let folder = "private/var/mobile/Library/Preferences", file = "\(folder)/\(name).plist"
        try makeFolder(folder, owner: 501)
        var settings: [String: Any] = [:]
        if try list(folder).contains("\(name).plist") {
            settings = try PropertyListSerialization.propertyList(from: read(file), format: nil) as? [String: Any] ?? [:]
        }
        settings.merge(values) { $1 }
        try put(file, VirtualPhone.plist(settings), owner: 501, mode: 0o600)
    }

    func write(to file: URL, size: UInt64, progress: @escaping (Double) -> Bool) throws {
        let isDone = Self.withProgress(progress) { report, context in
            i64_write(disk, file.path, size, { name, out, room in
                // The volume wants letters and their accents apart.
                let units = Array(String(cString: name!).decomposedStringWithCanonicalMapping.utf16)
                guard units.count <= room else { return 0 }
                for (index, unit) in units.enumerated() { out![index] = unit }
                return units.count
            }, report, context, nil)
        }
        try Task.checkCancellation()
        try check(isDone)
    }

    private static func withProgress(
        _ progress: @escaping (Double) -> Bool, _ body: (i64_progress, UnsafeMutableRawPointer) -> Bool
    ) -> Bool {
        final class Box {
            let progress: (Double) -> Bool
            init(_ progress: @escaping (Double) -> Bool) { self.progress = progress }
        }
        let box = Box(progress)
        return withExtendedLifetime(box) {
            body({ context, fraction in Unmanaged<Box>.fromOpaque(context!).takeUnretainedValue().progress(fraction) },
                 Unmanaged.passUnretained(box).toOpaque())
        }
    }
}

/// The list of all services that iOS starts. It is a property list in a library, which has a signature.
enum Services {
    private typealias Failure = LightTouchDevices.Failure

    /// They need parts of a real phone, or servers of Apple, and would only be started again and again.
    private static let unusable = Set("""
        BTServer.avrcp BTServer.cloudpairing BTServer.le BTServer.map BTServer.pbap BlueTool CallHistorySyncHelper CommCenter \
        CommCenterMobileHelper CommCenterRootHelper DMHelper DumpBasebandCrash DumpPanic IOAccelMemoryInfoCollector MobileInternetSharing \
        NPKCompanionAgent OTACrashCopier OTATaskingAgent ProxiedCrashCopier.ProxyingDevice ReportCrash SepUpdateTimer \
        WirelessRadioManager absd accessoryd addressbooksyncd adid aggregated aggregated.addaily analyticsd assetsd.nebulad \
        bluetoothd assistant_cdmd assistant_service assistantd awdd carkitd cloudphotod cmfsyncagent companion_proxy companionappd \
        companioncamerad companionfindlocallyd companionmessagesd coresymbolicationd crash_mover crashreportcopymobile \
        devicecheckd diagnosticextensionsd dprivacyd eventkitsyncd fairplayd.H2 fdrhelper hangreporter hangtracerd healthd homed \
        iap2d iapauthd iapd icloud.findmydeviced icloud.fmfd icloud.fmflocatord idsfoundation.IDSRemoteURLConnectionAgent \
        iomfb_bics_daemon iosdiagnosticsd magicswitchd.companion mediaanalysisd midiserver mobile.softwareupdated \
        mobilestoredemod mobilestoredemodhelper nand_task_scheduler nanoappregistryd nanobackupd nanomapscd \
        nanomediaremotelinkagent nanonewscd nanophone nanoregistryd nanoregistrylaunchd nanosystemsettingsd \
        nanotimekitcompaniond nanoweatherprefsd nfcd nlcd nptocompaniond pairedsyncd pairedunlockd parsecd passd photoanalysisd \
        pluginkit.pkreporter powerlogHelperd racoon resourcegrabberd reversetemplated revisiond rtcreportingd \
        screensharingserver seld signpost.signpost_reporter siriknowledged softwareupdateservicesd sosd spindump \
        streaming_zip_conduit subridged suggestd sysdiagnose sysdiagnose_helper systemstats.microstackshot_periodic tailspind \
        usb.networking.addNetworkInterface voiced voicemail.vmd wcd wifi.hostapd wifi.wapic wifiFirmwareLoader \
        PerfPowerServicesExtended ReportMemoryException ap.adprivacyd ap.adservicesd coreidvd ndoagent parsec-fbf sidecar-relay \
        tvremoted
        """.split(separator: " ").map { "com.apple." + $0 })

    /// More of them in iOS 15 and 16, and those that learn from what somebody does, which keep a slow phone busy.
    private static let unusable16 = unusable.union("""
        BluetoothUIService CarPlayApp PassbookUISceneService RemoteManagementAgent SensorKitALSHelper SyncAgent \
        ThreadCommissionerService abm-helper accessibility.heard accessoryupdaterd activityawardsd announced anomalydetectiond \
        applecamerad arkitd batteryintelligenced betaenrollmentd biometrickitd.pearl bluetoothuserd brook.brookcompaniond \
        checkerboard checkerboardd cloudpaird companionauthd corerepaird corespeechd dietapplecamerad dietappleh13camerad \
        dt.remotepairingdeviced facemetricsd factory.NFQRCoded fairplaydeviceidentityd financed fitcore fitcore.session \
        fitnesscoachingd fusiond gpsd healthappd healthrecordsd heard icloud.searchpartyd idcredd inboxupdaterd \
        intelligenceplatformd iomfb_fdr_loader ioupsd knowledgeconstructiond livetranscriptionui mediaanalysisd.service \
        merchantd metrickitd mlmodelingd mlruntimed mobilerepaird momentsd nand.aspcarry nanoprefsyncd.2 naturallanguaged \
        nearbyd nfrestore osanalytics.osanalyticshelper ospredictiond peakpowermanagerd perfdiagsselfenabled powerdatad \
        proactiveeventtrackerd proximitycontrold relatived relevanced retimerd safetyalertsd schooltimed sensorkitd seserviced \
        shazamd siriactionsd siriinferenced sirittsd softposreaderd speechmodeltrainingd sportsd spotlightknowledged \
        storagedatad symptomsd-diag terminusd triald usbsmartcardreaderd watchpresenced wifianalyticsd wifip2pd
        """.split(separator: " ").map { "com.apple." + $0 })

    /// Those that work for minutes after each start for things that need Apple's servers, other devices, or a phone that is used
    /// for weeks. The first one draws all widgets, whether they are shown or not.
    private static let widgets16 = "com.apple.chronod"
    private static let busy16 = Set("""
        ScreenTimeAgent StatusKitAgent UsageTrackingAgent amsengagementd ap.promotedcontentd appconduitd askpermissiond backupd \
        biomesyncd cloudsettingssyncagent duetexpertd familynotification gamed icloudsubscriptionoptimizerd liveactivitiesd \
        mediastream.mstreamd progressd rapportd routined securityuploadd sociallayerd tipsd transparencyStaticKey \
        transparencyd wifivelocityd
        """.split(separator: " ").map { "com.apple." + $0 })

    /// They make iOS 15 and 16 busy for longer after each start, for iCloud, TV providers, organizations that manage phones, and
    /// computers that sync. Not sleepd: the service for alarms asks for it again and again, without a pause. The second half
    /// looks for work to do once the device is there: dasd starts other programs for it, Calendar and Mail among them, and the
    /// others learn people's habits, or sign in to iMessage and iCloud. Without them, a start takes a quarter less work. Not
    /// contextstored, coreduetd and biomed: the Home screen waits for them.
    private static let busyAtStart16 = Set("""
        Maps.mapspushd Safari.passwordbreachd SafariBookmarksSyncAgent WebBookmarks.webbookmarksd accessibility.axassetsd atc \
        avatarsd bookassetd cloudd dmd familycircled ind maps.destinationd networkserviceproxy privacyaccountingd \
        remotemanagementd syncdefaultsd videosubscriptionsd watchlistd \
        PowerUIAgent amsaccountsd cdpd ckdiscretionaryd dasd followupd identityservicesd imagent itunescloudd linkd matd navd \
        peopled ptpd symptomsd symptomsd.helper tzlinkd
        """.split(separator: " ").map { "com.apple." + $0 })

    /// configd of iOS 13 ends again and again without the first two, and others ask for the last two all the time.
    private static let neededBefore15 = Set(["symptomsd", "symptomsd.helper", "identityservicesd", "imagent"].map { "com.apple." + $0 })

    /// The setup assistant asks these whether its pages for updates, Screen Time, Siri, Apple Pay and Find My are needed. It
    /// waits for the answer forever. Siri asks the last one again and again, without a pause, unless it is there.
    private static let neededByAssistant = Set("""
        softwareupdateservicesd mobile.softwareupdated ScreenTimeAgent UsageTrackingAgent icloud.findmydeviced passd seld nfcd \
        assistantd assistant_service rapportd
        """.split(separator: " ").map { "com.apple." + $0 })

    /// The file with which launchd leaves out services, from iOS 13 on. It counts for devices that were set up before, too.
    /// assistant is whether the setup assistant comes, which needs more of them. The next start is without these again.
    static func disabled(system: Int, widgets: Bool, assistant: Bool) -> Data {
        var labels = unusable16
        if system < 16 {
            // The first one ends again and again without a chip that restarts a phone that hangs, and the second one ends because
            // there is nothing to report. The last one asks for its lists again at once when it doesn't get them.
            labels = (system < 15 ? unusable : unusable16).union(["watchdogd", "osanalytics.osanalyticshelper", "mobileassetd"].map { "com.apple." + $0 })
            labels.remove("com.apple.DumpPanic")
            // sharingd and mediaserverd ask for it again and again, without a pause, unless it is there. On iOS 14, it ends
            // every ten seconds, and the setup assistant waits for it if it comes back.
            if system < 15, !assistant || system == 13 { labels.remove("com.apple.bluetoothd") }
        }
        labels.formUnion(busy16)
        if !assistant { labels.formUnion(system < 15 ? busyAtStart16.subtracting(neededBefore15) : busyAtStart16) }
        if !widgets, system != 13 { labels.insert(widgets16) }
        labels.subtract(neededFrom12)
        if assistant { labels.subtract(neededByAssistant) }
        return (try? VirtualPhone.plist(Dictionary(uniqueKeysWithValues: labels.map { ($0, true) }), .xml)) ?? Data()
    }

    /// The service for dictation isn't there to write down the languages for it. Without that list, UIKit looks for it again and
    /// again wherever a search field is, as in Spotlight, which keeps a processor busy.
    static let noDictation = (try? VirtualPhone.plist(["Assistant Enabled": false, "Dictation Enabled": false,
                                                       "Offline Dictation Status": [String: Any]()] as [String: Any])) ?? Data()

    /// Reduce Transparency and Reduce Motion. Each blurred background takes a new buffer and several more steps for each picture.
    static let lessToDraw = (try? VirtualPhone.plist(["EnhancedBackgroundContrastEnabled": true, "ReduceMotionEnabled": true])) ?? Data()
    /// In the place of the former: what the device's own settings say counts.
    static let asChosen = (try? VirtualPhone.plist([String: Any]())) ?? Data()

    /// The location service of iOS 12 and the Clock of iOS 16 wait for the registry of watches.
    private static let neededFrom12 = Set(["com.apple.nanoregistryd", "com.apple.nanoregistrylaunchd"])

    /// Runs the script that make-sileo.py adds. It sets up the tools, and starts the services of packages.
    enum StartOfSileo {
        static let path = "/System/Library/LaunchDaemons/ios-qemu.start.plist"
        /// Where the list of services can't change, the script takes the place of this program.
        static let program = "System/Library/CoreServices/DumpPanic"
        static func service(jailbreak: String) -> [String: Any] {
            ["Label": "ios-qemu.start", "RunAtLoad": true, "UserName": "root", "AbandonProcessGroup": true,
             "ProgramArguments": ["/usr/bin/sh", "/usr/libexec/ios-qemu-start"].map { jailbreak + $0 }]
        }
    }

    static func withoutUnusable(_ library: Data, system: Int, hasSileo: Bool, assistant: Bool) throws -> Data {
        let unusable = unusable.subtracting(system < 12 ? [] : neededFrom12).subtracting(assistant ? neededByAssistant : [])
        return try changed(library) { list, services in
            for (path, service) in list.members(of: services) {
                guard let label = list.value("Label", of: service).flatMap(list.string) else { continue }
                if unusable.contains(label) {
                    list.remove(path, from: services)
                } else if ["com.apple.SpringBoard", "com.apple.backboardd"].contains(label) {
                    // CoreImage gets no shaders of its own from the emulated graphics.
                    let environment = list.value("EnvironmentVariables", of: service) ?? list.addDictionary()
                    for name in ["CI_USE_SW", "CI_ENABLE_CL_CPU"] { list.set(name, of: environment, to: list.add("1")) }
                    list.set("EnvironmentVariables", of: service, to: environment)
                }
            }
            if hasSileo { addStartOfSileo(to: &list, services) }
            return true
        } ?? library
    }

    /// The list of a device that is set up, with the script for each start, or nil if it has that
    static func withStartOfSileo(_ library: Data) throws -> Data? {
        try changed(library) { list, services in
            guard list.value(StartOfSileo.path, of: services) == nil else { return false }
            addStartOfSileo(to: &list, services)
            return true
        }
    }

    private static func addStartOfSileo(to list: inout PropertyListEditor, _ services: Int) {
        let service = list.addDictionary()
        for (name, value) in StartOfSileo.service(jailbreak: "") {
            let object = switch value {
            case let text as String: list.add(text)
            case let texts as [String]: list.add(texts)
            default: list.add(true)
            }
            list.set(name, of: service, to: object)
        }
        list.set(StartOfSileo.path, of: services, to: service)
    }

    /// The library with the list of services (up to iOS 12) after a change to it, or nil if there was none
    private static func changed(_ library: Data, _ change: (inout PropertyListEditor, Int) -> Bool) throws -> Data? {
        var library = library
        var offset = 0, size = 0
        guard library.withUnsafeBytes({ i64_section($0.baseAddress, $0.count, "__xpcd_cache", &offset, &size) }),
              var list = PropertyListEditor(library.subdata(in: offset..<offset + size)),
              let services = list.value("LaunchDaemons", of: list.top) else {
            throw Failure("The list of iOS's services can't be read.")
        }
        guard change(&list, services) else { return nil }
        guard let changed = list.data(filling: size) else { throw Failure("The list of iOS's services has become too long.") }
        library.replaceSubrange(offset..<offset + size, with: changed)
        guard library.withUnsafeMutableBytes({ i64_sign($0.baseAddress, $0.count) }) else {
            throw Failure("The list of iOS's services can't be signed.")
        }
        return library
    }
}

/// Changes a binary property list, and leaves what it doesn't change as it is, down to the bytes of each value.
struct PropertyListEditor {
    private enum Object {
        case value([UInt8])
        /// An array or a set: its kind, and its members
        case list(UInt8, [Int])
        case dictionary([(key: Int, value: Int)])
    }

    private var objects: [Object] = []
    let top: Int

    init?(_ list: Data) {
        let bytes = [UInt8](list)
        func number(_ at: Int, _ size: Int) -> Int? {
            guard at >= 0, (1...8).contains(size), at + size <= bytes.count else { return nil }
            return bytes[at..<at + size].reduce(0) { $0 << 8 | UInt64($1) }.nonnegative
        }
        let end = bytes.count - 32
        guard end > 8, bytes.starts(with: Array("bplist00".utf8)),
              let count = number(end + 8, 8), let top = number(end + 16, 8), let table = number(end + 24, 8),
              count > 0, count <= end, table <= end, top < count else { return nil }
        let (offsetSize, referenceSize) = (Int(bytes[end + 6]), Int(bytes[end + 7]))
        for index in 0..<count {
            guard let at = number(table + index * offsetSize, offsetSize), at < end else { return nil }
            let kind = bytes[at] >> 4
            var length = Int(bytes[at] & 15), start = at + 1
            if length == 15, kind >= 4 {
                guard start < end, bytes[start] >> 4 == 1, let long = number(start + 1, 1 << Int(bytes[start] & 15)),
                      long <= end else { return nil }
                length = long
                start += 1 + 1 << Int(bytes[start] & 15)
            }
            func references(_ from: Int) -> [Int]? {
                var found: [Int] = []
                for index in from..<from + length {
                    guard let object = number(start + index * referenceSize, referenceSize), object < count else { return nil }
                    found.append(object)
                }
                return found
            }
            switch kind {
            case 0xa, 0xb, 0xc:
                guard let members = references(0) else { return nil }
                objects.append(.list(kind, members))
            case 0xd:
                guard let keys = references(0), let values = references(length) else { return nil }
                objects.append(.dictionary(zip(keys, values).map { (key: $0, value: $1) }))
            default:
                let size = switch kind {
                case 0: 0
                case 1, 2, 3: 1 << length
                case 6: length * 2
                case 8: length + 1
                default: length
                }
                guard start + size <= end else { return nil }
                objects.append(.value(Array(bytes[at..<start + size])))
            }
        }
        self.top = top
    }

    /// The text of a value, if it is one with only ASCII in it
    func string(_ object: Int) -> String? {
        guard case .value(let bytes) = objects[object], bytes[0] >> 4 == 5 else { return nil }
        var start = 1
        if bytes[0] & 15 == 15 { start += 1 + 1 << Int(bytes[1] & 15) }
        return String(decoding: bytes[start...], as: UTF8.self)
    }

    func members(of dictionary: Int) -> [(name: String, value: Int)] {
        guard case .dictionary(let members) = objects[dictionary] else { return [] }
        return members.compactMap { member in string(member.key).map { (name: $0, value: member.value) } }
    }

    func value(_ name: String, of dictionary: Int) -> Int? {
        members(of: dictionary).first { $0.name == name }?.value
    }

    mutating func remove(_ name: String, from dictionary: Int) {
        guard case .dictionary(let members) = objects[dictionary] else { return }
        objects[dictionary] = .dictionary(members.filter { string($0.key) != name })
    }

    mutating func set(_ name: String, of dictionary: Int, to value: Int) {
        guard case .dictionary(var members) = objects[dictionary] else { return }
        if let index = members.firstIndex(where: { string($0.key) == name }) {
            members[index].value = value
        } else {
            members.append((key: add(name), value: value))
        }
        objects[dictionary] = .dictionary(members)
    }

    /// Adds a short ASCII text, or finds it.
    mutating func add(_ text: String) -> Int { add(Self.head(5, text.utf8.count) + Array(text.utf8)) }

    mutating func add(_ flag: Bool) -> Int { add([flag ? 9 : 8]) }

    mutating func add(_ texts: [String]) -> Int {
        let members = texts.map { add($0) }
        objects.append(.list(0xa, members))
        return objects.count - 1
    }

    private mutating func add(_ bytes: [UInt8]) -> Int {
        for (index, object) in objects.enumerated() {
            if case .value(bytes) = object { return index }
        }
        objects.append(.value(bytes))
        return objects.count - 1
    }

    mutating func addDictionary() -> Int {
        objects.append(.dictionary([]))
        return objects.count - 1
    }

    /// The first bytes of a value that has a length
    private static func head(_ kind: UInt8, _ length: Int) -> [UInt8] {
        if length < 15 { return [kind << 4 | UInt8(length)] }
        let size = length < 1 << 8 ? 0 : length < 1 << 16 ? 1 : 2
        return [kind << 4 | 15, 0x10 | UInt8(size)] + big(length, 1 << size)
    }

    private static func big(_ number: Int, _ size: Int) -> [UInt8] {
        (0..<size).reversed().map { UInt8(truncatingIfNeeded: number >> ($0 * 8)) }
    }

    /// The list with all that is still used, or nil if it needs more than this many bytes
    func data(filling size: Int) -> Data? {
        // What a list has in it comes after it, as in Apple's lists.
        var order = [top], place = [top: 0], next = 0
        while next < order.count {
            let inside: [Int] = switch objects[order[next]] {
            case .value: []
            case .list(_, let members): members
            case .dictionary(let members): members.map(\.key) + members.map(\.value)
            }
            for object in inside where place[object] == nil {
                place[object] = order.count
                order.append(object)
            }
            next += 1
        }
        let referenceSize = order.count <= 1 << 8 ? 1 : order.count <= 1 << 16 ? 2 : 4
        func references(_ objects: [Int]) -> [UInt8] { objects.flatMap { Self.big(place[$0] ?? 0, referenceSize) } }
        var bytes = Array("bplist00".utf8), offsets: [Int] = []
        for object in order {
            offsets.append(bytes.count)
            switch objects[object] {
            case .value(let value): bytes += value
            case .list(let kind, let members): bytes += Self.head(kind, members.count) + references(members)
            case .dictionary(let members):
                bytes += Self.head(0xd, members.count) + references(members.map(\.key) + members.map(\.value))
            }
        }
        let offsetSize = size < 1 << 16 ? 2 : size < 1 << 24 ? 3 : 4
        let space = size - bytes.count - offsets.count * offsetSize - 32
        guard space >= 0 else { return nil }
        // Nothing points at the space between the last value and the table.
        let table = bytes.count + space
        bytes += [UInt8](repeating: 0, count: space)
        for offset in offsets { bytes += Self.big(offset, offsetSize) }
        bytes += [0, 0, 0, 0, 0, 0, UInt8(offsetSize), UInt8(referenceSize)]
        bytes += Self.big(order.count, 8) + Self.big(0, 8) + Self.big(table, 8)
        return Data(bytes)
    }
}

private extension UInt64 {
    /// As a number for a place, or nil if it is too large for one
    var nonnegative: Int? { Int(exactly: self) }
}
