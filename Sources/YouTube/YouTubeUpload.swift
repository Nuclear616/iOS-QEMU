import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The tab Create: a video from the photos of this iPhone goes to YouTube, also as a Short.
struct YouTubeCreatePage: View {
    private let account = YouTubeAccount.shared
    @State private var choice: PhotosPickerItem?
    @State private var file: URL?
    @State private var title = ""
    @State private var about = ""
    @State private var privacy = YouTubeAccount.Privacy.private
    @State private var isForKids: Bool?
    @State private var progress: Double?
    @State private var message: String?
    @State private var done: String?

    var body: some View {
        ClassicPage(title: "Create") {
            if account.isSignedIn { form } else {
                ClassicGroup(footer: "Then you can upload videos and Shorts from here.") {
                    Button("Sign In") { YouTubeApp.shared.select(.you) }
                        .buttonStyle(ClassicButtonStyle(tint: .blue, isBig: true)).classicRow()
                }
            }
        }
        .onChange(of: choice) { _, new in if let new { Task { await get(new) } } }
    }

    @ViewBuilder
    private var form: some View {
        ClassicGroup(footer: "An upright video of up to three minutes becomes a Short.") {
            PhotosPicker(selection: $choice, matching: .videos) {
                ClassicLabel(icon: ClassicIcon(symbol: "video.fill", colors: [0x8ED35A, 0x3B9112]), title: "Video",
                             value: file == nil ? (choice == nil ? "Choose" : "Wait…") : "Chosen", leads: true)
            }
            .buttonStyle(ClassicRowStyle())
            field("Title", text: $title)
            field("Description", text: $about)
        }
        ClassicGroup(header: "Who Can See It", footer: "While your client ID isn’t checked by Google, YouTube keeps what it uploads private, whatever you choose here.") {
            ForEach(YouTubeAccount.Privacy.allCases, id: \.self) { one in
                ClassicChoice(title: one.title, isChosen: privacy == one) { privacy = one }
            }
        }
        ClassicGroup(header: "Is It Made for Kids?", footer: "YouTube needs to know this by law.") {
            ClassicChoice(title: "Yes", isChosen: isForKids == true) { isForKids = true }
            ClassicChoice(title: "No", isChosen: isForKids == false) { isForKids = false }
        }
        if let message { ClassicGroup { warning(message).classicRow() } }
        if let progress {
            ClassicGroup { ClassicProgress(value: progress).padding(.vertical, 8).classicRow() }
        } else if let done {
            ClassicGroup {
                Button { YouTubeApp.shared.show("/watch?v=" + done) } label: { ClassicLabel(title: "It is on YouTube", leads: true) }
                    .buttonStyle(ClassicRowStyle())
            }
        }
        Button("Upload") { Task { await upload() } }.buttonStyle(ClassicButtonStyle(tint: .blue, isBig: true))
            .disabled(file == nil || title.trimmingCharacters(in: .whitespaces).isEmpty || isForKids == nil || progress != nil)
    }

    private func field(_ name: String, text: Binding<String>) -> some View {
        HStack {
            ClassicLabel(title: name)
            TextField("", text: text).multilineTextAlignment(.trailing).font(Classic.font(15)).foregroundStyle(Classic.detail)
                .accessibilityLabel(name)
        }
        .classicRow()
    }

    private func get(_ item: PhotosPickerItem) async {
        (file, message, done) = (nil, nil, nil)
        do {
            file = try await item.loadTransferable(type: PickedVideo.self)?.file
            if file == nil { message = "This video can’t be read." }
        } catch { message = error.localizedDescription }
    }

    private func upload() async {
        guard let file, let isForKids else { return }
        (progress, message, done) = (0, nil, nil)
        do {
            done = try await account.upload(file, title: title, about: about, privacy: privacy, isForKids: isForKids) { progress = $0 }
            try? FileManager.default.removeItem(at: file)
            (self.file, choice, title, about) = (nil, nil, "", "")
        } catch { message = error.localizedDescription }
        progress = nil
    }
}

/// A copy of a video from the photos, which is the app's own
private struct PickedVideo: Transferable {
    let file: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("upload").appendingPathExtension(received.file.pathExtension)
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.copyItem(at: received.file, to: file)
            return PickedVideo(file: file)
        }
    }
}

extension YouTubeAccount {
    enum Privacy: String, CaseIterable {
        case `private`, unlisted, `public`
        var title: String { ["Only you", "Everyone with the link", "Everyone"][Self.allCases.firstIndex(of: self) ?? 0] }
    }

    /// Gives the video's ID. Parts of it go one after the other, so that it never has to be in memory as a whole.
    func upload(_ file: URL, title: String, about: String, privacy: Privacy, isForKids: Bool, report: (Double) -> Void) async throws -> String {
        let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int ?? 0
        guard size > 0 else { throw Problem("The video is empty.") }
        let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "video/mp4"
        var start = URLRequest(url: URL(string: "https://www.googleapis.com/upload/youtube/v3/videos?uploadType=resumable&part=snippet,status")!)
        start.httpMethod = "POST"
        start.httpBody = try JSONSerialization.data(withJSONObject: [
            "snippet": ["title": title, "description": about],
            "status": ["privacyStatus": privacy.rawValue, "selfDeclaredMadeForKids": isForKids] as [String: Any]
        ])
        start.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        start.setValue("\(size)", forHTTPHeaderField: "X-Upload-Content-Length")
        start.setValue(type, forHTTPHeaderField: "X-Upload-Content-Type")
        let (_, answer) = try await send(start)
        guard let place = answer.value(forHTTPHeaderField: "Location").flatMap(URL.init) else { throw Problem("YouTube did not take the video.") }

        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        // YouTube wants a multiple of 256 KB.
        let piece = 8 << 20
        var offset = 0
        while offset < size {
            try handle.seek(toOffset: UInt64(offset))
            guard let data = try handle.read(upToCount: piece), !data.isEmpty else { break }
            var request = URLRequest(url: place)
            request.httpMethod = "PUT"
            request.setValue("bytes \(offset)-\(offset + data.count - 1)/\(size)", forHTTPHeaderField: "Content-Range")
            request.httpBody = data
            let (body, answer) = try await send(request)
            offset += data.count
            report(Double(offset) / Double(size))
            if answer.statusCode < 300 {
                guard let id = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["id"] as? String else { break }
                return id
            }
        }
        throw Problem("YouTube did not take all of the video.")
    }
}
