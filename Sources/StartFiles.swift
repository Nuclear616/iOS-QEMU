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

    /// With the full look, iOS 16 has its widgets, and see-through backgrounds that it is slow to draw. assistant is whether the
    /// setup assistant comes, see VirtualPhone.hasAssistant.
    init(system: Int, cellular: Cellular, symbol: Cellular.Symbol, fullLook: Bool = false, assistant: Bool = false, zone: TimeZone = .current) {
        // Zones that got their names after iOS 11, and the ones there that have been like them
        let newer = [
            "Europe/Kyiv": "Europe/Kiev", "America/Nuuk": "America/Godthab", "America/Ciudad_Juarez": "America/Ojinaga",
            "America/Coyhaique": "America/Punta_Arenas", "Asia/Qostanay": "Asia/Almaty", "Pacific/Kanton": "Pacific/Enderbury"
        ]
        addLink("/private/var/db/timezone/localtime", to: "/usr/share/zoneinfo/" + (newer[zone.identifier] ?? zone.identifier))
        add("/private/var/mobile/Library/SpringBoard/statusBarOverrides",
            Self.statusBar(cellular, symbol, system < 12 ? .ios11 : system < 13 ? .ios12 : system < 14 ? .ios13 : system < 15 ? .ios14 : system < 16 ? .ios15 : .ios16), owner: 501)
        // It looks for the iPhone SE's settings of the sound, and only has those of the iPhone 8.
        if system >= 16 { addLink("/Library/Audio/Tunings/N69", to: "D20") }
        if system >= 13 {
            let folder = "/private/var/db/com.apple.xpc.launchd"
            addFolder(folder)
            add(folder + "/disabled.plist", Services.disabled(system: system, widgets: fullLook, assistant: assistant), owner: 0)
            // These count more than the device's own settings, and leave its file as it is.
            addFolder("/private/var/Managed Preferences")
            addFolder("/private/var/Managed Preferences/mobile")
            add("/private/var/Managed Preferences/mobile/com.apple.Accessibility.plist", fullLook ? Services.asChosen : Services.lessToDraw, owner: 501)
            add("/private/var/mobile/Library/Preferences/com.apple.assistant.support.plist", Services.noDictation, owner: 501, mode: 0o100600)
        }
    }

    /// Where the parts of UIKit's structure StatusBarOverrideData are. It has a byte for each symbol, bits for the values
    /// that count, and then StatusBarData with a byte for each symbol and the values.
    private struct StatusBarLayout {
        var size: Int, values: Int
        /// Among the symbols: the bars, the name, the kind of network
        var barsItem: Int, nameItem: Int, networkItem: Int
        /// The byte with the first bits, and the bits of those values and of what the name is on its own
        var bits: Int, barsBit: Int, nameBits: [Int], networkBit: Int
        /// Among the values. The name may have a second place, for when there is less room.
        var bars: Int, names: [Int], network: Int
        /// The bars of Wi-Fi and their bit. From iOS 12 on, the symbol for Wi-Fi is only there if the telephony names a SIM
        /// that carries the data, and there is none.
        var wiFiBars: (Int, bit: Int)?

        static let ios11 = StatusBarLayout(
            size: 0xaa8, values: 48, barsItem: 3, nameItem: 4, networkItem: 5,
            bits: 35, barsBit: 2, nameBits: [3, 7], networkBit: 10, bars: 168, names: [172, 272], network: 1608)
        /// As +[UIStatusBar getData:forRequestedData:withOverrides:] of 12.5.8, 13.7, 14.8, 15.8.8 and 16.7.16 reads it. Since 13, there is a
        /// field for Low Data Mode after the bars of Wi-Fi.
        static let ios12 = StatusBarLayout(
            size: 0xd58, values: 56, barsItem: 4, nameItem: 6, networkItem: 9,
            bits: 41, barsBit: 4, nameBits: [6], networkBit: 15, bars: 0x1b4, names: [0x1bc], network: 0x824,
            wiFiBars: (0x820, bit: 14))
        static let ios13 = like13(bits: 42), ios14 = like13(bits: 43), ios15 = like13(bits: 44, size: 0xf60)
        private static func like13(bits: Int, size: Int = 0xd60) -> Self { StatusBarLayout(
            size: size, values: 56, barsItem: 4, nameItem: 6, networkItem: 9,
            bits: bits, barsBit: 4, nameBits: [6, 11], networkBit: 15, bars: 0x1b4, names: [0x1bc], network: 0x82c,
            wiFiBars: (0x824, bit: 14)) }
        static let ios16 = StatusBarLayout(
            size: 0xf68, values: 64, barsItem: 4, nameItem: 6, networkItem: 9,
            bits: 46, barsBit: 4, nameBits: [6, 11], networkBit: 15, bars: 0x1b8, names: [0x1c0, 0x288], network: 0x830,
            wiFiBars: (0x828, bit: 14))
    }

    /// What the status bar shows in place of what iOS finds out itself
    private static func statusBar(_ cellular: Cellular, _ symbol: Cellular.Symbol, _ layout: StatusBarLayout) -> Data {
        var bar = Data(count: layout.size)
        func put(_ number: Int32, at offset: Int) {
            withUnsafeBytes(of: number.littleEndian) { bar.replaceSubrange(offset..<offset + 4, with: $0) }
        }
        func use(_ bit: Int) { bar[layout.bits + bit / 8] |= 1 << (bit % 8) }
        func show(_ item: Int) {
            bar[item] = 1
            bar[layout.values + item] = 1
        }
        func show(network: Int32) {
            show(layout.networkItem)
            use(layout.networkBit)
            put(network, at: layout.values + layout.network)
        }
        if cellular.isOn {
            show(layout.barsItem)
            use(layout.barsBit)
            put(Int32(cellular.bars), at: layout.values + layout.bars)
            show(layout.nameItem)
            layout.nameBits.forEach(use)
            let name = Data(cellular.name.utf8.prefix(99))
            for place in layout.names.map({ layout.values + $0 }) { bar.replaceSubrange(place..<place + name.count, with: name) }
        }
        if cellular.isOn, symbol == .lte {
            show(network: 4)
        } else if let (bars, bit) = layout.wiFiBars {
            show(network: 5)
            use(bit)
            put(3, at: layout.values + bars)
        } else if !cellular.isOn {
            return Data()
        }
        return bar
    }
}
