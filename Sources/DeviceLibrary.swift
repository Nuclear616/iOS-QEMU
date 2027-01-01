import CryptoKit
import FirmwareKit
import Foundation
import HostRuntime
import UIKit

/// The devices that run in Light Touch's engine: gets their firmware, sets them up, and starts them.
@MainActor
final class DeviceLibrary: ObservableObject {
    struct Job {
        let id: String
        var step: String
        var fraction: Double
        /// What the device shows, while it starts for the first time
        var picture: CGImage?
    }

    /// The ones that are set up
    @Published private(set) var installed: Set<String> = []
    /// Those of them with Cydia or Sileo
    @Published private(set) var jailbroken: Set<String> = []
    @Published private(set) var job: Job?
    /// How the last thing that was done to a device ended
    @Published private(set) var message: (id: String, text: String)?
    /// How much of the firmware is here, for the ones whose download was interrupted
    @Published private(set) var paused: [String: Int64] = [:]
    private var task: Task<Void, Never>?
    /// What repair() has been tried with, also if it couldn't write that down
    private var repaired: Set<String> = []

    init() {
        try? LightTouchDevices.remove(Self.workFolder)
        reload()
        explainUnfinishedJob()
    }

    /// The iPad only runs on an iPad, everything else runs on both.
    static func canRun(board: String) -> Bool {
        board != Board.k48.rawValue || UIDevice.current.userInterfaceIdiom == .pad
    }

    private static func check(board: String) throws {
        guard canRun(board: board) else {
            throw LightTouchDevices.Failure("The iPad only runs on an iPad.")
        }
    }

    // MARK: Jobs that did not finish

    /// What the app does at the moment, in case that it does not survive that
    private static let unfinishedKey = "unfinishedJob"
    private var lastNote = Date.distantPast

    private func noteJob(_ job: Job) {
        guard Date().timeIntervalSince(lastNote) > 0.5 else { return }
        lastNote = Date()
        UserDefaults.standard.set(
            ["id": job.id, "step": job.step, "percent": String(Int(job.fraction * 100)), "memory": AppMemory.description],
            forKey: Self.unfinishedKey)
    }

    private func explainUnfinishedJob() {
        guard let note = UserDefaults.standard.dictionary(forKey: Self.unfinishedKey) as? [String: String],
              let id = note["id"], let step = note["step"], let percent = note["percent"], let memory = note["memory"]
        else { return }
        UserDefaults.standard.removeObject(forKey: Self.unfinishedKey)
        // The row says that this is paused.
        guard ![Self.downloading, Self.waiting].contains(step) || paused[id] == nil else { return }
        message = (id, "The app closed before this was ready. It was at “\(step)” (\(percent)%), and used \(memory) memory.")
    }

    // MARK: Files

