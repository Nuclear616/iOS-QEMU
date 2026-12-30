import FirmwareKit
import Foundation
import HostRuntime
#if canImport(IOS64Disk)
import IOS64Disk // The app has it in its bridging header.
#endif

/// The iPhone 5s with a 64-bit iOS. Light Touch has no such device. This is QEMU's own machine, with a kernel made from
/// Apple's open source (see engine/ios64), and the system from Apple's firmware file on a disk that the app makes of it.
/// There is nothing of iOS in here, so that a computer can test it.
enum VirtualPhone {
    static let board = "n51ap"
    static let screen = CGSize(width: 640, height: 1136)
    static let scale = 2
    static let screenBytes = 640 * 1136 * 4

    typealias Failure = LightTouchDevices.Failure

    /// What the app has for a version of iOS
    struct Parts {
        /// Made by .github/workflows/build-ios16-kernel.yml
        var kernel: URL
        /// engine/ios64/ios11/tree.bin and changes.bin
        var tree: URL
        var changes: URL
        /// The driver for sound, see engine/ios64/sound
        var sound: URL
        var soundInfo: URL
        /// Cydia and what it needs, for a new device that shall have it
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

        init(turnOffAfter delay: TimeInterval?) { self.delay = delay }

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

    private enum File {
        static let disk = "disk.img"
        static let tree = "devicetree.im4p"
        static let image = "kernel.img"
        static let start = "start.bin"
    }
    private static let diskSize: UInt64 = 8 << 30
    private static let memory: UInt64 = 2048 << 20
    /// What the engine keeps of the memory for the picture
    private static let screenMemory: UInt64 = 128 << 20

    // MARK: Setting up

    /// Makes the files of a device in the folder at destination. work must be empty, and on the same volume.
    static func setUp(
        _ entry: FirmwareEntry, ipsw: URL, parts: Parts, at destination: URL, work: URL, console: URL? = nil,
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
            let disk = try SystemDisk(ipsw: ipsw, member: members.system)
            try prepare(disk, build: entry.build, changes: Data(contentsOf: parts.changes))
            if let cydia = parts.cydia { try disk.unpack(Data(contentsOf: cydia, options: .alwaysMapped)) }
            progress("Making the disk", 0.02)
            try disk.write(to: base.appendingPathComponent(File.disk), size: diskSize) {
                progress("Making the disk", 0.02 + 0.68 * $0)
                return !Task.isCancelled
            }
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

        let lock = try DeviceLock(json: [
            "format": 1, "board": entry.board, "build": entry.build, "product_type": entry.productType,
            "product_version": entry.version, "jailbroken": parts.cydia != nil
        ])
        try lock.data().write(to: base.appendingPathComponent(DeviceLock.fileName))
        try FileManager.default.moveItem(at: base, to: destination)
    }

    /// Where the system and the device tree of this board are in the firmware file
    private static func components(of archive: IPSWArchive) throws -> (system: String, tree: String) {
        let manifest = try PropertyListSerialization.propertyList(from: archive.read("BuildManifest.plist"), format: nil)
        let identities = (manifest as? [String: Any])?["BuildIdentities"] as? [[String: Any]] ?? []
        for identity in identities {
            guard ((identity["Info"] as? [String: Any])?["DeviceClass"] as? String)?.lowercased() == board,
                  let parts = identity["Manifest"] as? [String: Any],
                  let system = path(of: "OS", in: parts), let tree = path(of: "DeviceTree", in: parts) else { continue }
            return (system, tree)
        }
        throw Failure("This firmware is not for the iPhone 5s.")
    }

    private static func path(of part: String, in manifest: [String: Any]) -> String? {
        ((manifest[part] as? [String: Any])?["Info"] as? [String: Any])?["Path"] as? String
    }

    /// Everything that is different from the system in the firmware
    private static func prepare(_ disk: SystemDisk, build: String, changes: Data) throws {
        for name in try disk.list("") where [".fseventsd", ".Trashes", ".ba", ".mb"].contains(name) || name.hasPrefix(".HFS+") {
            try disk.remove(name)
        }
        try disk.replace("private/etc/fstab", with: Data("/dev/vblkroot0 / hfs rw 0 1\n".utf8))
        try disk.changeCache("System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64", changes)
        try disk.change("System/Library/Caches/com.apple.xpcd/xpcd_cache.dylib", Services.withoutUnusable)
        // It looks for Bluetooth that isn't there, and has the sound wait for it.
        try disk.remove("Library/Audio/Plug-Ins/HAL/BTAudioHALPlugin.driver")

        // The keys for the data of the user. There is no chip that could keep them.
        try disk.makeFolder("private/var/keybags", mode: 0o700)
        try disk.put("private/var/keybags/systembag.kb", plist(["KeyBagKeys": Data("SWEET".utf8)], .xml), mode: 0o600)
        for (name, owner) in [("", 0), ("/Bundle", 33), ("/Data", 0), ("/Data/System", 0), ("/Shared", 0),
                              ("/Shared/SystemGroup", 0), ("/Temp", 0)] as [(String, UInt32)] {
            try disk.makeFolder("private/var/containers" + name, owner: owner)
        }
        // It joins the network of the engine on its own, like one that somebody chose in Settings.
        let network: [String: Any] = [
            "SSID": Data("QEMU".utf8), "SSID_STR": "QEMU", "AP_MODE": 2, "enabled": true, "HIDDEN_NETWORK": false,
            "WiFiManagerKnownNetworksEventType": 1, "lastUpdated": Date(), "lastJoined": Date()
        ]
        try disk.makeFolder("private/var/preferences/SystemConfiguration")
        try disk.put("private/var/preferences/SystemConfiguration/com.apple.wifi.plist", plist([
            "AllowEnable": 1, "JoinMode": "Automatic", "Version": 7, "List of known networks": [network]
        ] as [String: Any]), mode: 0o644)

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

    fileprivate static func plist(_ value: Any, _ format: PropertyListSerialization.PropertyListFormat = .binary) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: value, format: format, options: 0)
    }

