import SwiftUI
import UniformTypeIdentifiers

struct SettingsPage: View {
    @EnvironmentObject private var fileStore: QEMUFileStore
    /// Can be shown with the launch arguments -settings speed, -settings cellular and -settings themes, for test/ui.
    @State private var showsSpeed = UserDefaults.standard.string(forKey: "settings") == "speed"
    @State private var showsCellular = UserDefaults.standard.string(forKey: "settings") == "cellular"
    @State private var showsThemes = UserDefaults.standard.string(forKey: "settings") == "themes"

    var body: some View {
        ClassicPage(title: "Settings") {
            ClassicGroup {
                Button { showsSpeed = true } label: {
                    ClassicLabel(icon: .speed, title: "Performance", value: fileStore.speed.title, leads: true)
                }
                .buttonStyle(ClassicRowStyle())
                ClassicLink(icon: .internet, title: "Internet") { InternetPage() }
                Button { showsCellular = true } label: {
                    ClassicLabel(icon: ClassicIcon(symbol: "antenna.radiowaves.left.and.right", colors: [0x7BD96B, 0x2E9E2B]),
                                 title: "Cellular", value: fileStore.cellular.isOn ? fileStore.cellular.name : "Off", leads: true)
                }
                .buttonStyle(ClassicRowStyle())
            }
            ClassicGroup(footer: "Every version but iOS 10 gets Cydia while it is set up, or Sileo from iOS 12 on, which does the same. For one that you have already, delete it and get it again.") {
                ClassicToggle(icon: .cydia, title: "Install Cydia or Sileo", isOn: $fileStore.installsCydia)
                ClassicLink(title: "About Cydia and Sileo") { CydiaPage() }
            }
            ClassicGroup(footer: "iOS 5 and later then begin with Apple’s setup assistant, as a new iPhone does. This counts for versions that you get from now on.") {
                ClassicToggle(icon: .setup, title: "Start with “Hello”", isOn: $fileStore.showsSetupAssistant)
            }
            ClassicGroup {
                Button { showsThemes = true } label: {
                    ClassicLabel(icon: ClassicIcon(symbol: "paintbrush.fill", colors: Look.shared.theme.colors),
                                 title: "Theme", value: Look.shared.theme.title, leads: true)
                }
                .buttonStyle(ClassicRowStyle())
                ClassicLink(icon: .storage, title: "Storage", value: fileStore.availableStorage) { StoragePage() }
                ClassicLink(icon: .about, title: "About", value: AboutPage.version) { AboutPage() }
            }
        }
        .navigationDestination(isPresented: $showsSpeed) { SpeedPage() }
        .navigationDestination(isPresented: $showsCellular) { CellularPage() }
        .navigationDestination(isPresented: $showsThemes) { ThemePage() }
        .onAppear { fileStore.refreshAvailableStorage() }
    }
}

private struct ThemePage: View {
    var body: some View {
        ClassicPage(title: "Theme", back: "Settings") {
            ClassicGroup(footer: "It changes this app, not the emulated devices.") {
                ForEach(Theme.allCases, id: \.self) { theme in
                    ClassicChoice(icon: ClassicIcon(symbol: "paintbrush.fill", colors: theme.colors), title: theme.title,
                                  detail: theme.explanation, isChosen: Look.shared.theme == theme) { Look.shared.theme = theme }
                }
            }
        }
    }
}

private struct SpeedPage: View {
    @EnvironmentObject private var fileStore: QEMUFileStore

    var body: some View {
        ClassicPage(title: "Performance", back: "Settings") {
            ClassicGroup(footer: "It counts from the next start of a device.") {
                ForEach(Speed.allCases, id: \.self) { speed in
                    ClassicChoice(title: speed.title, detail: speed.explanation, isChosen: fileStore.speed == speed) {
                        fileStore.speed = speed
                    }
                }
            }
            ClassicGroup(footer: "A line on the picture of the device: how many pictures it shows per second while something moves, the longest wait between two of them, how much of the processor the app uses, and whether this \(BuiltInJIT.device) is too warm to be fast.") {
                ClassicToggle(icon: .speed, title: "Show Speed", isOn: $fileStore.showsSpeed)
            }
            ClassicNote(text: "iOS 8 to 12 are slow for some minutes after the first start, while they put their files in order.")
        }
    }
}

private struct CellularPage: View {
    @EnvironmentObject private var fileStore: QEMUFileStore
    @State private var name = ""

