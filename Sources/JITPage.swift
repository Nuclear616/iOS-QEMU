import SwiftUI
import UniformTypeIdentifiers

/// Chooses who enables JIT, and sets that up.
struct JITPage: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var fileStore: QEMUFileStore
    @EnvironmentObject private var jit: BuiltInJIT
    @State private var isChoosing = false

    var body: some View {
        ClassicPage(title: "JIT", done: { dismiss() }) {
            VStack(spacing: 8) {
                ClassicSegments(choices: [("Built In", BuiltInJIT.Method.builtIn), ("StikDebug", .stikDebug)], selection: $jit.method)
                ClassicNote(text: "JIT lets the emulators run at full speed. It stays on until you close the app.")
            }
            if jit.method == .stikDebug {
                stikDebug
            } else if let obstacle = jit.obstacle {
                ClassicGroup(header: "Not Here") { warning(obstacle).classicRow() }
            } else {
                pairing
                vpn
                enabling
            }
        }
        .preferredColorScheme(Classic.look.scheme)
        .onAppear { jit.lookForPairing() }
    }

    private var stikDebug: some View {
        ClassicGroup(footer: "StikDebug is another app, which has to be installed and set up. Enable opens it. Come straight back to this app afterwards.") {
            if fileStore.jitAvailable {
                done("JIT is on")
            } else {
                button("Enable", .blue) { fileStore.enableJIT() }
            }
        }
    }

    private var pairing: some View {
        ClassicGroup(header: "1. Pair This \(BuiltInJIT.device)", footer: pairingFooter) {
            switch jit.pairing {
            case .none:
                if jit.isPaired { done("Paired") }
                if let problem = jit.pairingProblem { warning(problem).classicRow() }
                if BuiltInJIT.canPairHere {
                    button(jit.isPaired ? "Pair Again" : "Pair This \(BuiltInJIT.device)", jit.isPaired ? .gray : .blue) { jit.pair() }
                }
                Button { isChoosing = true } label: { ClassicLabel(title: "Choose a Pairing File", leads: true) }
                    .buttonStyle(ClassicRowStyle())
                    .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.propertyList, .data, .item]) { result in
                        if case let .success(file) = result { jit.importPairing(from: file) }
                    }
                if jit.isPaired { button("Forget the Pairing", .red) { jit.forgetPairing() } }
            case .starting:
                waiting("Starting. Allow the app to use the local network if iOS asks.")
                button("Stop", .gray) { jit.stopPairing() }
            case .waiting:
                step(1, "Open Settings → Privacy & Security → Developer Mode, and scroll down.").classicRow()
                step(2, "Tap “Pair with iOS QEMU”.").classicRow()
                step(3, "Enter the code that comes as a notification. It is shown here, too.").classicRow()
                if !jit.canWait {
                    warning("Go there right away: iOS pauses this app about half a minute after you leave it.").classicRow()
                }
                button("Open Settings", .blue) { UIApplication.shared.open(URL(string: "App-prefs:")!) }
                button("Stop", .gray) { jit.stopPairing() }
            case let .code(code):
                VStack(spacing: 6) {
                    note("Enter this code in Settings:")
                    Text(code).font(Classic.font(38, bold: true).monospacedDigit()).foregroundStyle(Classic.detail)
                }
                .frame(maxWidth: .infinity).classicRow()
                button("Stop", .gray) { jit.stopPairing() }
            }
        }
    }

    private var pairingFooter: String? {
        guard case .none = jit.pairing, !jit.isPaired else { return nil }
        return "This is needed only once. It makes this \(BuiltInJIT.device) trust the app as if it was a computer. The file for that stays in the app.\n\n"
            + (BuiltInJIT.canPairHere
                ? "If you have a pairing file already, for example from StikDebug, choose it instead."
                : "Before iOS 27, this takes a computer once: connect the \(BuiltInJIT.device), and make a “remote pairing” file (RPPairing) with idevice_pair. If StikDebug works for you, choose the file that you gave to it.")
    }

    private var vpn: some View {
        ClassicGroup(header: "2. Turn LocalDevVPN On", footer: "This free app lets apps reach the \(BuiltInJIT.device) that they run on. Nothing goes to a server. It has to be on whenever you enable JIT, and you can turn it off afterwards. It works with Wi-Fi. Without, it takes Airplane Mode for a moment, and the app tells you when.") {
            Button { LocalDevVPN.open() } label: {
                ClassicLabel(icon: ClassicIcon(symbol: "network", colors: [0x7F86EE, 0x2C2F9E]), title: "LocalDevVPN",
                             value: LocalDevVPN.isInstalled ? "Turn On" : "Get", leads: true)
            }
            .buttonStyle(ClassicRowStyle())
        }
    }

    private var enabling: some View {
        ClassicGroup(header: "3. Enable JIT", footer: enablingFooter) {
            if let stage = jit.stage {
                waiting(stage.text)
                button("Stop", .gray) { jit.stop() }
            } else if fileStore.jitAvailable {
                done("JIT is on")
                if jit.canLeaveAirplaneMode { warning("You can turn Airplane Mode off again.").classicRow() }
            } else if jit.needsAirplaneMode {
                note("LocalDevVPN does not lead back to this \(BuiltInJIT.device) over cellular data, but it does without a network:").classicRow()
                step(1, "Turn LocalDevVPN on now, if it is off. It cannot turn on without a network.").classicRow()
                step(2, "Turn Airplane Mode on, in Control Center. Come back here, and JIT gets enabled by itself.").classicRow()
                step(3, "Turn Airplane Mode off again. JIT stays on until you close the app.").classicRow()
                button("Stop", .gray) { jit.stop() }
            } else {
                if let problem = jit.problem { warning(problem).classicRow() }
                button("Enable", .blue) { jit.enable() }.disabled(!jit.isPaired)
                if jit.problem != nil { button("Download the Files Again", .gray) { jit.resetDeveloperFiles() } }
            }
        }
    }

    private var enablingFooter: String? {
        guard jit.stage == nil, !fileStore.jitAvailable, !jit.needsAirplaneMode else { return nil }
        return "Do this each time that you open the app. The first time, it downloads Apple’s developer files, which takes longer."
    }

    private func button(_ title: String, _ tint: ClassicButtonStyle.Tint, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(ClassicButtonStyle(tint: tint, isBig: true)).classicRow()
    }

    private func done(_ text: String) -> some View {
        HStack {
            ClassicLabel(title: text)
            Image(systemName: "checkmark").font(.system(size: 17, weight: .bold)).foregroundStyle(Classic.detail).accessibilityHidden(true)
        }
        .classicRow()
    }

    private func waiting(_ text: String) -> some View {
        HStack(spacing: 10) { ProgressView().tint(.gray); note(text) }.classicRow()
    }
}
