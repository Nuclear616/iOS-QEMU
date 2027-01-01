import FirmwareKit
import SwiftUI
import UniformTypeIdentifiers

/// The apps and the files of a device
struct DevicePage: View {
    let title: String
    @StateObject var files: DeviceFiles
    @Environment(\.dismiss) private var dismiss
    @State private var isInstalling = false
    @State private var isLeaving = false
    @State private var removed: AppPackage.Installed?
    @State private var shared: SharedFile?

    var body: some View {
        NavigationStack {
            ClassicPage(title: title, done: { if files.hasChanges { isLeaving = true } else { leave() } }) {
                switch files.phase {
                case .opening: progress(files.savesAtOnce ? "Asking the device" : "Opening the disk", nil)
                case let .working(step, fraction): progress(step, fraction)
                case let .closed(problem):
                    ClassicGroup {
                        warning(problem).classicRow()
                        Button("Try Again") { Task { await files.open() } }
                            .buttonStyle(ClassicButtonStyle(tint: .blue, isBig: true)).classicRow()
                    }
                case .open: content
                }
            }
        }
        .preferredColorScheme(Classic.look.scheme)
        .interactiveDismissDisabled()
        .task { if files.phase == .opening { await files.open() } }
        .alert("Files", isPresented: Binding { files.message != nil } set: { if !$0 { files.message = nil } }) {
            Button("OK") {}
        } message: { Text(files.message ?? "") }
        .confirmationDialog("Save your changes?", isPresented: $isLeaving, titleVisibility: .visible) {
            Button("Save") {
                Task {
                    await files.save()
                    if files.phase == .open { leave() }
                }
            }
            Button("Don’t Save", role: .destructive, action: leave)
        }
    }

    private func leave() {
        Task {
            await files.close()
            dismiss()
        }
    }

