import SwiftUI

/// The iOS versions that the user has, and whether they can start.
struct HomePage: View {
    /// Goes to the page with all versions.
    let browse: () -> Void
    @EnvironmentObject private var fileStore: QEMUFileStore
    @EnvironmentObject private var library: DeviceLibrary
    @EnvironmentObject private var builtInJIT: BuiltInJIT
    /// Can be shown with the launch argument -jit 1, for test/ui.
    @State private var showsJIT = UserDefaults.standard.bool(forKey: "jit")

    private var releases: [Release] {
        Release.all.filter {
            library.has($0, store: fileStore) || library.progress(of: $0, store: fileStore) != nil
                || $0.version.id.map { library.paused[$0] != nil } == true
        }
    }

    var body: some View {
        ClassicPage(title: "iOS QEMU") {
            ClassicGroup(footer: jitDescription) {
                Button { showsJIT = true } label: {
                    ClassicLabel(icon: .jit, title: "JIT", value: jitValue, leads: true)
                }
                .buttonStyle(ClassicRowStyle())
                if !fileStore.jitAvailable && builtInJIT.stage == nil {
                    Button("Enable JIT", action: enableJIT).buttonStyle(ClassicButtonStyle(tint: .blue, isBig: true))
                        .classicRow()
                }
            }

            ClassicGroup(header: "My iOS Versions", footer: releases.isEmpty ? "Choose one, and the app downloads it and sets it up." : nil) {
                if releases.isEmpty {
                    ClassicLabel(icon: .device, title: "No iOS versions yet").classicRow()
                }
                ForEach(releases) { ReleaseRow(release: $0, place: .home) }
                Button(action: browse) {
                    ClassicLabel(icon: .add, title: releases.isEmpty ? "Choose an iOS Version" : "Add an iOS Version", leads: true)
                }
                .buttonStyle(ClassicRowStyle())
            }

            ClassicGroup(header: "How It Works") {
                step(1, "Get an iOS version. It becomes a device of its own, with its own apps and settings.").classicRow()
                step(2, "Enable JIT. It stays on until you close the app.").classicRow()
                step(3, "Tap Start. For another version, stop this one with ✕ at the top and start the other.").classicRow()
            }
        }
        .sheet(isPresented: $showsJIT) { JITPage() }
    }

    private var jitValue: String {
        fileStore.jitAvailable ? "On" : builtInJIT.stage == nil ? "Off" : "Wait…"
    }

    private var jitDescription: String {
        if fileStore.jitAvailable {
            return builtInJIT.canLeaveAirplaneMode ? "You can turn Airplane Mode off again." : "Your devices can start."
        }
        if fileStore.jitStatus != QEMU_IOS_JIT_NOT_ENABLED || builtInJIT.method == .stikDebug {
            return fileStore.jitDescription
        }
        return builtInJIT.stage?.text ?? builtInJIT.problem
            ?? (builtInJIT.isPaired ? "It is needed to start a device. Turn LocalDevVPN on, then tap Enable JIT."
                : "It is needed to start a device. Tap Enable JIT to set it up.")
    }

    private func enableJIT() {
        if builtInJIT.method == .stikDebug {
            fileStore.enableJIT()
        } else if builtInJIT.isPaired {
            builtInJIT.enable()
        } else {
            showsJIT = true
        }
    }
}

extension ClassicIcon {
    static let jit = ClassicIcon(symbol: "bolt.fill", colors: [0xFFC64A, 0xE07A00])
    static let device = ClassicIcon(symbol: "iphone", colors: [0x8C949E, 0x3C434B])
    static let add = ClassicIcon(symbol: "plus", colors: [0x8ED35A, 0x3B9112])
    static let speed = ClassicIcon(symbol: "speedometer", colors: [0xF27A62, 0xB31E12])
    static let internet = ClassicIcon(symbol: "wifi", colors: [0x67B2F7, 0x155FC2])
    static let cydia = ClassicIcon(symbol: "shippingbox.fill", colors: [0xC39A6B, 0x6C4521])
    static let setup = ClassicIcon(symbol: "hand.wave.fill", colors: [0xB58CE8, 0x5B2FA3])
    static let storage = ClassicIcon(symbol: "internaldrive.fill", colors: [0xA3ABB5, 0x5A626D])
    static let about = ClassicIcon(symbol: "info", colors: [0x7F8D9E, 0x3E4B5C])
}