    var body: some View {
        ClassicPage(title: "Cellular", back: "Settings") {
            ClassicGroup(footer: "The emulated devices find a mobile network of their own. It isn’t a real one: nobody can call or text them, and it has no number. The internet always comes from this \(BuiltInJIT.device).\n\nThe iPhone 4S and 5 don’t follow these settings and always show full signal.\n\nIt counts from the next start of a device.") {
                ClassicToggle(title: "Cellular", isOn: $fileStore.cellular.isOn)
                if fileStore.cellular.isOn {
                    HStack {
                        ClassicLabel(title: "Carrier")
                        TextField("QEMU", text: $name).multilineTextAlignment(.trailing).autocorrectionDisabled()
                            .font(Classic.font(17)).foregroundStyle(Classic.detail).submitLabel(.done)
                    }
                    .classicRow()
                }
            }
            if fileStore.cellular.isOn {
                ClassicGroup(header: "Signal") {
                    ForEach([4, 3, 2, 1, 0], id: \.self) { bars in
                        ClassicChoice(title: ["None", "Weak", "Fair", "Good", "Full"][bars], isChosen: fileStore.cellular.bars == bars) {
                            fileStore.cellular.bars = bars
                        }
                    }
                }
                ClassicGroup(header: "Symbol on iOS 11 and later", footer: "Automatic shows LTE if this \(BuiltInJIT.device) isn’t on Wi-Fi when the device starts.") {
                    ForEach(Cellular.Symbol.allCases, id: \.self) { symbol in
                        ClassicChoice(title: symbol.title, isChosen: fileStore.cellular.symbol == symbol) { fileStore.cellular.symbol = symbol }
                    }
                }
            }
        }
        .onAppear { name = fileStore.cellular.name }
        .onChange(of: name) { typed in
            let typed = typed.trimmingCharacters(in: .whitespaces)
            fileStore.cellular.name = Cellular.isValid(name: typed) ? typed : Cellular().name
        }
    }
}

private struct InternetPage: View {
    @EnvironmentObject private var fileStore: QEMUFileStore

    var body: some View {
        ClassicPage(title: "Internet", back: "Settings") {
            ClassicGroup(footer: "Old versions of Safari can’t read the web of today, and Google turns them away. So the app opens the pages with the browser engine of this \(BuiltInJIT.device), and Safari there shows them as pictures. You can tap, type and search in them. Videos do not play.\n\nThe YouTube app of iPhone OS 1 to iOS 5 needs it, too. It shows the YouTube of today: Home, Shorts, Search and Create, with its own player, and your account if you have a client ID of Google. Its tab You explains how to get one.\n\nIt counts from the next start of a device.") {
                ClassicToggle(icon: ClassicIcon(symbol: "safari.fill", colors: [0x67B2F7, 0x155FC2]), title: "Modern Web Pages", isOn: $fileStore.showsModernPages)
            }
            ClassicGroup(header: "At the End of Each Page") {
                ClassicLabel(title: "Use it directly", detail: "Opens the page in front of the emulator, for example to sign in, or if a website asks whether you are a robot.").classicRow()
                ClassicLabel(title: "Original page", detail: "Shows the website as Safari there does it.").classicRow()
            }
            ClassicGroup(header: "Wi-Fi", footer: "The devices use the connection of this one, and join the network by themselves.\(fileStore.hasGuest ? " Only on iPhone OS 2.1.1, choose it in the Wi-Fi settings there once." : "")") {
                ClassicLabel(title: "Network", value: "QEMU").classicRow()
                ClassicLabel(title: "Security", value: "Up to TLS 1.3").classicRow()
            }
        }
    }
}

private struct CydiaPage: View {
    @EnvironmentObject private var fileStore: QEMUFileStore

    var body: some View {
        ClassicPage(title: "Cydia and Sileo", back: "Settings") {
            ClassicGroup {
                ClassicLabel(title: "iPhone OS 1 to iOS 6", detail: "Cydia installs packages as on a real device.").classicRow()
                if fileStore.hasGuest {
                    ClassicLabel(title: "iPhone OS 2.1.1", detail: "Cydia is added the next time that it starts, so there is no need to get it again.").classicRow()
                }
                ClassicLabel(title: "iOS 7 to 9", detail: "Cydia downloads the packages, and the app installs them the next time that you start the device.").classicRow()
                ClassicLabel(title: "iOS 10", detail: "There is no Cydia. This version does not load the libraries that it needs.").classicRow()
                ClassicLabel(title: "iOS 11", detail: "Cydia installs packages as on a real device, but only those for 64-bit processors work. Tweaks do not work there.").classicRow()
                ClassicLabel(title: "iOS 12 to 14", detail: "Sileo installs packages for iOS 12 to 14. One that you got with an older version of this app has Cydia, until you delete it and get it again.").classicRow()
                ClassicLabel(title: "iOS 16", detail: "Nobody makes Cydia for this version. Sileo installs packages for iOS 15 and 16, the ones for “rootless” jailbreaks.").classicRow()
                ClassicLabel(title: "Tweaks", detail: "On iOS 7 to 9, Substrate loads them, with a library that this app adds. Tweaks that change functions inside iOS’s libraries do less there. From iOS 12 on, ElleKit loads them, and PreferenceLoader shows their settings. Both only reach SpringBoard and Apple’s apps. Not every tweak works.").classicRow()
            }
        }
    }
}

