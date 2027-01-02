import FirmwareKit
import Foundation
import HostRuntime

/// The files and apps of a device, while the user looks at them
@MainActor
final class DeviceFiles: ObservableObject, Identifiable {
    enum Phase: Equatable {
        case opening, open
        case working(String, Double?)
        case closed(String)
    }

    let version: String
    @Published private(set) var phase = Phase.opening
    @Published private(set) var apps: [AppPackage.Installed] = []
    /// That are not saved yet
    @Published private(set) var hasChanges = false
    /// Counts the changes, for the pages that show a folder.
    @Published private(set) var revision = 0
    @Published var message: String?
    let savesAtOnce: Bool
    /// A 64-bit device installs apps itself when it starts, if it has appinst.
    @Published private(set) var installsAtStart = false
    var takesApps: Bool { board != nil || installsAtStart }
    /// Where its script looks for IPA files (guest/make-sileo.py)
    private static let installFolder = "/private/var/mobile/Install", installers = ["/private/var/jb/usr/bin/appinst", "/usr/bin/appinst"]
    private let board: Board?
    private let disk: any DiskAccess
    /// What the device wrote during its last start, if there is such a file
    let log: URL?

    init(_ disk: any DiskAccess, version: String, board: Board?, log: URL? = nil) {
        (self.disk, self.version, self.board, savesAtOnce) = (disk, version, board, disk.savesAtOnce)
        self.log = log.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    func open() async {
        do {
            try await disk.open()
            try await findApps()
            installsAtStart = false
            if board == nil {
                for installer in Self.installers where (try? await disk.item(at: installer, followsLast: true)) != nil { installsAtStart = true }
            }
            hasChanges = false
            phase = .open
        } catch {
            phase = .closed(error.localizedDescription)
        }
        revision += 1
    }

    private func findApps() async throws {
        apps = try await disk.apps().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Reads something from the disk.
    func read<Result: Sendable>(_ action: @Sendable (any DiskAccess) async throws -> Result) async throws -> Result {
        try await action(disk)
    }

    /// Changes something on the disk, and says so if it does not work.
    @discardableResult
    func change(_ action: @Sendable (any DiskAccess) async throws -> Void) async -> Bool {
        do {
            try await action(disk)
            hasChanges = !savesAtOnce
            revision += 1
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    /// Writes the changes to the device, and opens its disk again.
    func save() async {
        guard !savesAtOnce else { return await open() }
        phase = .working("Saving", nil)
        do {
            try await disk.save()
            await open()
        } catch {
            phase = .closed("The changes could not be saved, and the device is as it was before. \(error.localizedDescription)")
        }
    }

    func close() async { await disk.close() }

    // MARK: Apps

    func install(_ file: URL) async {
        let isOutside = file.startAccessingSecurityScopedResource()
        defer { if isOutside { file.stopAccessingSecurityScopedResource() } }
        // If the app can't be installed, these must not go with it.
        if hasChanges { await save() }
        guard phase == .open, takesApps else { return }
        phase = .working("Reading \(file.lastPathComponent)", nil)
        do {
            let app = try await Task.detached { try AppPackage(file) }.value
            guard let board else { return try await leave(app, file) }
            if let problem = app.problem(version: version, board: board) { throw LightTouchDevices.Failure(problem) }
            phase = .working("Installing \(app.name)", 0)
            try await disk.install(app, from: file) { fraction in
                Task { @MainActor [weak self] in
                    if case .working(let text, .some) = self?.phase { self?.phase = .working(text, fraction) }
                }
            }
            await save()
            guard phase == .open else { return }
            message = savesAtOnce ? "\(app.name) is installed. It is on the Home screen."
                : "\(app.name) is installed. It is on the Home screen the next time that you start the device."
        } catch {
            message = error.localizedDescription
            // Part of the app may be there already.
            await open()
        }
    }

    /// Puts the app where a 64-bit device finds it at its next start.
    private func leave(_ app: AppPackage, _ file: URL) async throws {
        if let problem = app.problem(on64BitVersion: version) { throw LightTouchDevices.Failure(problem) }
        phase = .working("Copying \(app.name)", nil)
        if try await disk.item(at: Self.installFolder, followsLast: true) == nil { try await disk.makeFolder(Self.installFolder) }
        let place = "\(Self.installFolder)/\(app.bundleID.replacingOccurrences(of: "/", with: "-")).ipa"
        if try await disk.item(at: place, followsLast: false) != nil { try await disk.remove(place) }
        try await disk.write(contentsOf: file, to: place)
        await save()
        guard phase == .open else { return }
        message = "\(app.name) is on the device. iOS installs it about a minute after the next start."
    }

    func uninstall(_ app: AppPackage.Installed) async {
        if hasChanges { await save() }
        guard phase == .open else { return }
        phase = .working("Deleting \(app.name)", nil)
        do {
            try await disk.uninstall(app)
            await save()
        } catch {
            message = error.localizedDescription
            await open()
        }
    }
}
