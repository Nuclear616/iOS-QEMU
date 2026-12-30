// Does what the app does with the iPhone 5s, but on a computer.
//
// VirtualPhoneTest setup <ipsw> <kernel> <tree.bin> <changes.bin> <engine> <new device>
//     Sets the device up. engine is a qemu-system-aarch64 with engine/lighttouch/patches and engine/ios64/engine-patches.
// VirtualPhoneTest arguments <kernel> <tree.bin> <changes.bin> <device> <serial log>
//     Prints the arguments to start it with, one per line, and writes the files that they name.

import FirmwareKit
import Foundation

let command = Array(CommandLine.arguments.dropFirst())
func url(_ index: Int) -> URL { URL(fileURLWithPath: command[index]) }
func parts(_ index: Int) -> VirtualPhone.Parts { .init(kernel: url(index), tree: url(index + 1), changes: url(index + 2)) }

/// Whether the picture has more colors than Apple's logo, as DeviceLibrary finds that out
func showsInterface(_ picture: URL) -> Bool {
    guard let data = try? Data(contentsOf: picture) else { return false }
    var colors = Set<Int>()
    for place in stride(from: 32, to: data.count - 3, by: 3 * 45) {
        colors.insert(Int(data[place]) >> 3 << 10 | Int(data[place + 1]) >> 3 << 5 | Int(data[place + 2]) >> 3)
    }
    return colors.count > 64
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
    var powerdown: Date?
    while process.isRunning, -start.timeIntervalSinceNow < run.timeout {
        Thread.sleep(forTimeInterval: 1)
        if let time = powerdown {
            if Date() >= time {
                powerdown = .distantFuture
                print("boot: turning it off after \(Int(-start.timeIntervalSinceNow)) s")
                send(#"{"execute":"system_powerdown"}"#)
            }
        } else if showsInterface(picture) {
            print("boot: the interface is up after \(Int(-start.timeIntervalSinceNow)) s")
            powerdown = Date().addingTimeInterval(run.powerdown?.delay ?? 0)
        } else {
            send(#"{"execute":"screendump","arguments":{"filename":"\#(picture.path)"}}"#)
        }
    }
    let exited = !process.isRunning
    print("boot: it ran for \(Int(-start.timeIntervalSinceNow)) s, and \(exited ? "turned itself off" : "has to be stopped")")
    if !exited { process.terminate() }
    process.waitUntilExit()
    return (exited, powerdown != nil)
}

switch command.first {
case "setup" where command.count == 7:
    let engine = url(5), device = url(6)
    let work = device.appendingPathComponent("work", isDirectory: true)
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    let entry = try JSONDecoder().decode(FirmwareEntry.self, from: Data(contentsOf: url(1).appendingPathExtension("json")))
    let start = Date()
    try VirtualPhone.setUp(entry, ipsw: url(1), parts: parts(2), at: device.appendingPathComponent("base", isDirectory: true), work: work) {
        print(String(format: "%6.1f s %3.0f%% %@", -start.timeIntervalSinceNow, $1 * 100, $0 as NSString))
    } boot: { try boot($0, engine: engine) }
    try FileManager.default.removeItem(at: work)
case "arguments" where command.count == 6:
    print(try VirtualPhone.arguments(
        base: url(4).appendingPathComponent("base", isDirectory: true),
        changes: url(4).appendingPathComponent("changes", isDirectory: true), parts: parts(1), serial: url(5),
        work: url(4).appendingPathComponent("start", isDirectory: true)).joined(separator: "\n"))
default:
    print("See main.swift for the arguments.")
    exit(2)
}

/// The app's Sources/JIT.c has the real one.
func engine_code_size() -> Int { 256 << 20 }
