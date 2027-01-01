// Does what the app does with a 64-bit iPhone, but on a computer. The variables BOARD and
// VERSION name it, n51ap and 11 without them.
//
// VirtualPhoneTest setup <ipsw> <kernel> <tree.bin> <changes.bin> <engine> <new device>
//     Sets the device up. engine is a qemu-system-aarch64 with engine/lighttouch/patches and engine/ios64/engine-patches.
// VirtualPhoneTest arguments <kernel> <tree.bin> <changes.bin> <device> <serial log>
//     Prints the arguments to start it with, one per line, and writes the files that they name. What the device saves
//     goes to a copy of its disk, or to the disk itself with IN_PLACE=1. SYMBOL is lte or wiFi, for the status bar.
// Cydia comes from the archive CYDIA, if there is one, and the driver for sound from SOUND. Run it in this folder.

import FirmwareKit
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let command = Array(CommandLine.arguments.dropFirst())
func url(_ index: Int) -> URL { URL(fileURLWithPath: command[index]) }
func parts(_ index: Int) -> VirtualPhone.Parts { .init(kernel: url(index), tree: url(index + 1), changes: url(index + 2),
                                                         sound: sound, soundInfo: sound.map { _ in URL(fileURLWithPath: "../sound/Info.plist") }, cydia: cydia) }
let phone = VirtualPhone.board(ProcessInfo.processInfo.environment["BOARD"] ?? "n51ap", version: ProcessInfo.processInfo.environment["VERSION"] ?? "11")!
let inPlace = ProcessInfo.processInfo.environment["IN_PLACE"] != nil
let sound = ProcessInfo.processInfo.environment["SOUND"].map(URL.init(fileURLWithPath:))
let symbol = Cellular.Symbol(rawValue: ProcessInfo.processInfo.environment["SYMBOL"] ?? "") ?? .wiFi
// A program that makes the PNG <to> of the HEIC <from>, as the app's ImageIO does
if let program = ProcessInfo.processInfo.environment["HEIC"] {
    PlainPictures.png = { picture in
        let from = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".heic")
        let to = from.appendingPathExtension("png")
        defer { [from, to].forEach { try? FileManager.default.removeItem(at: $0) } }
        guard (try? picture.write(to: from)) != nil else { return nil }
        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup(program), strdup(from.path), strdup(to.path), nil]
        defer { arguments.forEach { free($0) } }
        var child = pid_t(), status: Int32 = 0
        guard posix_spawn(&child, program, nil, nil, &arguments, nil) == 0 else { return nil }
        waitpid(child, &status, 0)
        return try? Data(contentsOf: to)
    }
}
let cydia = ProcessInfo.processInfo.environment["CYDIA"].map(URL.init(fileURLWithPath:))

// VirtualPhoneTest cache <ipsw> <folder> [<file>...]: gets the shared cache of iOS 15 or 16, for ../gl, and a list of all files
if command.first == "cache" {
    let archive = IPSWArchive(url(1)), folder = "System/Library/Caches/com.apple.dyld"
    let manifest = try PropertyListSerialization.propertyList(from: archive.read("BuildManifest.plist"), format: nil) as! [String: Any]
    let boards = [phone.board, "d201ap"], identities = manifest["BuildIdentities"] as! [[String: Any]]
    let identity = identities.first { boards.contains(($0["Info"] as! [String: Any])["DeviceClass"] as! String) }!
    let parts = identity["Manifest"] as! [String: [String: Any]]
    func member(_ part: String) -> String? { (parts[part]?["Info"] as? [String: Any])?["Path"] as? String }
    let disk = try SystemDisk(ipsw: url(1), member: member("OS")!)
    var place = folder
    let image = url(2).appendingPathComponent("system.dmg")
    if let system = member("Cryptex1,SystemOS") {
        try SystemDisk.extract(system, from: url(1), to: image) { _ in true }
        try disk.attach(image, at: "OS")
        place = "OS/" + folder
    }
    for name in try disk.list(place) where name.hasPrefix("dyld_shared_cache_arm64") {
        try disk.read("\(place)/\(name)").write(to: url(2).appendingPathComponent(name))
    }
    try? FileManager.default.removeItem(at: image)
    for file in command.dropFirst(3) {
        try disk.read(file).write(to: url(2).appendingPathComponent(file.replacingOccurrences(of: "/", with: "_")))
    }
    exit(0)
}

/// The picture in a PPM file as the engine has it for the app
func screen(_ picture: URL) -> [UInt8]? {
    // QEMU fills its rows up to a multiple of 4 bytes, which the format doesn't know.
    let row = (phone.width * 3 + 3) & ~3
    guard let data = try? Data(contentsOf: picture), data.count > row * phone.height else { return nil }
    let colors = [UInt8](data.suffix(row * phone.height))
    var screen = [UInt8](repeating: 0, count: phone.screenBytes)
    for y in 0..<phone.height {
        for x in 0..<phone.width {
            for part in 0..<3 { screen[(y * phone.width + x) * 4 + part] = colors[y * row + x * 3 + part] }
        }
    }
    return screen
}

