import FirmwareKit
import Foundation

/// How the app gets at the files of a device: on its disk while it is off, or through its helper while it runs.
/// An actor, so that nothing of it is done on the main thread.
protocol DiskAccess: Actor {
    /// Whether every change counts at once, and not only after save().
    nonisolated var savesAtOnce: Bool { get }

    func open() async throws
    /// The disk has to be opened again after this.
    func save() async throws
    func close() async

    func contents(of path: String) async throws -> [DeviceDisk.Item]
    func item(at path: String, followsLast: Bool) async throws -> DeviceDisk.Item?
    func read(_ path: String) async throws -> Data
    func write(_ data: Data, to path: String) async throws
    func write(contentsOf file: URL, to path: String) async throws
    func makeFolder(_ path: String) async throws
    func remove(_ path: String) async throws
    func rename(_ path: String, to name: String) async throws
    func setMode(_ path: String, _ mode: UInt16) async throws

    func apps() async throws -> [AppPackage.Installed]
    /// The app has been read from the file.
    func install(_ app: AppPackage, from file: URL, progress: @escaping @Sendable (Double) -> Void) async throws
    func uninstall(_ app: AppPackage.Installed) async throws
}

/// The disk of a device that is off
actor StoredDisk: DiskAccess {
    nonisolated let savesAtOnce = false
    private let base: URL, changes: URL, work: URL, version: String, isImage: Bool
    private var opened: DeviceDisk?

    /// With isImage, base and changes are images of the disk, and otherwise folders of a device with flash.
    init(base: URL, changes: URL, work: URL, version: String, isImage: Bool = false) {
        (self.base, self.changes, self.work, self.version, self.isImage) = (base, changes, work, version, isImage)
    }

    private var disk: DeviceDisk {
        get throws {
            guard let opened else { throw LightTouchDevices.Failure("The disk is not open.") }
            return opened
        }
    }

    func open() throws {
        close()
        opened = isImage ? try DeviceDisk(image: base, changes: changes, work: work)
            : try DeviceDisk(base: base, changes: changes, work: work)
    }

    func save() async throws {
        try await disk.save()
        close()
    }

    func close() {
        opened = nil
        try? LightTouchDevices.remove(work)
    }

    func contents(of path: String) throws -> [DeviceDisk.Item] { try disk.contents(of: path) }
    func item(at path: String, followsLast: Bool) throws -> DeviceDisk.Item? {
        try disk.item(at: path, followsLast: followsLast)
    }
    func read(_ path: String) throws -> Data { try disk.read(path) }
    func write(_ data: Data, to path: String) throws { try disk.write(data, to: path) }
    func write(contentsOf file: URL, to path: String) throws { try disk.write(contentsOf: file, to: path) }
    func makeFolder(_ path: String) throws { try disk.makeFolder(path) }
    func remove(_ path: String) throws { try disk.remove(path) }
    func rename(_ path: String, to name: String) throws { try disk.rename(path, to: name) }
    func setMode(_ path: String, _ mode: UInt16) throws { try disk.setAttributes(path, mode: mode) }

    func apps() throws -> [AppPackage.Installed] { isImage ? [] : try AppPackage.apps(on: disk, version: version) }
    func install(_ app: AppPackage, from file: URL, progress: @escaping @Sendable (Double) -> Void) throws {
        try app.install(on: disk, version: version, progress: progress)
    }
    func uninstall(_ app: AppPackage.Installed) throws { try AppPackage.uninstall(app, from: disk, version: version) }
}
