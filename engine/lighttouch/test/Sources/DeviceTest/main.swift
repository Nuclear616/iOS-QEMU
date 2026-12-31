// Does what the app does with a device, but on a computer.
//
// DeviceTest setup <catalog> <id> <ipsw> <boot ROMs> <guest tools> <engine> <machines.json> <new device>
//     Sets a device up. engine is a qemu-system-arm of Light Touch's engine, and machines.json the list of its
//     machines as LightTouchDevice prints it. It gets Cydia or Installer from the folder
//     JAILBREAK, and it trusts the certificate authority of the engine in the file AUTHORITY. With SETUP_ASSISTANT,
//     it starts with the setup assistant. Some versions need a second firmware, the file SIBLING, see siblingID(of:).
// DeviceTest arguments <device> <boot ROMs> <serial log> <machines.json> <root certificates> <authority>
//     Prints the arguments to start it with, one per line.
// DeviceTest packages <device> <boot ROMs> <engine> <serial log of the last start> <machines.json>
//     Finishes what Cydia was asked for on iOS 7 to 9, as starting it does.
// DeviceTest repair <the nand folder in a device's changes>
//     Puts the flash of a stopped iPhone or iPod touch 1G in order, as starting it does.
// DeviceTest update <device> <new folder> [cut]
//     Changes a device from an earlier version of the app, and one whose power was cut
// DeviceTest disk <device> <new folder> [ls <path> | get <path> <file> | put <file> <path> | mkdir <path> | rm <path>
//                  | mv <path> <name> | free <path> | install <ipa file> | uninstall <bundle ID> | apps]...
//     Looks at the files of a stopped device, and changes them.
// DeviceTest volumes <device> <new folder>
//     Writes the volumes of a stopped device (2.0 or later) as HFS+ images, to look at its logs and files.

import FirmwareKit
import Foundation
import HostRuntime

let command = Array(CommandLine.arguments.dropFirst())
func url(_ index: Int) -> URL { URL(fileURLWithPath: command[index]) }

func useMachines(_ file: URL) throws {
    struct List: Decodable { var machines: [DeviceInfo] }
    LightTouchDevices.use(try JSONDecoder().decode(List.self, from: Data(contentsOf: file)).machines)
}

/// Tells a running engine what the app calls its functions for.
final class Monitor: @unchecked Sendable {
    private let input = Pipe(), output = Pipe()
    private let lock = NSLock()
    private var answers = ""
    private var asked = Date.distantPast