    private func progress(_ step: String, _ fraction: Double?) -> some View {
        ClassicGroup(footer: "Keep the app open.") {
            HStack(spacing: 12) {
                if let fraction {
                    ClassicProgress(value: fraction)
                    Text("\(Int(fraction * 100))%").font(Classic.font(13).monospacedDigit()).foregroundStyle(Classic.detail)
                } else {
                    ProgressView().tint(Classic.secondary)
                    Text(step).font(Classic.font(17, bold: true)).foregroundStyle(Classic.text).lineLimit(1)
                }
            }
            .classicRow()
            if fraction != nil { note(step).classicRow() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if files.hasChanges {
            ClassicGroup(footer: "The device has your changes once they are saved.") {
                Button("Save Changes") { Task { await files.save() } }
                    .buttonStyle(ClassicButtonStyle(tint: .blue, isBig: true)).classicRow()
            }
        }
        if files.takesApps { apps }
        ClassicGroup(header: "Files", footer: files.savesAtOnce ? "Everything on the disk of the running device. Each change counts at once."
                         : "Everything on the disk of the device. If it does not start after a change, erase what it saved with the trash next to it.") {
            ClassicLink(icon: .folder, title: "All Files", detail: "/") { FolderPage(path: "/", back: title, files: files) }
            ClassicLink(icon: .folder, title: "User", detail: "/var/mobile") {
                FolderPage(path: "/var/mobile", back: title, files: files)
            }
        }
        if let log = files.log {
            ClassicGroup(header: "Log", footer: "What the device wrote since its last start, like which app closed and why. It helps to find out what went wrong.") {
                Button { shared = SharedFile(url: log) } label: { ClassicLabel(icon: .file, title: "Share the Log", leads: true) }
                    .buttonStyle(ClassicRowStyle())
            }
            .sheet(item: $shared) { ShareSheet(file: $0.url) }
        }
    }

    private var apps: some View {
        ClassicGroup(header: "Apps", footer: "From an IPA file. It has to be made for this iOS version or an older one, and it must not be encrypted: apps right from the App Store are, and only open on the device that they were bought for."
                     + (files.installsAtStart ? " iOS installs it with AppSync Unified when the device starts. If that doesn't work, the reason is in /var/mobile/Install." : "")) {
            ForEach(files.apps) { app in
                HStack {
                    ClassicLabel(icon: .app, title: app.name, detail: app.version.map { "Version \($0)" })
                    Button { removed = app } label: {
                        Image(systemName: "trash.fill").font(.system(size: 16)).foregroundStyle(Classic.symbols)
                            .frame(width: 34, height: 34).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Delete \(app.name)")
                }
                .classicRow()
            }
            Button { isInstalling = true } label: { ClassicLabel(icon: .add, title: "Install an IPA File", leads: true) }
                .buttonStyle(ClassicRowStyle())
        }
        .fileImporter(isPresented: $isInstalling, allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data, .zip, .data]) {
            if case let .success(file) = $0 { Task { await files.install(file) } }
        }
        .confirmationDialog("Delete \(removed?.name ?? "")?", isPresented: Binding { removed != nil } set: { if !$0 { removed = nil } },
                            titleVisibility: .visible, presenting: removed) { app in
            Button("Delete", role: .destructive) { Task { await files.uninstall(app) } }
        } message: { _ in Text("This also deletes its data.") }
    }
}

/// What is in one folder of a device
private struct FolderPage: View {
    let path: String
    let back: String
    @ObservedObject var files: DeviceFiles
    @State private var items: [DeviceDisk.Item]?
    @State private var problem: String?
    @State private var isAdding = false
    @State private var newFolder: String?

    private var name: String { path == "/" ? "All Files" : (path as NSString).lastPathComponent }

    var body: some View {
        ClassicPage(title: name, back: back) {
            if let problem { ClassicGroup { warning(problem).classicRow() } }
            if let items {
                ClassicGroup(footer: items.isEmpty ? nil : items.count == 1 ? "1 item" : "\(items.count) items") {
                    if items.isEmpty { note("This folder is empty.").classicRow() }
                    // A folder can have thousands of files.
                    LazyVStack(spacing: 0) {
                        ForEach(items) { item in
                            NavigationLink { page(for: item) } label: {
                                ClassicLabel(icon: item.icon, title: item.name, detail: item.summary, leads: true)
                            }
                            .buttonStyle(ClassicRowStyle())
                        }
                    }
                }
            }
            HStack(spacing: 10) {
                Button("Add Files") { isAdding = true }
                Button("New Folder") { newFolder = "" }
            }
            .buttonStyle(ClassicButtonStyle(tint: .blue, isBig: true))
            if path != "/" {
                ClassicGroup {
                    ClassicLink(icon: .about, title: "About This Folder") { ItemPage(path: path, back: name, files: files) }
                }
            }
        }
        .task(id: files.revision) { await load() }
        .fileImporter(isPresented: $isAdding, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case let .success(chosen) = result else { return }
            Task { for file in chosen { await add(file) } }
        }
        .alert("New Folder", isPresented: Binding { newFolder != nil } set: { if !$0 { newFolder = nil } }) {
            TextField("Name", text: Binding { newFolder ?? "" } set: { newFolder = $0 })
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Create") {
                let folder = place(newFolder ?? "")
                Task { await files.change { try await $0.makeFolder(folder) } }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func place(_ name: String) -> String { path == "/" ? "/" + name : path + "/" + name }

    @ViewBuilder
    private func page(for item: DeviceDisk.Item) -> some View {
        switch item.kind {
        case .folder: FolderPage(path: item.path, back: name, files: files)
        case .file: ItemPage(path: item.path, back: name, files: files)
        case .symlink: LinkPage(item: item, back: name, files: files)
        }
    }

    private func load() async {
        let path = path
        do {
            items = try await files.read { try await $0.contents(of: path) }
            problem = nil
        } catch {
            (items, problem) = (nil, error.localizedDescription)
        }
    }

    private func add(_ file: URL) async {
        let isOutside = file.startAccessingSecurityScopedResource()
        defer { if isOutside { file.stopAccessingSecurityScopedResource() } }
        let destination = place(file.lastPathComponent)
        await files.change { try await $0.write(contentsOf: file, to: destination) }
    }
}

/// Goes where a link leads: to a folder, or to a file.
private struct LinkPage: View {
    let item: DeviceDisk.Item
    let back: String
    @ObservedObject var files: DeviceFiles
    @State private var target: DeviceDisk.Item?
    @State private var isBroken = false

    var body: some View {
        Group {
            if let target, target.kind == .folder {
                FolderPage(path: target.path, back: back, files: files)
            } else if isBroken || target != nil {
                ItemPage(path: item.path, back: back, files: files)
            } else {
                ClassicPage(title: item.name, back: back) {}
            }
        }
        .task {
            let path = item.path
            target = try? await files.read { try await $0.item(at: path, followsLast: true) }
            isBroken = target == nil
        }
    }
}

/// One file or folder, and what can be done with it
private struct ItemPage: View {
    let path: String
    let back: String
    @ObservedObject var files: DeviceFiles
    @Environment(\.dismiss) private var dismiss
    @State private var item: DeviceDisk.Item?
    @State private var shared: URL?
    @State private var isReplacing = false
    @State private var isDeleting = false
    @State private var newName: String?
    @State private var newMode: String?

    var body: some View {
        ClassicPage(title: (path as NSString).lastPathComponent, back: back) {
            if let item {
                ClassicGroup {
                    ClassicLabel(title: "Where", detail: path).classicRow()
                    if let destination = item.destination { ClassicLabel(title: "Link to", detail: destination).classicRow() }
                    if item.kind == .file { ClassicLabel(title: "Size", value: item.sizeText).classicRow() }
                    ClassicLabel(title: "Changed", value: item.modified.formatted(date: .abbreviated, time: .shortened)).classicRow()
                    ClassicLabel(title: "Owner", value: item.owner).classicRow()
                    if item.kind != .symlink {
                        Button { newMode = String(item.mode, radix: 8) } label: {
                            ClassicLabel(title: "Permissions", value: String(item.mode, radix: 8), leads: true)
                        }
                        .buttonStyle(ClassicRowStyle())
                    }
                }
                if item.kind != .folder {
                    ClassicGroup {
                        ClassicLink(title: "Edit as Text") { TextPage(path: path, back: "Back", files: files) }
                        Button { Task { await share() } } label: { ClassicLabel(title: "Share…", leads: true) }
                            .buttonStyle(ClassicRowStyle())
                        Button { isReplacing = true } label: { ClassicLabel(title: "Replace…", leads: true) }
                            .buttonStyle(ClassicRowStyle())
                    }
                }
                Button("Rename") { newName = item.name }.buttonStyle(ClassicButtonStyle(tint: .gray, isBig: true))
                Button("Delete") { isDeleting = true }.buttonStyle(ClassicButtonStyle(tint: .red, isBig: true))
            }
        }
        .task(id: files.revision) {
            let path = path
            item = try? await files.read { try await $0.item(at: path, followsLast: false) }
        }
        .sheet(item: Binding { shared.map(SharedFile.init) } set: { shared = $0?.url }) { ShareSheet(file: $0.url) }
        .fileImporter(isPresented: $isReplacing, allowedContentTypes: [.item]) { result in
            guard case let .success(file) = result else { return }
            let path = path
            Task {
                let isOutside = file.startAccessingSecurityScopedResource()
                defer { if isOutside { file.stopAccessingSecurityScopedResource() } }
                await files.change { try await $0.write(contentsOf: file, to: path) }
            }
        }
        .confirmationDialog("Delete “\((path as NSString).lastPathComponent)”?", isPresented: $isDeleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                let path = path
                Task { if await files.change({ try await $0.remove(path) }) { dismiss() } }
            }
        } message: {
            if item?.kind == .folder { Text("This also deletes everything in it.") }
        }
        .alert("Rename", isPresented: Binding { newName != nil } set: { if !$0 { newName = nil } }) {
            TextField("Name", text: Binding { newName ?? "" } set: { newName = $0 })
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Rename") {
                let (path, name) = (path, newName ?? "")
                Task { if await files.change({ try await $0.rename(path, to: name) }) { dismiss() } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Permissions", isPresented: Binding { newMode != nil } set: { if !$0 { newMode = nil } }) {
            TextField("644", text: Binding { newMode ?? "" } set: { newMode = $0 }).keyboardType(.numberPad)
            Button("Change") {
                guard let mode = UInt16(newMode ?? "", radix: 8), mode <= 0o7777 else {
                    files.message = "Permissions are three or four digits from 0 to 7, for example 644 or 755."
                    return
                }
                let path = path
                Task { await files.change { try await $0.setMode(path, mode) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("For the owner, the group, and everyone else: 4 to read, 2 to write, and 1 to run, added up.") }
    }

    private func share() async {
        let path = path
        do {
            shared = try await files.read { disk in
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Shared", isDirectory: true)
                try? FileManager.default.removeItem(at: folder)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = folder.appendingPathComponent((path as NSString).lastPathComponent)
                try await disk.read(path).write(to: file)
                return file
            }
        } catch {
            files.message = error.localizedDescription
        }
    }
}

private struct SharedFile: Identifiable {
    let url: URL
    var id: String { url.path }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let file: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [file], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Edits a text file, or a property list as text.
private struct TextPage: View {
    let path: String
    let back: String
    @ObservedObject var files: DeviceFiles
    @Environment(\.dismiss) private var dismiss
    @State private var original: String?
    @State private var text = ""
    @State private var isBinaryList = false
    @State private var problem: String?

    var body: some View {
        ClassicPage(title: (path as NSString).lastPathComponent, back: back) {
            if let problem { ClassicGroup { warning(problem).classicRow() } }
            if original != nil {
                ClassicGroup(footer: isBinaryList ? "This is a property list. It is shown as text, and kept as the device has it." : nil) {
                    TextEditor(text: $text)
                        .font(.system(size: 13, design: .monospaced)).foregroundStyle(Classic.text)
                        .scrollContentBackground(.hidden).environment(\.colorScheme, .light)
                        // This keyboard doesn't put in curly quotes, which no property list may have.
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.asciiCapable)
                        .frame(height: 380).padding(6)
                }
                Button("Apply") { Task { await apply() } }
                    .buttonStyle(ClassicButtonStyle(tint: .blue, isBig: true)).disabled(text == original)
            }
        }
        .task { if original == nil { await load() } }
    }

    private func load() async {
        let path = path
        do {
            let data = try await files.read { try await $0.read(path) }
            guard data.count <= 1 << 20 else { throw LightTouchDevices.Failure("This file is too large to edit it here.") }
            isBinaryList = data.starts(with: Data("bplist".utf8))
            guard let content = String(data: isBinaryList ? try Self.list(data, as: .xml) : data, encoding: .utf8),
                  !content.contains("\0") else { throw LightTouchDevices.Failure("This file is not a text.") }
            (text, original) = (content, content)
        } catch {
            problem = error.localizedDescription
        }
    }

    private static func list(_ data: Data, as format: PropertyListSerialization.PropertyListFormat) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: PropertyListSerialization.propertyList(from: data, format: nil), format: format, options: 0)
    }

    private func apply() async {
        var data = Data(text.utf8)
        if isBinaryList {
            guard let list = try? Self.list(data, as: .binary) else {
                problem = "This is not a complete property list any more. Something may be missing, for example the end of a <string>."
                return
            }
            data = list
        }
        let (path, content) = (path, data)
        if await files.change({ try await $0.write(content, to: path) }) { dismiss() }
    }
}

extension ClassicIcon {
    static let folder = ClassicIcon(symbol: "folder.fill", colors: [0x67B2F7, 0x155FC2])
    static let file = ClassicIcon(symbol: "doc.fill", colors: [0xB9C0C9, 0x6D7681])
    static let link = ClassicIcon(symbol: "arrowshape.turn.up.right.fill", colors: [0x8C949E, 0x3C434B])
    static let app = ClassicIcon(symbol: "app.fill", colors: [0x67B2F7, 0x155FC2])
}

private extension DeviceDisk.Item {
    var icon: ClassicIcon { kind == .folder ? .folder : kind == .symlink ? .link : .file }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(clamping: size), countStyle: .file) }
    var summary: String? { kind == .folder ? nil : destination.map { "→ \($0)" } ?? sizeText }
    var owner: String { uid == 0 ? "root" : uid == 501 ? "mobile" : String(uid) }
}