private struct StoragePage: View {
    @EnvironmentObject private var fileStore: QEMUFileStore
    @State private var showsImages = false

    var body: some View {
        ClassicPage(title: "Storage", back: "Settings") {
            ClassicGroup(footer: "Most iOS versions take up 0.5 to 2 GB, iOS 8 to 11 about 6 GB, iOS 16 about 11 GB, and more as you use them. To delete one, tap the trash next to it.") {
                ClassicLabel(title: "Available", value: fileStore.availableStorage).classicRow()
            }
            // Only for those who still have the iPod touch 2G that the app began with.
            if fileStore.hasGuest || !fileStore.files.isEmpty {
                ClassicGroup(footer: "In place of those that the app downloads.") {
                    Button { showsImages = true } label: { ClassicLabel(title: "My Images of iPhone OS 2.1.1", leads: true) }
                        .buttonStyle(ClassicRowStyle())
                }
            }
        }
        .onAppear { fileStore.refreshAvailableStorage() }
        .sheet(isPresented: $showsImages) { ImagesPage() }
    }
}

private struct AboutPage: View {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    var body: some View {
        ClassicPage(title: "About", back: "Settings") {
            ClassicGroup {
                ClassicLabel(title: "Version", value: Self.version).classicRow()
            }
            ClassicGroup(header: "Made With", footer: "Both emulators are versions of QEMU, under the GNU General Public License. The source of this app is on GitHub, in Nuclear616/iOS-QEMU.") {
                ClassicLabel(title: "Light Touch", detail: "Sam Henri Gold: the emulator, and setting devices up").classicRow()
                ClassicLabel(title: "qemu-ios", detail: "Martijn de Vos: iPhone OS 2.1.1").classicRow()
                ClassicLabel(title: "StikJIT", detail: "StikDebug").classicRow()
                ClassicLabel(title: "idevice", detail: "Jackson Coxson").classicRow()
                ClassicLabel(title: "Mbed TLS", detail: "Secure connections").classicRow()
            }
        }
    }
}

/// For those who have images of iPhone OS 2.1.1 of their own, in place of the ones that the app downloads
struct ImagesPage: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var fileStore: QEMUFileStore
    @State private var isAddingFiles = false
    @State private var isAddingFolder = false

    var body: some View {
        ClassicPage(title: "My Images", done: { dismiss() }) {
            ClassicGroup(header: "Needed", footer: "These are for iPhone OS 2.1.1 on the iPod touch 2G. The app copies what you add. What the device saves stays separate, so your images do not change.") {
                ForEach(fileStore.bootAssetStatus, id: \.name) { item in
                    HStack {
                        ClassicLabel(title: item.name)
                        Image(systemName: item.found ? "checkmark" : "minus").font(.system(size: 17, weight: .bold))
                            .foregroundStyle(item.found ? Classic.detail : Color(white: 0.7))
                            .accessibilityLabel(item.found ? "There" : "Missing")
                    }
                    .classicRow()
                }
            }
            ClassicGroup(header: "Files", footer: fileStore.status.isEmpty ? nil : fileStore.status) {
                if fileStore.files.isEmpty { note("No files yet").classicRow() }
                ForEach(Array(fileStore.files.enumerated()), id: \.element) { index, file in
                    HStack(spacing: 10) {
                        Text(file.lastPathComponent).font(Classic.font(15)).foregroundStyle(Classic.text).lineLimit(1)
                        Spacer()
                        Button { fileStore.removeFile(at: index) } label: {
                            Image(systemName: "trash.fill").font(.system(size: 16)).foregroundStyle(Classic.symbols)
                                .frame(width: 34, height: 30).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel("Delete \(file.lastPathComponent)")
                    }
                    .classicRow()
                }
                if let progress = fileStore.importProgress { ClassicProgress(value: progress).classicRow() }
            }
            HStack(spacing: 10) {
                // Each on its own view, since a view can only have one of them.
                Button("Add Files") { isAddingFiles = true }
                    .fileImporter(isPresented: $isAddingFiles, allowedContentTypes: [.data, .item],
                                  allowsMultipleSelection: true, onCompletion: add)
                Button("Add NAND Folder") { isAddingFolder = true }
                    .fileImporter(isPresented: $isAddingFolder, allowedContentTypes: [.folder],
                                  allowsMultipleSelection: false, onCompletion: add)
            }
            .buttonStyle(ClassicButtonStyle(tint: .blue, isBig: true)).disabled(fileStore.importProgress != nil)
        }
        .preferredColorScheme(Classic.look.scheme)
    }

    private func add(_ result: Result<[URL], Error>) {
        switch result {
        case let .success(files): fileStore.importFiles(files)
        case let .failure(error): fileStore.status = "Could not open it: \(error.localizedDescription)"
        }
    }
}
