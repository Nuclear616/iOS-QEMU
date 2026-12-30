import FirmwareKit
import Foundation
import HostRuntime

/// The iPhone 5s with a 64-bit iOS. Light Touch has no such device. This is QEMU's own machine, with a kernel made from
/// Apple's open source (see engine/ios64), and the system from Apple's firmware file on a disk that the app makes of it.
/// There is nothing of iOS in here, so that a computer can test it.
enum VirtualPhone {
    static let board = "n51ap"
    static let screen = CGSize(width: 640, height: 1136)
    static let scale = 2

    typealias Failure = LightTouchDevices.Failure

    /// What the app has for a version of iOS
    struct Parts {
        /// Made by .github/workflows/build-ios16-kernel.yml
        var kernel: URL
        /// engine/ios64/ios11/tree.bin and changes.bin
        var tree: URL
        var changes: URL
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
        _ entry: FirmwareEntry, ipsw: URL, parts: Parts, at destination: URL, work: URL,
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
            progress("Making the disk", 0.02)
            try disk.write(to: base.appendingPathComponent(File.disk), size: diskSize) {
                progress("Making the disk", 0.02 + 0.68 * $0)
                return !Task.isCancelled
            }
        }
        try Task.checkCancellation()

        progress("Starting iOS for the first time", 0.7)
        let serial = work.appendingPathComponent("serial.log")
        let arguments = try arguments(base: base, changes: nil, parts: parts, serial: serial, work: work)
        let result = try boot(.init(arguments: arguments, serial: serial, powerdown: (marker: "\u{0}", delay: 25), timeout: 1200))
        guard result.sawMarker, result.exited else { throw Failure("iOS did not finish its first start.") }

        var lock = DeviceLock()
        (lock.board, lock.build) = (entry.board, entry.build)
        (lock.productType, lock.productVersion) = (entry.productType, entry.version)
        try JSONEncoder().encode(lock).write(to: base.appendingPathComponent(DeviceLock.fileName))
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
        base: URL, changes: URL?, parts: Parts, serial: URL, work: URL, processors: Int = 4, refreshRate: Int = 60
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
        let line = bootArguments(processors: processors, refreshRate: refreshRate)
        let kernel = try Data(contentsOf: parts.kernel, options: .alwaysMapped), tree = try Data(contentsOf: parts.tree)
        let appleTree = try Data(contentsOf: base.appendingPathComponent(File.tree))
        var message = [CChar](repeating: 0, count: 256)
        var address: UInt64 = 0, entry: UInt64 = 0
        let isDone = kernel.withUnsafeBytes { kernel in
            tree.withUnsafeBytes { tree in
                appleTree.withUnsafeBytes {
                    i64_boot_files(kernel.baseAddress, kernel.count, tree.baseAddress, tree.count, $0.baseAddress, $0.count, line,
                                   memory, image.path, start.path, &address, &entry, &message, message.count)
                }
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
    private static func bootArguments(processors: Int, refreshRate: Int) -> String {
        let locale = Locale.current
        let region = locale.regionCode ?? "US"
        let clock = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale)?.contains("a") == false ? 24 : 12
        return """
            debug=0xc serial=3 cpus=\(processors) keepsyms=1 -enable_kprintf_spam -noprogress rd=vblkroot0 vblkrw=1 rootrw=1 \
            unentitled_ios_sim_launch=1 ignition_level=1 wdt_test=no_user_checkin launchd_unsecure_cache=1 wdt=-1 \
            launchd_disable_all_timeouts=1 sweetfb_hz=\(refreshRate) sweetfb_noconsole=1 sweetfb_keepon=1 \
            maxmem=\(memory >> 20) asoft_tz=\(TimeZone.current.identifier) asoft_region=\(region) asoft_clock=\(clock) \
            old_userland=1 ipc_control_port_options=0 reply_port_semantics=0 task_exc_guard_default=0 -disable_aslr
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
        BTServer.avrcp BTServer.le BTServer.map BTServer.pbap BlueTool CallHistorySyncHelper CommCenter CommCenterMobileHelper \
        CommCenterRootHelper DMHelper DumpBasebandCrash DumpPanic IOAccelMemoryInfoCollector MobileInternetSharing \
        NPKCompanionAgent OTACrashCopier OTATaskingAgent ProxiedCrashCopier.ProxyingDevice ReportCrash SepUpdateTimer \
        WirelessRadioManager absd accessoryd addressbooksyncd adid aggregated aggregated.addaily analyticsd assetsd.nebulad \
        assistant_cdmd assistant_service assistantd awdd carkitd cloudphotod cmfsyncagent companion_proxy companionappd \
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
              var list = try PropertyListSerialization.propertyList(
                from: library.subdata(in: offset..<offset + size), format: nil) as? [String: Any],
              var services = list["LaunchDaemons"] as? [String: [String: Any]] else {
            throw Failure("The list of iOS's services can't be read.")
        }
        for (key, var service) in services {
            guard let label = service["Label"] as? String else { continue }
            if unusable.contains(label) {
                services[key] = nil
            } else if ["com.apple.SpringBoard", "com.apple.backboardd"].contains(label) {
                // CoreImage gets no shaders of its own from the emulated graphics.
                var environment = service["EnvironmentVariables"] as? [String: Any] ?? [:]
                environment.merge(["CI_USE_SW": "1", "CI_ENABLE_CL_CPU": "1"]) { $1 }
                service["EnvironmentVariables"] = environment
                services[key] = service
            }
        }
        list["LaunchDaemons"] = services
        library.replaceSubrange(offset..<offset + size, with: try filled(VirtualPhone.plist(list), to: size))
        guard library.withUnsafeMutableBytes({ i64_sign($0.baseAddress, $0.count) }) else {
            throw Failure("The list of iOS's services can't be signed.")
        }
        return library
    }

    /// Lengthens a binary property list. Its last 32 bytes tell where the table is that comes before them, so the space
    /// that nothing uses goes in front of that table.
    private static func filled(_ list: Data, to size: Int) throws -> Data {
        guard list.count <= size, list.count > 40 else { throw Failure("The list of iOS's services has become too long.") }
        let table = list.suffix(8).reduce(0) { $0 << 8 | Int($1) }
        guard table > 8, table < list.count - 32 else { throw Failure("The list of iOS's services is damaged.") }
        let space = size - list.count
        var result = list.prefix(table) + Data(count: space) + list.dropFirst(table).dropLast(8)
        for shift in stride(from: 56, through: 0, by: -8) { result.append(UInt8(truncatingIfNeeded: (table + space) >> shift)) }
        return Data(result)
    }
}