    init(of process: Process) {
        process.standardInput = input
        process.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { [weak self] file in
            let text = String(decoding: file.availableData, as: UTF8.self)
            if text.isEmpty { file.readabilityHandler = nil }
            self?.lock.withLock { self?.answers += text }
        }
        send(#"{"execute":"qmp_capabilities"}"#)
    }

    func send(_ command: String) { try? input.fileHandleForWriting.write(contentsOf: Data(command.utf8)) }

    /// Asks the agent in the guest every few seconds whether the screen is locked. Only a home screen that is up knows.
    func hasHomeScreen() -> Bool {
        if asked.timeIntervalSinceNow < -5 {
            asked = Date()
            let agent = #""arguments":{"path":"/machine","property":"agent-"#
            send(#"{"execute":"qom-get",\#(agent)result"}}{"execute":"qom-set",\#(agent)request","value":"home lockstatus\n"}}"#)
        }
        return lock.withLock { answers.contains(#""home 0\n"#) }
    }
}

/// Runs the engine as DeviceLibrary does, until it stops or its log has the text.
@Sendable func boot(_ run: LightTouchDevices.Run, engine: URL) throws -> (exited: Bool, sawMarker: Bool) {
    print("boot: \(run.arguments.joined(separator: " "))")
    let process = Process()
    process.executableURL = engine
    process.arguments = run.arguments.dropFirst() + ["-qmp", "stdio"]
    let monitor = Monitor(of: process)
    try process.run()
    let end = Date().addingTimeInterval(run.timeout)
    var sawStop = false
    var powerdown: Date?
    while process.isRunning, !sawStop, Date() < end {
        Thread.sleep(forTimeInterval: 0.3)
        let log = (try? String(contentsOf: run.serial, encoding: .isoLatin1)) ?? ""
        sawStop = run.stop.map(log.contains) ?? false
        if let request = run.powerdown, powerdown == nil, log.contains(request.marker) || monitor.hasHomeScreen() {
            powerdown = Date().addingTimeInterval(request.delay)
            print("boot: the home screen is up")
        }
        if let time = powerdown, Date() >= time {
            powerdown = .distantFuture
            print("boot: asking the device to turn itself off")
            monitor.send(#"{"execute":"system_powerdown"}"#)
        }
    }
    if run.powerdown != nil, powerdown == nil, process.isRunning {
        print("boot: the time is up, asking the device to turn itself off")
        monitor.send(#"{"execute":"system_powerdown"}"#)
        let end = Date().addingTimeInterval(60)
        while process.isRunning, Date() < end { Thread.sleep(forTimeInterval: 0.3) }
    }
    let exited = !process.isRunning
    if !exited { process.terminate() }
    process.waitUntilExit()
    return (exited, sawStop || powerdown != nil)
}

switch command.first {
case "setup" where command.count == 9:
    try useMachines(url(7))
    let engine = url(6)
    let device = url(8)
    let work = device.appendingPathComponent("work", isDirectory: true)
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    try await LightTouchDevices.setUp(
        .init(catalog: url(1), id: command[2], ipsw: url(3),
              sibling: ProcessInfo.processInfo.environment["SIBLING"].map(URL.init(fileURLWithPath:)),
              bootroms: url(4), guestTools: url(5),
              jailbreak: ProcessInfo.processInfo.environment["JAILBREAK"].map(URL.init(fileURLWithPath:)),
              cydia1: ProcessInfo.processInfo.environment["JAILBREAK"].map { URL(fileURLWithPath: $0 + "/cydia-1.tar.gz") },
              showsSetupAssistant: ProcessInfo.processInfo.environment["SETUP_ASSISTANT"] != nil,
              authority: ProcessInfo.processInfo.environment["AUTHORITY"].map(URL.init(fileURLWithPath:))),
        at: device.appendingPathComponent("base", isDirectory: true), work: work,
        progress: { print(String(format: "%3.0f%% %@", $1 * 100, $0 as NSString)) },
        boot: { try boot($0, engine: engine) })
    try FileManager.default.removeItem(at: work)
case "arguments" where command.count == 7:
    try useMachines(url(4))
    let arguments = try LightTouchDevices.arguments(
        base: url(1).appendingPathComponent("base", isDirectory: true),
        changes: url(1).appendingPathComponent("changes", isDirectory: true), bootroms: url(2), serial: url(3),
        https: (url(5), url(6)))
    print(arguments.joined(separator: "\n"))
case "packages" where command.count == 6:
    try useMachines(url(5))
    let engine = url(3)
    let base = url(1).appendingPathComponent("base", isDirectory: true)
    guard LightTouchDevices.hasWaitingPackages(base: base, serial: url(4)) else {
        print("nothing to do")
        break
    }
    try LightTouchDevices.installPackages(
        base: base, changes: url(1).appendingPathComponent("changes", isDirectory: true), bootroms: url(2),
        serial: url(1).appendingPathComponent("packages.log"), boot: { try boot($0, engine: engine) })
    print("done")
case "update" where command.count == 3 || command.count == 4 && command[3] == "cut":
    let base = url(1).appendingPathComponent("base", isDirectory: true)
    let changes = url(1).appendingPathComponent("changes", isDirectory: true)
    for repair in LightTouchDevices.neededRepairs(base: base, changes: changes, wasCut: command.count == 4) {
        print(repair.step)
        try await LightTouchDevices.repair(repair, base: base, changes: changes, work: url(2))
    }
    print("done")
case "repair" where command.count == 2:
    let start = Date()
    print(try N45FTL.repair(nand: url(1)) ? "repaired" : "nothing to do", String(format: "in %.2f s", -start.timeIntervalSinceNow))
case "disk" where command.count >= 3:
    let started = Date()
    func tell(_ text: String) { print(String(format: "%6.1f s  ", Date().timeIntervalSince(started)) + text) }
    let base = url(1).appendingPathComponent("base", isDirectory: true)
    let changes = url(1).appendingPathComponent("changes", isDirectory: true)
    // A 64-bit device has an image as its disk.
    let image = base.appendingPathComponent("disk.img"), hasImage = FileManager.default.fileExists(atPath: image.path)
    let disk = hasImage ? try DeviceDisk(image: image, changes: changes.appendingPathComponent("disk.img"), work: url(2))
        : try DeviceDisk(base: base, changes: changes, work: url(2))
    tell("open")
    let lock = hasImage ? nil : try DeviceLock.read(base: base)
    let version = lock?.productVersion ?? "11.0", board = lock?.board.flatMap(Board.init(rawValue:)) ?? .n42
    var index = 3
    func next() -> String { index += 1; return command[index - 1] }
    while index < command.count {
        switch next() {
        case "ls":
            for item in try disk.contents(of: next()) {
                print(String(item.mode, radix: 8), item.uid, item.gid, item.size, item.modified.ISO8601Format(), item.path,
                      item.destination.map { "-> " + $0 } ?? "")
            }
        case "get": try disk.read(next()).write(to: URL(fileURLWithPath: next()))
        case "put": try disk.write(contentsOf: URL(fileURLWithPath: next()), to: next())
        case "mkdir": try disk.makeFolder(next())
        case "rm": try disk.remove(next())
        case "mv": try disk.rename(next(), to: next())
        case "free": print(try disk.freeSpace(at: next()))
        case "apps": for app in try AppPackage.apps(on: disk, version: version) { print(app) }
        case "install":
            let app = try AppPackage(URL(fileURLWithPath: next()))
            print(app.name, app.bundleID, app.version ?? "", app.minimumVersion ?? "", app.size)
            if let problem = app.problem(version: version, board: board) { fatalError(problem) }
            try app.install(on: disk, version: version)
        case "uninstall":
            let id = next()
            for app in try AppPackage.apps(on: disk, version: version) where app.bundleID == id {
                try AppPackage.uninstall(app, from: disk, version: version)
            }
        case let other: fatalError(other)
        }
    }
    tell("done")
    try await disk.save { tell($0) }
    tell("saved")
case "volumes" where command.count == 3:
    try FileManager.default.createDirectory(at: url(2), withIntermediateDirectories: false)
    for volume in try VolumeRebuild.rebuild(base: url(1).appendingPathComponent("base/nand", isDirectory: true),
                                            overlay: url(1).appendingPathComponent("changes", isDirectory: true),
                                            into: url(2)) {
        print(volume)
    }
default:
    print("See main.swift for the arguments.")
    exit(2)
}

/// The app's Sources/JIT.c has the real one.
func engine_code_size() -> Int { 256 << 20 }