    // MARK: Starting

    /// The arguments that start the device in the folder at base. What it saves goes to the folder at changes, or to the
    /// base itself without one. work is for files that this start needs.
    static func arguments(
        base: URL, changes: URL?, parts: Parts, serial: URL, work: URL, processors: Int = 4,
        files: StartFiles = StartFiles(cellular: Cellular(), symbol: .wiFi)
    ) throws -> [String] {
        let manager = FileManager.default
        var disk = base.appendingPathComponent(File.disk)
        if let changes {
            let own = changes.appendingPathComponent(File.disk)
            if !manager.fileExists(atPath: own.path) {
                // Both share their contents until one of them changes, as the volumes of iOS can do that.
                try manager.createDirectory(at: changes, withIntermediateDirectories: true)
                let copy = changes.appendingPathComponent(File.disk + ".new")
                try? manager.removeItem(at: copy)
                try manager.copyItem(at: disk, to: copy)
                try manager.moveItem(at: copy, to: own)
            }
            disk = own
        }
        let image = work.appendingPathComponent(File.image), start = work.appendingPathComponent(File.start)
        try manager.createDirectory(at: work, withIntermediateDirectories: true)
        let line = bootArguments(processors: processors)
        var files = files
        try files.addSound(Data(contentsOf: parts.sound), info: Data(contentsOf: parts.soundInfo))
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
            "-m", "\((memory + screenMemory) >> 20)M", "-accel", "tcg,thread=multi,split-wx=on,tb-size=\(engine_code_size() >> 20)",
            "-display", "none", "-monitor", "none", "-parallel", "none", "-serial", "file:" + serial.path, "-nic", "none",
            "-no-reboot", "-device", "ramfb", "-device", "virtio-keyboard-device", "-device", "virtio-tablet-device",
            "-device", "virt-gles", "-global", "virtio-mmio.force-legacy=false",
            "-netdev", "user,id=net0,lan=off", "-device", "virtio-net-device,netdev=net0",
            "-drive", "file=\(escaped(disk)),if=none,id=root,cache=writeback,format=raw,discard=unmap",
            "-device", "virtio-blk-device,drive=root",
            "-device", "loader,file=\(escaped(image)),addr=\(hex(address)),force-raw=on",
            "-device", "loader,file=\(escaped(start)),addr=\(hex(entry)),force-raw=on",
            "-device", "loader,addr=\(hex(entry)),cpu-num=0"
        ]
    }

    /// What Apple's boot loader would tell the kernel, and the settings of the kernel for this machine
    private static func bootArguments(processors: Int) -> String {
        """
            debug=0xc serial=3 cpus=\(processors) keepsyms=1 -enable_kprintf_spam -noprogress rd=vblkroot0 vblkrw=1 rootrw=1 \
            unentitled_ios_sim_launch=1 ignition_level=1 wdt_test=no_user_checkin launchd_unsecure_cache=1 wdt=-1 \
            launchd_disable_all_timeouts=1 sweetfb_hz=60 sweetfb_noconsole=1 sweetfb_keepon=1 \
            maxmem=\(memory >> 20) old_userland=1 ipc_control_port_options=0 reply_port_semantics=0 task_exc_guard_default=0 -disable_aslr
            """
    }

    /// A path for an option of the engine, where a comma starts the next option
    private static func escaped(_ file: URL) -> String { file.path.replacingOccurrences(of: ",", with: ",,") }
}

/// The system of a firmware file, while the app changes it and writes it to a disk: engine/ios64/disk
private final class SystemDisk {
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
        final class Box {
            let progress: (Double) -> Bool
            init(_ progress: @escaping (Double) -> Bool) { self.progress = progress }
        }
        let box = Box(progress)
        let isDone = withExtendedLifetime(box) {
            i64_write(disk, file.path, size, { name, out, room in
                // The volume wants letters and their accents apart.
                let units = Array(String(cString: name!).decomposedStringWithCanonicalMapping.utf16)
                guard units.count <= room else { return 0 }
                for (index, unit) in units.enumerated() { out![index] = unit }
                return units.count
            }, { context, fraction in
                Unmanaged<Box>.fromOpaque(context!).takeUnretainedValue().progress(fraction)
            }, Unmanaged.passUnretained(box).toOpaque(), nil)
        }
        try Task.checkCancellation()
        try check(isDone)
    }
}

/// The list of all services that iOS starts. It is a property list in a library, which has a signature.
private enum Services {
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
        usb.networking.addNetworkInterface voiced voicemail.vmd wcd wifi.hostapd wifi.wapic wifiFirmwareLoader
        """.split(separator: " ").map { "com.apple." + $0 })

    static func withoutUnusable(_ library: Data) throws -> Data {
        var library = library
        var offset = 0, size = 0
        guard library.withUnsafeBytes({ i64_section($0.baseAddress, $0.count, "__xpcd_cache", &offset, &size) }),
              var list = PropertyListEditor(library.subdata(in: offset..<offset + size)),
              let services = list.value("LaunchDaemons", of: list.top) else {
            throw Failure("The list of iOS's services can't be read.")
        }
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
    mutating func add(_ text: String) -> Int {
        let bytes = Self.head(5, text.utf8.count) + Array(text.utf8)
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