    /// Has a folder for each device. In that, base has what setting it up made, and changes what the device saved.
    nonisolated private static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Devices", isDirectory: true)
    }

    nonisolated private static func folder(of id: String) -> URL {
        folder.appendingPathComponent(id, isDirectory: true)
    }

    /// What the device writes to its serial port, from its last start
    nonisolated private static func console(of id: String) -> URL {
        folder(of: id).appendingPathComponent("console.log")
    }

    /// Hidden, and on the same volume as the devices. What is in there is worthless once nothing uses it.
    nonisolated private static var workFolder: URL { folder.appendingPathComponent(".work", isDirectory: true) }

    /// Hidden as well. Keeps firmware from its download until the device is ready, in case that something goes wrong.
    nonisolated private static var downloadFolder: URL { folder.appendingPathComponent(".downloads", isDirectory: true) }

    nonisolated private static func download(of id: String) -> URL {
        downloadFolder.appendingPathComponent("\(id).ipsw")
    }

    nonisolated private static var bootROMFolder: URL { folder.appendingPathComponent("BootROMs", isDirectory: true) }
    nonisolated private static var jailbreakFolder: URL { folder.appendingPathComponent("Jailbreak", isDirectory: true) }

    /// Not with the devices, as it holds a private key.
    nonisolated private static func authority() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("devices-authority.key")
    }

    nonisolated private static func hasDevice(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: folder(of: id).appendingPathComponent("base/device.lock.json").path)
    }

    private func reload() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Self.folder.path)) ?? []
        installed = Set(names.filter { Self.hasDevice($0) })
        jailbroken = installed.filter { LightTouchDevices.isJailbroken(base: Self.folder(of: $0).appendingPathComponent("base")) }
        paused = Self.pausedDownloads()
    }

    // MARK: Setting up

    /// Downloads the firmware of a device, or takes it from a file, and sets the device up.
    func setUp(_ release: Release, from file: URL?, store: QEMUFileStore) {
        guard task == nil, let id = release.version.id else { return }
        store.refreshJITStatus()
        do {
            guard let catalog = Bundle.main.url(forResource: "firmware-catalog", withExtension: "json"),
                  let tools = Bundle.main.url(forResource: "guest-tools", withExtension: "json") else {
                throw LightTouchDevices.Failure("This build of the app is incomplete. Install it again.")
            }
            let entry = try LightTouchDevices.entry(id, in: catalog)
            try Self.check(board: entry.board)
            // Say so before a download of several hundred megabytes, not after it.
            if LightTouchDevices.startsDuringSetup(entry), !store.jitAvailable {
                throw LightTouchDevices.Failure("\(release.name) starts once while it is set up, so enable JIT first.")
            }
            try Self.useMachines()
            let installsCydia = store.installsCydia && LightTouchDevices.canInstallCydia(entry)
            let showsSetupAssistant = store.showsSetupAssistant
            message = nil
            job = Job(id: id, step: "Starting", fraction: 0)
            UIApplication.shared.isIdleTimerDisabled = true
            task = Task { [weak self] in
                let result = await Self.run { report in
                    try await Self.setUp(
                        entry, catalog: catalog, tools: tools, from: file, installsCydia: installsCydia,
                        showsSetupAssistant: showsSetupAssistant, report: report,
                        show: { picture in Task { @MainActor in self?.show(id, picture) } })
                } report: { step, fraction in
                    Task { @MainActor in self?.report(id, step, fraction) }
                }
                self?.finished(id, result)
            }
        } catch {
            message = (id, error.localizedDescription)
        }
    }

    func cancel() {
        task?.cancel()
    }

    /// Deletes what is here of an interrupted download.
    func forgetDownload(of id: String) {
        guard job?.id != id else { return }
        try? Self.keepDownloads(of: [], for: id)
        if message?.id == id { message = nil }
        reload()
    }

    private func report(_ id: String, _ step: String, _ fraction: Double) {
        // These arrive in no particular order. The end of a step and the start of the next one may differ by a rounding error.
        guard let job, job.id == id, fraction >= job.fraction - 1e-9 else { return }
        let new = Job(id: id, step: step, fraction: fraction, picture: job.picture)
        self.job = new
        noteJob(new)
    }

    private func show(_ id: String, _ picture: CGImage) {
        if job?.id == id { job?.picture = picture }
    }

    private func finished(_ id: String, _ result: Result<Void, Error>) {
        task = nil
        job = nil
        UserDefaults.standard.removeObject(forKey: Self.unfinishedKey)
        UIApplication.shared.isIdleTimerDisabled = false
        defer { reload() }
        switch result {
        case .success:
            message = (id, "Ready to start.")
        case let .failure(error):
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                try? Self.keepDownloads(of: [], for: id)
                message = nil
            } else {
                let download = Self.download(of: id)
                let keepsAll = FileManager.default.fileExists(atPath: download.path)
                let keepsPart = FileDownload.received(of: download) > 0
                var text = Self.describe(error)
                if keepsAll || keepsPart {
                    // The converter's messages come without a period.
                    text += (text.hasSuffix(".") ? "" : ".")
                        + (keepsAll ? " The next try does not need to download it again." : " The download can continue from here.")
                }
                message = (id, text)
            }
        }
    }

    nonisolated private static func describe(_ error: Error) -> String {
        if case let .error(_, message, _) = Preparer.errorEvent(error) { return message }
        return error.localizedDescription
    }

    nonisolated private static func run(
        _ body: @escaping @Sendable (@escaping @Sendable (String, Double) -> Void) async throws -> Void,
        report: @escaping @Sendable (String, Double) -> Void
    ) async -> Result<Void, Error> {
        do {
            try await body(report)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    nonisolated private static func setUp(
        _ entry: FirmwareEntry, catalog: URL, tools: URL, from file: URL?, installsCydia: Bool, showsSetupAssistant: Bool,
        report: @escaping @Sendable (String, Double) -> Void, show: @escaping @Sendable (CGImage) -> Void
    ) async throws {
        let manager = FileManager.default
        try LightTouchDevices.remove(workFolder)
        try manager.createDirectory(at: workFolder, withIntermediateDirectories: true)
        defer { try? LightTouchDevices.remove(workFolder) }
        try excludeFromBackup(folder)
        if let phone = VirtualPhone.board(entry.board, version: entry.version) {
            try keepDownloads(of: file == nil ? [entry.id] : [], for: entry.id)
            try checkFreeSpace(for: entry, downloads: file == nil)
            return try await setUpVirtualPhone(phone, entry, from: file, installsCydia: installsCydia,
                                               showsSetupAssistant: showsSetupAssistant, report: report, show: show)
        }
        let siblingID = LightTouchDevices.siblingID(of: entry)
        try keepDownloads(of: [file == nil ? entry.id : nil, siblingID].compactMap { $0 }, for: entry.id)
        try checkFreeSpace(for: entry, downloads: file == nil)

        // The download takes about as long as the rest.
        let share = 0.5
        let firmware = try await firmware(entry, from: file) { report($0, $1 * share) }
        var sibling: URL?
        if let id = siblingID {
            sibling = try await Self.firmware(LightTouchDevices.entry(id, in: catalog), from: nil) { step, _ in
                report("\(step) (second file)", share)
            }
        }
        var parts: (phone: URL, pad: URL)?
        if let ids = LightTouchDevices.parts(of: entry) {
            report("Downloading the other parts", share)
            parts = try await (Self.parts(of: LightTouchDevices.entry(ids.phone, in: catalog)),
                               Self.parts(of: LightTouchDevices.entry(ids.pad, in: catalog)))
        }
        try await getBootROM(for: entry)
        try unpackTools(tools)
        if installsCydia { try await getJailbreak(for: entry) { report("Downloading Cydia", share) } }
        let authority = try authority()
        guard lighttouch_prepare_authority(authority.path) else {
            throw LightTouchDevices.Failure("The certificate for secure connections could not be created.")
        }

        let destination = folder(of: entry.id)
        try LightTouchDevices.remove(destination)
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        do {
            let converter = workFolder.appendingPathComponent("converter", isDirectory: true)
            try manager.createDirectory(at: converter, withIntermediateDirectories: true)
            try await LightTouchDevices.setUp(
                .init(catalog: catalog, id: entry.id, ipsw: firmware, sibling: sibling, parts: parts, bootroms: bootROMFolder,
                      guestTools: toolsFolder, jailbreak: installsCydia ? jailbreakFolder : nil,
                      cydia1: Bundle.main.url(forResource: "cydia-1.tar", withExtension: "gz"),
                      showsSetupAssistant: showsSetupAssistant, authority: authority),
                at: destination.appendingPathComponent("base", isDirectory: true), work: converter,
                progress: { report($0, share + (1 - share) * $1) }, boot: boot)
        } catch {
            try? LightTouchDevices.remove(destination)
            throw error
        }
        try? keepDownloads(of: [], for: entry.id)
    }

    /// A 64-bit iPhone needs nothing but Apple's firmware file and what the app has with it.
    nonisolated private static func setUpVirtualPhone(
        _ phone: VirtualPhone, _ entry: FirmwareEntry, from file: URL?, installsCydia: Bool, showsSetupAssistant: Bool,
        report: @escaping @Sendable (String, Double) -> Void, show: @escaping @Sendable (CGImage) -> Void
    ) async throws {
        let parts = try parts(of: phone, installsCydia: installsCydia)
        let share = 0.5
        let firmware = try await firmware(entry, from: file) { report($0, $1 * share) }
        let destination = folder(of: entry.id)
        try LightTouchDevices.remove(destination)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        do {
            let work = workFolder.appendingPathComponent("disk", isDirectory: true)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            try phone.setUp(
                entry, ipsw: firmware, keepsFirmware: false, parts: parts, at: destination.appendingPathComponent("base", isDirectory: true), work: work,
                console: folder.appendingPathComponent("setup-console.log"), showsSetupAssistant: showsSetupAssistant,
                progress: { report($0, share + (1 - share) * $1) },
                boot: { try bootVirtualPhone(phone, $0, report: report, show: show) })
            try Data().write(to: tweaksMark(of: entry.id, phone)) // It has them already.
            if phone.system < 15 { try librariesMark(of: phone).write(to: librariesMark(of: entry.id)) }
        } catch {
            try? LightTouchDevices.remove(destination)
            throw error
        }
        try? keepDownloads(of: [], for: entry.id)
    }

    nonisolated private static func parts(of phone: VirtualPhone, installsCydia: Bool = false) throws -> VirtualPhone.Parts {
        func part(_ name: String) throws -> URL {
            guard let url = Bundle.main.url(forResource: name, withExtension: nil) else {
                throw LightTouchDevices.Failure("This build of the app is incomplete. Install it again.")
            }
            return url
        }
        let isOld = phone.system < 16
        return try .init(kernel: part("ios64-kernel"), tree: part("\(phone.tree)-tree.bin"),
                         changes: part("ios\(phone.system)-changes.bin"),
                         sound: isOld ? part("ios11-sound") : nil, soundInfo: isOld ? part("ios11-sound.plist") : nil,
                         cydia: installsCydia ? part(phone.system < 12 ? "cydia-64.tar.gz" : "sileo-\(phone.system).tar.gz") : nil)
    }

    /// Runs a 64-bit iPhone for the first time, until its Lock screen has been there for a while.
    nonisolated private static func bootVirtualPhone(
        _ phone: VirtualPhone, _ run: LightTouchDevices.Run, report: (String, Double) -> Void, show: (CGImage) -> Void
    ) throws -> (exited: Bool, sawMarker: Bool) {
        try start(run.arguments, log: folder.appendingPathComponent("setup.log"), is64Bit: true)
        let isFinished = { lighttouch_state() == Int32(QEMU_IOS_STATE_FINISHED.rawValue) }
        let begin = Date(), end = begin.addingTimeInterval(run.timeout)
        let follower = PhoneStart(phone, turnOffAfter: run.powerdown?.delay)
        var lastReport = Date.distantPast
        while !isFinished(), !Task.isCancelled, Date() < end {
            Thread.sleep(forTimeInterval: 0.5)
            follower.step()
            guard Date().timeIntervalSince(lastReport) >= 2 else { continue }
            lastReport = Date()
            // Nobody knows how long it takes, so this gets slower and never arrives.
            let time = lastReport.timeIntervalSince(begin), minutes = Int(time / 60)
            let step = follower.sawInterface ? "Finishing the first start"
                : "First start of iOS\(minutes > 0 ? ", \(minutes) min so far" : ""). It can take over 10 minutes. Keep the app open."
            report(step, 0.86 + 0.13 * (1 - exp(-time / 300)))
            if let picture = follower.newPicture() { show(picture) }
        }
        let exited = isFinished()
        try stopEngine()
        try Task.checkCancellation()
        return (exited, follower.sawInterface)
    }

    /// Which firmware files each version needs that is being set up, or whose download was interrupted
    nonisolated private static let downloadsKey = "downloads"
    nonisolated private static let downloading = "Downloading the firmware"
    nonisolated private static let waiting = "Waiting for the internet, the download continues from here"

    /// Keeps the files that a version needs, and those of others whose download was interrupted. Deletes the rest.
    nonisolated private static func keepDownloads(of ids: [String], for id: String) throws {
        let manager = FileManager.default
        var needed = UserDefaults.standard.dictionary(forKey: downloadsKey) as? [String: [String]] ?? [:]
        needed[id] = ids.isEmpty ? nil : ids
        UserDefaults.standard.set(needed, forKey: downloadsKey)
        try manager.createDirectory(at: downloadFolder, withIntermediateDirectories: true)
        let wanted = needed.values.joined().map { download(of: $0).lastPathComponent }
        for name in try manager.contentsOfDirectory(atPath: downloadFolder.path)
        where !wanted.contains(where: { name == $0 || name.hasPrefix($0 + ".") }) {
            try manager.removeItem(at: downloadFolder.appendingPathComponent(name))
        }
    }

    nonisolated private static func pausedDownloads() -> [String: Int64] {
        let needed = UserDefaults.standard.dictionary(forKey: downloadsKey) as? [String: [String]] ?? [:]
        return Dictionary(uniqueKeysWithValues: needed.filter { $0.value.contains($0.key) }.keys.map { ($0, downloaded(of: $0)) })
            .filter { $0.value > 0 }
    }

    /// How much of a firmware file is here
    nonisolated private static func downloaded(of id: String) -> Int64 {
        FileDownload.received(of: download(of: id))
    }

    nonisolated private static func excludeFromBackup(_ folder: URL) throws {
        var folder = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }

    nonisolated private static func checkFreeSpace(for entry: FirmwareEntry, downloads: Bool) throws {
        let needed = entry.estimates.peakBytes + (downloads ? max(0, (entry.source.bytes ?? 0) - downloaded(of: entry.id)) : 0)
        let free = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage ?? .max
        guard free >= needed else {
            let sizes = [needed, free].map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            throw LightTouchDevices.Failure("Setting this up needs \(sizes[0]), and only \(sizes[1]) are free.")
        }
    }

    /// Returns the checked firmware file.
    nonisolated private static func firmware(
        _ entry: FirmwareEntry, from file: URL?, progress: @escaping @Sendable (String, Double) -> Void
    ) async throws -> URL {
        let copy = file == nil ? download(of: entry.id) : workFolder.appendingPathComponent("\(entry.id).ipsw")
        if FileManager.default.fileExists(atPath: copy.path) {
            progress("Checking the firmware", 0)
            if let expected = entry.source.sha1, try sha1(of: copy) == expected.lowercased() { return copy }
            try FileManager.default.removeItem(at: copy)
        }
        if let file {
            progress("Copying the firmware", 0)
            let hasAccess = file.startAccessingSecurityScopedResource()
            defer { if hasAccess { file.stopAccessingSecurityScopedResource() } }
            try FileManager.default.copyItem(at: file, to: copy)
        } else {
            guard let url = entry.source.url else { throw LightTouchDevices.Failure("Nobody offers this firmware.") }
            let size = max(entry.source.bytes ?? 0, 1)
            let fraction = { @Sendable (bytes: Int64) in 0.95 * min(1, Double(bytes) / Double(size)) }
            try await FileDownload.run(url, to: copy) {
                progress(waiting, fraction(downloaded(of: entry.id)))
            } progress: {
                progress(downloading, fraction($0))
            }
        }
        progress("Checking the firmware", 0.95)
        guard let expected = entry.source.sha1, try sha1(of: copy) == expected.lowercased() else {
            try? FileManager.default.removeItem(at: copy)
            throw LightTouchDevices.Failure(
                file == nil ? "The firmware did not arrive intact. Try again."
                    : "This is not the firmware file of version \(entry.version) (\(entry.build)) for "
                        + (LightTouchDevices.parts(of: entry) == nil ? "this device." : "the iPad 2 (iPad2,1), which this iPad uses."))
        }
        try Task.checkCancellation()
        return copy
    }

    /// Gets the files that another version needs of this firmware, and nothing else of it.
    nonisolated private static func parts(of entry: FirmwareEntry) async throws -> URL {
        guard let url = entry.source.url, let size = entry.source.bytes else {
            throw LightTouchDevices.Failure("Nobody offers the firmware \(entry.id).")
        }
        let file = workFolder.appendingPathComponent("\(entry.id).ipsw")
        let parts = FirmwareParts(load: { range in
            for attempt in 1... {
                do {
                    var request = URLRequest(url: url)
                    request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
                    let (data, answer) = try await URLSession.shared.data(for: request)
                    guard (answer as? HTTPURLResponse)?.statusCode == 206 else { throw URLError(.badServerResponse) }
                    return data
                } catch where attempt < 4 && !Task.isCancelled {
                    try await Task.sleep(nanoseconds: UInt64(attempt) * 2_000_000_000)
                }
            }
            throw CancellationError()
        }, size: size)
        try await parts.save(LightTouchDevices.files(of: entry), to: file) { _ in }
        return file
    }

    nonisolated private static func sha1(of url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = Insecure.SHA1()
        while try autoreleasepool(invoking: {
            let chunk = try file.read(upToCount: 4 * 1024 * 1024) ?? Data()
            hash.update(data: chunk)
            return !chunk.isEmpty
        }) {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The oldest devices start from the code in their chip. It is not in the firmware, so it comes separately.
    nonisolated private static func getBootROM(for entry: FirmwareEntry) async throws {
        guard let board = Board(rawValue: entry.board), !board.isKBoot,
              let file = FirmwareFile.bootROMs.first(where: { $0.name == board.bootrom }) else { return }
        let destination = bootROMFolder.appendingPathComponent(file.name)
        guard !FileManager.default.fileExists(atPath: destination.path) else { return }
        try FileManager.default.createDirectory(at: bootROMFolder, withIntermediateDirectories: true)
        try await FirmwareInstaller.install(file, in: bootROMFolder) { _, _ in }
    }

    /// Gets what the jailbreak of this version installs. It stays there for the next device.
    nonisolated private static func getJailbreak(for entry: FirmwareEntry, downloads: () -> Void) async throws {
        try await getJailbreak(LightTouchDevices.jailbreakFiles(for: entry), downloads: downloads)
    }

    /// The same for a device that is set up, and needs no more than this
    nonisolated private static func getSubstrate() async throws -> (archive: URL, library: URL)? {
        guard let file = LightTouchDevices.substrate,
              let tools = Bundle.main.url(forResource: "guest-tools", withExtension: "json") else { return nil }
        try await getJailbreak([file]) {}
        try unpackTools(tools)
        return (jailbreakFolder.appendingPathComponent(file.name), toolsFolder.appendingPathComponent("CydiaSubstrate"))
    }

    nonisolated private static func getJailbreak(_ files: [LightTouchDevices.JailbreakFile], downloads: () -> Void) async throws {
        let manager = FileManager.default
        try manager.createDirectory(at: jailbreakFolder, withIntermediateDirectories: true)
        for file in files {
            let destination = jailbreakFolder.appendingPathComponent(file.name)
            if manager.fileExists(atPath: destination.path) {
                if try sha1(of: destination) == file.sha1 { continue }
                try manager.removeItem(at: destination)
            }
            downloads()
            let download = workFolder.appendingPathComponent(file.name)
            try await FileDownload.run(file.url, to: download) { _ in }
            guard try sha1(of: download) == file.sha1 else {
                throw LightTouchDevices.Failure("\(file.name) did not arrive intact. Try again.")
            }
            try manager.moveItem(at: download, to: destination)
        }
    }

    nonisolated private static var toolsFolder: URL { workFolder.appendingPathComponent("tools", isDirectory: true) }

    /// The app carries the programs for the guest as text, since what signs the app must not take them for its own.
    nonisolated private static func unpackTools(_ file: URL) throws {
        let tools = try JSONDecoder().decode([String: Data].self, from: Data(contentsOf: file))
        try FileManager.default.createDirectory(at: toolsFolder, withIntermediateDirectories: true)
        for (name, contents) in tools {
            try contents.write(to: toolsFolder.appendingPathComponent(name))
        }
    }

    /// Runs the device while it is being set up, until it stops or its log has the text.
    @Sendable nonisolated private static func boot(_ run: LightTouchDevices.Run) throws -> (exited: Bool, sawMarker: Bool) {
        try start(run.arguments, log: folder.appendingPathComponent("setup.log"))
        let isFinished = { lighttouch_state() == Int32(QEMU_IOS_STATE_FINISHED.rawValue) }
        let end = Date().addingTimeInterval(run.timeout)
        var sawStop = false
        var powerdown: Date?
        while !isFinished(), !sawStop, !Task.isCancelled, Date() < end {
            Thread.sleep(forTimeInterval: 0.3)
            guard run.stop != nil || run.powerdown != nil,
                  let log = try? String(contentsOf: run.serial, encoding: .isoLatin1) else { continue }
            sawStop = run.stop.map(log.contains) ?? false
            if let request = run.powerdown, powerdown == nil, log.contains(request.marker) || lighttouch_has_home_screen() {
                powerdown = Date().addingTimeInterval(request.delay)
            }
            if let time = powerdown, Date() >= time {
                powerdown = .distantFuture // Asking once is enough.
                lighttouch_request_powerdown()
            }
        }
        // When its time is up, a device that should turn itself off still does so, which leaves its flash in order.
        if run.powerdown != nil, powerdown == nil, !isFinished() {
            lighttouch_request_powerdown()
            let end = Date().addingTimeInterval(60)
            while !isFinished(), !Task.isCancelled, Date() < end { Thread.sleep(forTimeInterval: 0.3) }
        }
        let exited = isFinished()
        try stopEngine()
        try Task.checkCancellation()
        return (exited, sawStop || powerdown != nil)
    }

    /// Nothing may write to the files of the device once this returns.
    nonisolated private static func stopEngine() throws {
        let deadline = Date().addingTimeInterval(30)
        while lighttouch_state() != Int32(QEMU_IOS_STATE_FINISHED.rawValue) {
            lighttouch_request_stop()
            guard Date() < deadline else { throw LightTouchDevices.Failure("The emulator did not stop. Reopen the app.") }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    // MARK: Starting

    /// Tells the converter about the machines, which only the engine knows.
    nonisolated private static func useMachines() throws {
        try LightTouchDevices.use(machines())
    }

    nonisolated private static func machines() throws -> [DeviceInfo] {
        var message = [CChar](repeating: 0, count: 512)
        guard lighttouch_load(&message, message.count) else {
            throw LightTouchDevices.Failure(String(cString: message))
        }
        var machines: [DeviceInfo] = []
        while let machine = lighttouch_machine_at(Int32(machines.count))?.pointee {
            machines.append(DeviceInfo(
                machine: String(cString: machine.machine), board: String(cString: machine.board),
                screenWidth: Int(machine.screen_width), screenHeight: Int(machine.screen_height),
                screenScale: Int(machine.screen_scale), defaultOrientation: Int(machine.default_orientation),
                hasCellular: machine.has_cellular, hasUSBHost: machine.has_usb_host, hasCompass: machine.has_compass,
                panelMin: Int(machine.panel_min), panelMaxWidth: Int(machine.panel_max_width),
                panelMaxHeight: Int(machine.panel_max_height), panelWidthStep: Int(machine.panel_width_step),
                panelMaxPixels: Int(machine.panel_max_pixels)))
        }
        return machines
    }

    nonisolated private static func start(_ arguments: [String], log: URL, is64Bit: Bool = false) throws {
        var message = [CChar](repeating: 0, count: 512)
        var pointers: [UnsafePointer<CChar>?] = arguments.map { UnsafePointer(strdup($0)) }
        defer { pointers.forEach { free(UnsafeMutablePointer(mutating: $0)) } }
        guard lighttouch_start(is64Bit, Int32(arguments.count), &pointers, log.path, &message, message.count) == 0 else {
            throw LightTouchDevices.Failure(String(cString: message))
        }
    }

    func start(_ id: String, board: String, version: String, store: QEMUFileStore) {
        guard task == nil, !store.isRunning else { return }
        store.refreshJITStatus()
        do {
            try Self.check(board: board)
            guard store.jitAvailable else { throw LightTouchDevices.Failure(store.jitDescription) }
            if let phone = VirtualPhone.board(board, version: version) {
                if phone.system < 15, try Self.librariesMark(of: phone) != (try? Data(contentsOf: Self.librariesMark(of: id))) {
                    return renewLibraries(of: id, phone) { [weak self] in
                        self?.start(id, board: board, version: version, store: store)
                    }
                }
                if !FileManager.default.fileExists(atPath: Self.tweaksMark(of: id, phone).path) {
                    return addTweaks(to: id, phone) { [weak self] in self?.start(id, board: board, version: version, store: store) }
                }
                return try startVirtualPhone(phone, id, version: version, store: store)
            }
            let machines = try Self.machines()
            LightTouchDevices.use(machines)
            guard let machine = machines.first(where: { $0.board == board }) else {
                throw LightTouchDevices.Failure("The emulator does not have this device.")
            }
            guard let roots = Bundle.main.url(forResource: "cacert", withExtension: "pem") else {
                throw LightTouchDevices.Failure("This build of the app is incomplete. Install it again.")
            }
            let folder = Self.folder(of: id)
            let base = folder.appendingPathComponent("base", isDirectory: true)
            let running = folder.appendingPathComponent(LightTouchDevices.Repair.cut.rawValue)
            if let repair = LightTouchDevices.neededRepairs(base: base, changes: folder.appendingPathComponent("changes"),
                                                            wasCut: FileManager.default.fileExists(atPath: running.path))
                .first(where: { !repaired.contains(id + $0.rawValue) }) {
                return self.repair(repair, of: id) { [weak self] in self?.start(id, board: board, version: version, store: store) }
            }
            if LightTouchDevices.hasWaitingPackages(base: base, serial: Self.console(of: id)) {
                return installPackages(id) { [weak self] in self?.start(id, board: board, version: version, store: store) }
            }
            if LightTouchDevices.needsForcedWiFi(base: base) {
                unsetenv("IT_WIFI_AUTOJOIN")
            } else {
                setenv("IT_WIFI_AUTOJOIN", "0", 1)
            }
            // Without this, the engine leaves the cameras of the iPhone 4 and the iPod touch 4G out.
            setenv("IT_CAMERA", "1", 1)
            let arguments = try LightTouchDevices.arguments(
                base: base,
                changes: folder.appendingPathComponent("changes", isDirectory: true),
                bootroms: Self.bootROMFolder, serial: Self.console(of: id),
                https: (roots, Self.authority()), refreshRate: store.speed.refreshRate, cellular: store.cellular)
            GuestPages.prepare(enabled: store.showsModernPages, pixels: machine.screenPixels, scale: machine.screenScale,
                                  quality: store.speed.pictureQuality)
            try Self.start(arguments, log: folder.appendingPathComponent("emulator.log"))
            message = nil
            var helped: (version: String, board: Board)?
            if !Self.canOpenFiles(board: board), let known = Board(rawValue: board),
               let version = try DeviceLock.read(base: base)?.productVersion { helped = (version, known) }
            try Data().write(to: running)
            let engine = LightTouchGuestEngine(panelSize: machine.screenPixels, helped: helped,
                                               turnsOffWithin: LightTouchDevices.turnsOffWithin(base: base))
            engine.startParts()
            // Cydia offers to restart the device, which ends here with one that gets its packages before it starts.
            store.show(engine) { [weak self, weak store, weak engine] byUser in
                if engine?.wasCut == false { try? FileManager.default.removeItem(at: running) }
                guard !byUser, let self, let store, lighttouch_wants_restart()
                        || LightTouchDevices.hasWaitingPackages(base: base, serial: Self.console(of: id)) else { return }
                start(id, board: board, version: version, store: store)
            }
        } catch {
            message = (id, Self.describe(error))
        }
    }

    private func startVirtualPhone(_ phone: VirtualPhone, _ id: String, version: String, store: QEMUFileStore) throws {
        let folder = Self.folder(of: id)
        // Unlike the others, it has nothing to look at in there. The start files are as large as the kernel.
        try LightTouchDevices.remove(Self.workFolder)
        let base = folder.appendingPathComponent("base", isDirectory: true), changes = folder.appendingPathComponent("changes", isDirectory: true)
        let arguments = try phone.arguments(
            base: base, changes: changes,
            parts: Self.parts(of: phone), serial: Self.console(of: id),
            work: Self.workFolder.appendingPathComponent("start", isDirectory: true),
            files: StartFiles(system: phone.system, cellular: store.cellular, symbol: store.cellularSymbol,
                              fullLook: store.speed == .quality, assistant: VirtualPhone.hasAssistant(base: base, changes: changes)))
        try Self.start(arguments, log: folder.appendingPathComponent("emulator.log"), is64Bit: true)
        message = nil
        let engine = LightTouchGuestEngine(panelSize: phone.screen, turnsOffWithin: 25)
        engine.startParts()
        PhoneStart.follow(phone)
        // Sileo and Cydia offer to restart the device. One that wants that right after its start has a problem, and would go on so.
        let started = Date()
        store.show(engine) { [weak self, weak store] byUser in
            guard !byUser, let self, let store, lighttouch_wants_restart(), started.timeIntervalSinceNow < -60 else { return }
            start(id, board: phone.board, version: version, store: store)
        }
    }

    /// Which changes to iOS's libraries the device has, as the hash of their list
    nonisolated private static func librariesMark(of id: String) -> URL { folder(of: id).appendingPathComponent("libraries") }
    nonisolated private static func librariesMark(of phone: VirtualPhone) throws -> Data {
        try Data(SHA256.hash(data: Data(contentsOf: parts(of: phone).changes)))
    }

    /// Brings the changes to iOS's libraries up to date on a device that an earlier version of the app set up, then starts it.
    private func renewLibraries(of id: String, _ phone: VirtualPhone, then start: @escaping @MainActor () -> Void) {
        message = nil
        job = Job(id: id, step: "Updating the device", fraction: 0)
        task = Task { [weak self] in
            let result = await Self.run { _ in
                let changes = try Data(contentsOf: Self.parts(of: phone).changes)
                for name in ["base", "changes"] {
                    try phone.renewLibraries(in: Self.folder(of: id).appendingPathComponent(name, isDirectory: true), changes)
                }
                // This only happens once for each list. Where it isn't possible, the device works as before.
                try Self.librariesMark(of: phone).write(to: Self.librariesMark(of: id))
            } report: { _, _ in }
            guard let self else { return }
            finished(id, result)
            if case .success = result { start() }
        }
    }

    /// Is there once the device has had the chance to get what loads tweaks, or to have it from the start
    nonisolated private static func tweaksMark(of id: String, _ phone: VirtualPhone) -> URL {
        // Devices with iOS 11 got the first one before there were any for them, and those with iOS 15 and 16 before AppSync Unified.
        folder(of: id).appendingPathComponent(phone.system < 12 ? "tweaks-11" : phone.system < 15 ? "tweaks" : "tweaks-appsync")
    }

    /// Adds what loads tweaks to a device that got Sileo or Cydia from an earlier version of the app, then starts it.
    private func addTweaks(to id: String, _ phone: VirtualPhone, then start: @escaping @MainActor () -> Void) {
        message = nil
        job = Job(id: id, step: "Adding support for tweaks", fraction: 0)
        task = Task { [weak self] in
            let result = await Self.run { _ in
                // This only happens once. Without it, the device works as before.
                try Data().write(to: Self.tweaksMark(of: id, phone))
                guard let packages = Bundle.main.url(forResource: phone.system < 12 ? "cydia-64" : "sileo-\(phone.system)", withExtension: "tar.gz") else { return }
                let folder = Self.folder(of: id)
                let disk = try VirtualPhone.disk(base: folder.appendingPathComponent("base", isDirectory: true),
                                                 changes: folder.appendingPathComponent("changes", isDirectory: true))
                try Tweaks.add(to: disk, system: phone.system, packages: packages)
            } report: { _, _ in }
            guard let self else { return }
            finished(id, result)
            start()
        }
    }

    /// Finishes what Cydia was asked for on iOS 7 to 9, then starts the device.
    private func installPackages(_ id: String, then start: @escaping @MainActor () -> Void) {
        message = nil
        job = Job(id: id, step: "Installing packages", fraction: 0)
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task { [weak self] in
            let result = await Self.run { _ in
                let folder = Self.folder(of: id)
                let serial = folder.appendingPathComponent("packages.log")
                try? FileManager.default.removeItem(at: serial)
                // It only tries once. What fails stays in the log, and Cydia can be asked again.
                defer { try? FileManager.default.removeItem(at: Self.console(of: id)) }
                try LightTouchDevices.installPackages(
                    base: folder.appendingPathComponent("base", isDirectory: true),
                    changes: folder.appendingPathComponent("changes", isDirectory: true),
                    bootroms: Self.bootROMFolder, serial: serial, boot: Self.boot)
            } report: { _, _ in }
            guard let self else { return }
            finished(id, result)
            if case .success = result { start() }
        }
    }

    /// Changes a device from an earlier version of the app, then starts it.
    private func repair(_ repair: LightTouchDevices.Repair, of id: String, then start: @escaping @MainActor () -> Void) {
        // Each time that a device loses its power can need it again.
        if repair == .cut {
            try? FileManager.default.removeItem(at: Self.folder(of: id).appendingPathComponent(repair.rawValue))
        } else {
            repaired.insert(id + repair.rawValue)
        }
        message = nil
        job = Job(id: id, step: repair.step, fraction: 0)
        task = Task { [weak self] in
            let result = await Self.run { _ in
                let folder = Self.folder(of: id)
                let substrate = repair == .tweaks ? try await Self.getSubstrate() : nil
                try await LightTouchDevices.repair(
                    repair, base: folder.appendingPathComponent("base", isDirectory: true),
                    changes: folder.appendingPathComponent("changes", isDirectory: true),
                    work: Self.workFolder.appendingPathComponent("disk", isDirectory: true), substrate: substrate)
            } report: { _, _ in }
            guard let self else { return }
            finished(id, result)
            // Without that, the device works as before.
            start()
        }
    }

    // MARK: Files of a device

    /// Whether they can be read while the device is off
    static func canOpenFiles(board: String) -> Bool { !LightTouchDevices.encryptsData(board) }

    /// The disk of a device that is off
    func files(of id: String, version: String, board: String) -> DeviceFiles? {
        guard task == nil, installed.contains(id), lighttouch_state() != Int32(QEMU_IOS_STATE_RUNNING.rawValue) else { return nil }
        message = nil
        let folder = Self.folder(of: id)
        if VirtualPhone.board(board, version: version) != nil {
            let disk = StoredDisk(
                base: folder.appendingPathComponent("base/\(VirtualPhone.File.disk)"),
                changes: folder.appendingPathComponent("changes/\(VirtualPhone.File.disk)"),
                work: Self.workFolder.appendingPathComponent("disk", isDirectory: true), version: version, isImage: true)
            return DeviceFiles(disk, version: version, board: nil, log: Self.console(of: id))
        }
        guard let board = Board(rawValue: board) else { return nil }
        let disk = StoredDisk(
            base: folder.appendingPathComponent("base", isDirectory: true),
            changes: folder.appendingPathComponent("changes", isDirectory: true),
            work: Self.workFolder.appendingPathComponent("disk", isDirectory: true), version: version)
        return DeviceFiles(disk, version: version, board: board, log: Self.console(of: id))
    }

    // MARK: Removing

    /// Takes back everything that the device has saved.
    func erase(_ id: String) {
        remove(Self.folder(of: id).appendingPathComponent("changes"), of: id, done: "It is as new again.")
    }

    func delete(_ id: String) {
        remove(Self.folder(of: id), of: id, done: "Deleted.")
        if task == nil { try? Self.keepDownloads(of: [], for: id) }
        reload()
    }

    private func remove(_ url: URL, of id: String, done: String) {
        guard task == nil, lighttouch_state() != Int32(QEMU_IOS_STATE_RUNNING.rawValue) else { return }
        do {
            try LightTouchDevices.remove(url)
            message = (id, done)
        } catch {
            message = (id, error.localizedDescription)
        }
    }
}
