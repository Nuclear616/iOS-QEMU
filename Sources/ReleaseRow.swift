import SwiftUI
import UniformTypeIdentifiers

/// An iOS version, with the buttons to get it, to start it, and to delete it.
struct ReleaseRow: View {
    /// What the row leaves out, since the user sees it already
    enum Place { case home, versionList, deviceList }

    let release: Release
    let place: Place
    @EnvironmentObject private var fileStore: QEMUFileStore
    @EnvironmentObject private var library: DeviceLibrary
    @State private var isChoosing = false
    @State private var isDeleting = false
    @State private var files: DeviceFiles?
    @State private var isTellingWhere = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if place == .home {
                    ClassicIcon(symbol: release.device.icon, colors: [0x8C949E, 0x3C434B])
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(release.name)
                            .font(Classic.font(17, bold: true)).foregroundStyle(.black).lineLimit(1).minimumScaleFactor(0.7)
                        if place != .home { Badge(of: release).label }
                        if release.isBuiltIn || release.version.id.map(library.jailbroken.contains) == true {
                            (release.version.usesSileo ? Badge.sileo : .cydia).label
                        }
                    }
                    Text(details).font(Classic.font(13)).foregroundStyle(Color(white: 0.45)).lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                buttons
            }
            if let progress = library.progress(of: release, store: fileStore) {
                HStack(spacing: 10) {
                    ClassicProgress(value: progress.fraction)
                    Text("\(Int(progress.fraction * 100))%").font(Classic.font(13).monospacedDigit()).foregroundStyle(Classic.detail)
                }
                note(progress.step)
                if let picture = library.job?.picture {
                    Image(decorative: picture, scale: 2).resizable().scaledToFit().frame(height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 6)).frame(maxWidth: .infinity)
                }
            } else {
                if let paused {
                    ClassicProgress(value: paused.fraction)
                    note(paused.text)
                }
                if let message = library.message(for: release, store: fileStore) { warning(message) }
            }
        }
        .classicRow()
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.data]) { result in
            if case let .success(file) = result {
                library.setUp(release, from: file, store: fileStore)
            }
        }
    }

    /// A download that the app was closed in, or that failed
    private var paused: (fraction: Double, text: String)? {
        guard let id = release.version.id, let bytes = library.paused[id], !library.has(release, store: fileStore) else { return nil }
        let size = max(release.version.size ?? bytes, bytes)
        let texts = [bytes, size].map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        return (Double(bytes) / Double(max(size, 1)),
                bytes == size ? "The download is complete. Continue to set it up." : "The download is paused at \(texts[0]) of \(texts[1]).")
    }

    private var details: String {
        let size = release.version.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        switch place {
        case .home: return release.device.name
        case .versionList: return [release.device.name, size].compactMap { $0 }.joined(separator: " · ")
        case .deviceList: return [release.version.build, size].compactMap { $0 }.joined(separator: " · ")
        }
    }

    @ViewBuilder
    private var buttons: some View {
        if library.progress(of: release, store: fileStore) != nil {
            button("Cancel", tint: .gray) {
                if release.isBuiltIn { fileStore.cancelDownload() } else { library.cancel() }
            }
        } else if library.has(release, store: fileStore) {
            if place == .home, let id = release.version.id {
                Button {
                    guard DeviceLibrary.canOpenFiles(board: release.device.board) else { return isTellingWhere = true }
                    files = library.files(of: id, version: release.version.version, board: release.device.board)
                } label: {
                    Image(systemName: "folder.fill").font(.system(size: 17)).foregroundStyle(Color(white: 0.55))
                        .frame(width: 34, height: 34).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Apps and files of \(release.name)")
                .disabled(isBusy)
                .sheet(item: $files) { DevicePage(title: release.name, files: $0) }
                .alert("Apps and Files", isPresented: $isTellingWhere) {
                    Button("OK") {}
                } message: {
                    Text("This device encrypts its data, so only it can open its files. Start it, and tap the folder beside its screen when the Home screen is there.")
                }
            }
            Button { isDeleting = true } label: {
                Image(systemName: "trash.fill").font(.system(size: 16)).foregroundStyle(Color(white: 0.55))
                    .frame(width: 34, height: 34).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Delete or erase \(release.name)")
            .confirmationDialog("Delete \(release.name)?", isPresented: $isDeleting, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    if release.isBuiltIn { fileStore.deleteGuest() } else if let id = release.version.id { library.delete(id) }
                }
                Button("Only erase what it saved", role: .destructive) {
                    if release.isBuiltIn { fileStore.eraseGuest() } else if let id = release.version.id { library.erase(id) }
                }
            }
            .disabled(isBusy)
            button("Start", tint: .green) {
                if release.isBuiltIn {
                    fileStore.startBoot()
                } else if let id = release.version.id {
                    library.start(id, board: release.device.board, version: release.version.version, store: fileStore)
                }
            }
            .disabled(isBusy || !canRun)
        } else if !canRun {
            Text("iPad only").font(Classic.font(13)).foregroundStyle(Classic.detail)
        } else if release.isBuiltIn {
            button("Get", tint: .blue) { fileStore.downloadFiles() }.disabled(isBusy)
        } else if let setup = release.version.setup {
            if paused != nil, let id = release.version.id {
                Button { library.forgetDownload(of: id) } label: {
                    Image(systemName: "trash.fill").font(.system(size: 16)).foregroundStyle(Color(white: 0.55))
                        .frame(width: 34, height: 34).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Delete the download of \(release.name)").disabled(isBusy)
            }
            button(setup != .download ? "Open…" : paused == nil ? "Get" : "Continue", tint: .blue) {
                if setup == .download {
                    library.setUp(release, from: nil, store: fileStore)
                } else {
                    isChoosing = true
                }
            }
            .disabled(isBusy)
        } else if release.version.status != .planned {
            Text("Not in this app yet").font(Classic.font(13)).foregroundStyle(Classic.detail)
        }
    }

    private var isBusy: Bool { library.job != nil || fileStore.importProgress != nil }
    private var canRun: Bool { DeviceLibrary.canRun(board: release.device.board) }

    private func button(_ title: String, tint: ClassicButtonStyle.Tint, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(ClassicButtonStyle(tint: tint))
            .accessibilityLabel("\(title) \(release.name), \(release.device.name)")
    }

    /// How sure it is that a version works
    enum Badge {
        case tested, new, untested, planned, cydia, sileo

        init(of release: Release) {
            if release.version.tried == true || release.isBuiltIn {
                self = .tested
            } else {
                switch release.version.status {
                case .runs: self = .new
                case .untested: self = .untested
                case .planned: self = .planned
                }
            }
        }

        private var title: String {
            switch self {
            case .tested: "TESTED"
            case .new: "NEW"
            case .untested: "UNTESTED"
            case .planned: "PLANNED"
            case .cydia: "CYDIA"
            case .sileo: "SILEO"
            }
        }

        private var color: Color {
            switch self {
            case .tested: Classic.color(0x3B8412)
            case .new: Classic.color(0xC46200)
            case .cydia: Classic.color(0x7A4F26)
            case .sileo: Classic.color(0x1E8C93)
            case .untested, .planned: Color(white: 0.45)
            }
        }

        var label: some View {
            Text(title).font(.custom("HelveticaNeue-Bold", fixedSize: 9)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.35), radius: 0, y: -0.5).lineLimit(1).fixedSize()
                .padding(.horizontal, 6).padding(.vertical, 2.5)
                .background { Capsule().fill(color).overlay { Capsule().fill(Classic.gloss) }.clipShape(Capsule()) }
        }
    }
}

extension SupportedDevice {
    var icon: String { isPad ? "ipad" : "iphone" }
}

/// What the rows need to know, whichever of the two has the version
extension DeviceLibrary {
    func has(_ release: Release, store: QEMUFileStore) -> Bool {
        release.isBuiltIn ? store.hasGuest : release.version.id.map(installed.contains) ?? false
    }

    func progress(of release: Release, store: QEMUFileStore) -> (step: String, fraction: Double)? {
        if release.isBuiltIn {
            return store.isDownloading ? (store.status, store.importProgress ?? 0) : nil
        }
        guard let job, job.id == release.version.id else { return nil }
        return (job.step, job.fraction)
    }

    func message(for release: Release, store: QEMUFileStore) -> String? {
        if release.isBuiltIn { return store.status.isEmpty ? nil : store.status }
        guard let message, message.id == release.version.id else { return nil }
        return message.text
    }
}