/// Runs the engine as DeviceLibrary does.
func boot(_ run: LightTouchDevices.Run, engine: URL) throws -> (exited: Bool, sawMarker: Bool) {
    print("boot: \(run.arguments.joined(separator: " "))")
    let process = Process(), input = Pipe()
    process.executableURL = engine
    process.arguments = run.arguments.dropFirst().map { $0.replacingOccurrences(of: "split-wx=on,", with: "") } + ["-qmp", "stdio"]
    process.standardInput = input
    process.standardOutput = FileHandle.nullDevice
    func send(_ command: String) { try? input.fileHandleForWriting.write(contentsOf: Data(command.utf8)) }
    try process.run()
    send(#"{"execute":"qmp_capabilities"}"#)
    let picture = run.serial.deletingLastPathComponent().appendingPathComponent("picture.ppm")
    let start = Date()
    var first = VirtualPhone.Start(phone, turnOffAfter: run.powerdown?.delay)
    func note(_ text: String) { print("boot: \(text) after \(Int(-start.timeIntervalSinceNow)) s") }
    while process.isRunning, -start.timeIntervalSinceNow < run.timeout {
        Thread.sleep(forTimeInterval: 1)
        let hadInterface = first.sawInterface
        switch screen(picture)?.withUnsafeBytes({ first.step($0.baseAddress!) }) ?? first.step(nil) {
        case .wait: break
        case .pressHome:
            note("pressing Home")
            for isDown in [true, false] {
                send(#"{"execute":"input-send-event","arguments":{"events":[{"type":"key","data":"#
                     + #"{"down":\#(isDown),"key":{"type":"qcode","data":"f1"}}}]}}"#)
                Thread.sleep(forTimeInterval: 0.15)
            }
        case .turnOff:
            note("turning it off")
            send(#"{"execute":"system_powerdown"}"#)
        }
        if first.sawInterface, !hadInterface { note("the interface is up") }
        if !first.sawInterface { send(#"{"execute":"screendump","arguments":{"filename":"\#(picture.path)"}}"#) }
    }
    let exited = !process.isRunning
    print("boot: it ran for \(Int(-start.timeIntervalSinceNow)) s, and \(exited ? "turned itself off" : "has to be stopped")")
    if !exited { process.terminate() }
    process.waitUntilExit()
    return (exited, first.sawInterface)
}

switch command.first {
case "setup" where command.count == 7:
    let engine = url(5), device = url(6)
    let work = device.appendingPathComponent("work", isDirectory: true)
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    let entry = try JSONDecoder().decode(FirmwareEntry.self, from: Data(contentsOf: url(1).appendingPathExtension("json")))
    let start = Date()
    try phone.setUp(entry, ipsw: url(1), parts: parts(2), at: device.appendingPathComponent("base", isDirectory: true), work: work) {
        print(String(format: "%6.1f s %3.0f%% %@", -start.timeIntervalSinceNow, $1 * 100, $0 as NSString))
    } boot: { try boot($0, engine: engine) }
    try FileManager.default.removeItem(at: work)
case "arguments" where command.count == 6:
    let base = url(4).appendingPathComponent("base", isDirectory: true)
    let changes = inPlace ? nil : url(4).appendingPathComponent("changes", isDirectory: true)
    print(try phone.arguments(
        base: base, changes: changes, parts: parts(1), serial: url(5),
        work: url(4).appendingPathComponent("start", isDirectory: true),
        files: StartFiles(system: phone.system, cellular: Cellular(), symbol: symbol,
                          assistant: VirtualPhone.hasAssistant(base: base, changes: changes))).joined(separator: "\n"))
case "hello" where command.count == 2:
    // hello <disk>: the next start begins with the setup assistant
    try VirtualPhone.showSetupAssistant(on: url(1))
case "renew" where command.count == 3:
    // renew <device's folder with the disk> <changes.bin>: brings the changes to iOS's libraries up to date
    try phone.renewLibraries(in: url(1), Data(contentsOf: url(2)))
case "tweaks" where command.count == 4:
    // tweaks <disk> <sileo-…tar.gz> <version>: adds what loads tweaks to a disk that has Sileo
    print(try Tweaks.add(to: url(1), system: Int(command[3])!, packages: url(2)) ? "added" : "nothing to do")
default:
    print("See main.swift for the arguments.")
    exit(2)
}

/// The app's Sources/JIT.c has the real one.
func engine_code_size() -> Int { 256 << 20 }
