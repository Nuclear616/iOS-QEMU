import SwiftUI

/// All iOS versions that there are, sorted by version or by device
struct VersionsPage: View {
    fileprivate enum Order: String { case version, device }

    fileprivate struct Group: Identifiable, Hashable {
        let id: String
        let title: String
        let icon: String
        let releases: [Release]

        static func == (one: Group, other: Group) -> Bool { one.id == other.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    @EnvironmentObject private var fileStore: QEMUFileStore
    @EnvironmentObject private var library: DeviceLibrary
    @AppStorage("order") private var order = Order.version
    @AppStorage("showsAllVersions") private var showsAll = false
    /// Also a launch argument, for test/ui
    @State private var open: Group?

    var body: some View {
        ClassicPage(title: "iOS Versions") {
            ClassicSegments(choices: [("By iOS Version", Order.version), ("By Device", .device)], selection: $order)
            ClassicGroup(footer: "Get downloads a version from Apple and sets it up. That takes a few minutes, so keep the app open.") {
                ForEach(groups) { group in
                    Button { open = group } label: {
                        ClassicLabel(icon: icon(of: group), title: group.title, detail: summary(of: group), leads: true)
                    }
                    .buttonStyle(ClassicRowStyle())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(group.title), \(summary(of: group))").accessibilityAddTraits(.isButton)
                }
            }
            ClassicGroup(footer: "Those that nobody has tried yet, and those that do not work yet.") {
                ClassicToggle(title: "Show Untested Versions", isOn: $showsAll)
            }
        }
        .navigationDestination(item: $open) { group in
            // It may have changed since.
            GroupPage(group: groups.first { $0.id == group.id } ?? group, order: order, showsAll: showsAll)
        }
        .onAppear {
            guard let id = UserDefaults.standard.string(forKey: "expanded"), open == nil else { return }
            UserDefaults.standard.removeObject(forKey: "expanded")
            open = groups.first { $0.id == id }
        }
    }

    private var groups: [Group] {
        let releases = Release.all.filter { release in
            // Betas are only here if the user already has them.
            (release.version.prerelease == nil && (showsAll || release.version.status == .runs))
                || library.has(release, store: fileStore)
        }
        switch order {
        case .device:
            return SupportedDevice.all.compactMap { device in
                let releases = releases.filter { $0.device.board == device.board }
                return releases.isEmpty ? nil
                    : Group(id: device.board, title: device.name, icon: device.icon, releases: releases)
            }
        case .version:
            // On an iPhone, those for the iPad would only be in the way here.
            let majors = Dictionary(grouping: releases.filter { DeviceLibrary.canRun(board: $0.device.board) }, by: \.major)
            return majors.keys.sorted().map { major in
                Group(id: String(major), title: "\(major < 4 ? "iPhone OS" : "iOS") \(major)", icon: "\(major)",
                      releases: majors[major, default: []].sorted {
                          $0.version.version.compare($1.version.version, options: .numeric) == .orderedAscending
                      })
            }
        }
    }

    private func icon(of group: Group) -> ClassicIcon {
        guard order == .version, let major = Int(group.id) else { return ClassicIcon(symbol: group.icon, colors: [0x8C949E, 0x3C434B]) }
        // From the silver of the first iPhone to the colors of today
        let colors = [[0x9AA3AD, 0x4A525B], [0x7FA9D8, 0x2B5C98], [0x67B2F7, 0x155FC2], [0x5AC0C8, 0x15737D], [0x8ED35A, 0x3B9112],
                      [0xF2B04A, 0xB86400], [0xF27A62, 0xB31E12], [0xEE77B2, 0xA31C62], [0xB58CE8, 0x5B2FA3], [0x7F86EE, 0x2C2F9E]]
        return ClassicIcon(symbol: "\(major)", colors: colors[(major - 1) % colors.count])
    }

    private func summary(of group: Group) -> String {
        let versions = group.releases.map(\.version.version)
        guard let first = versions.first, let last = versions.last else { return "" }
        let range = first == last ? first : "\(first) to \(last)"
        guard order == .version else {
            return DeviceLibrary.canRun(board: group.id) ? range : "\(range), only on an iPad"
        }
        let devices = Set(group.releases.map(\.device.board)).count
        return "\(range), for \(devices) device\(devices == 1 ? "" : "s")"
    }
}

/// The versions with the same number, or for the same device
private struct GroupPage: View {
    let group: VersionsPage.Group
    let order: VersionsPage.Order
    let showsAll: Bool

    var body: some View {
        ClassicPage(title: group.title, back: "iOS Versions") {
            ClassicGroup(footer: hasFiles ? "Open… asks for the firmware file, as Apple does not offer that version." : nil) {
                ForEach(group.releases) { ReleaseRow(release: $0, place: order == .version ? .versionList : .deviceList) }
            }
            ClassicGroup {
                legend(.tested, "Was started in tests of this app.")
                legend(.new, "Should work, but was not tried in this app.")
                if showsAll {
                    legend(.untested, "Nobody tried it.")
                    legend(.planned, "Does not work yet.")
                }
            }
        }
    }

    private var hasFiles: Bool { group.releases.contains { $0.version.setup != nil && $0.version.setup != .download } }

    private func legend(_ badge: ReleaseRow.Badge, _ text: String) -> some View {
        HStack(spacing: 8) {
            badge.label.frame(width: 78, alignment: .leading)
            note(text)
        }
        .classicRow()
    }
}
