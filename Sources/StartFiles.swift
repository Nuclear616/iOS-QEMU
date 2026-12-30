import Foundation

/// Small files that the kernel of 64-bit iOS writes to the device's disk each time before iOS starts, see
/// engine/ios64/kernel-patches/0218-files-from-the-start.patch.
struct StartFiles {
    private(set) var data = Data()

    /// Without contents, the file is removed. The folder has to exist or come first.
    mutating func add(_ path: String, _ contents: Data, owner: UInt32, mode: UInt32 = 0o100644) {
        let name = Data(path.utf8)
        for number in [mode, owner, owner, UInt32(name.count), UInt32(contents.count)] {
            withUnsafeBytes(of: number.littleEndian) { data.append(contentsOf: $0) }
        }
        data += name + [0] + contents + [0]
        while data.count % 4 != 0 { data.append(0) }
    }

    mutating func addLink(_ path: String, to target: String) {
        add(path, Data(target.utf8), owner: 0, mode: 0o120755)
    }

    /// A path that is there already stays as it is.
    private mutating func addFolder(_ path: String) {
        add(path, Data(), owner: 0, mode: 0o040755)
    }

    /// mediaserverd's driver for the sound of the emulated machine
    mutating func addSound(_ driver: Data, info: Data) {
        let folder = "/Library/Audio/Plug-Ins/HAL/sound.driver"
        addFolder(folder)
        add(folder + "/Info.plist", info, owner: 0)
        add(folder + "/sound", driver, owner: 0, mode: 0o100755)
    }

    init(system: Int, cellular: Cellular, symbol: Cellular.Symbol, zone: TimeZone = .current) {
        // Zones that got their names after iOS 11, and the ones there that have been like them
        let newer = [
            "Europe/Kyiv": "Europe/Kiev", "America/Nuuk": "America/Godthab", "America/Ciudad_Juarez": "America/Ojinaga",
            "America/Coyhaique": "America/Punta_Arenas", "Asia/Qostanay": "Asia/Almaty", "Pacific/Kanton": "Pacific/Enderbury"
        ]
        addLink("/private/var/db/timezone/localtime", to: "/usr/share/zoneinfo/" + (newer[zone.identifier] ?? zone.identifier))
        guard system < 16 else { return } // It has another structure there.
        add("/private/var/mobile/Library/SpringBoard/statusBarOverrides",
            cellular.isOn ? Self.statusBar(cellular, symbol) : Data(), owner: 501)
    }

    /// What iOS 11's status bar shows in place of what it finds out itself: UIKit's structure StatusBarOverrideData
    private static func statusBar(_ cellular: Cellular, _ symbol: Cellular.Symbol) -> Data {
        let values = 48
        var bar = Data(count: 0xaa8)
        func put(_ number: Int32, at offset: Int) {
            withUnsafeBytes(of: number.littleEndian) { bar.replaceSubrange(offset..<offset + 4, with: $0) }
        }
        // The symbols that shall be there: the bars, the name, the kind of network
        for item in [3, 4, 5] {
            bar[item] = 1
            bar[values + item] = 1
        }
        // The values below that count: the bars, the name and what it is, and the kind of network
        bar[35] = 1 << 2 | 1 << 3 | 1 << 7
        put(Int32(cellular.bars), at: values + 168)
        for offset in [172, 272] {
            let name = Data(cellular.name.utf8.prefix(99))
            bar.replaceSubrange(values + offset..<values + offset + name.count, with: name)
        }
        if symbol == .lte {
            bar[36] = 1 << 2
            put(4, at: values + 1608)
        } else {
            bar[5] = 0
            bar[values + 5] = 0
        }
        return bar
    }
}
