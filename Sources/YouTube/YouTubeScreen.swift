import SwiftUI
import WebKit

/// The new YouTube app: a page, and bars in the colors of iOS 5 below it
struct YouTubeScreen: View {
    private let app = YouTubeApp.shared
    private let keyboard = OldKeyboard.shared

    var body: some View {
        VStack(spacing: 0) {
            content.overlay { if let video = app.commented { YouTubeCommentPage(video: video) } }
            // The keyboard covers the bars, as it did then.
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    if let video = app.video { YouTubeVideoBar(video: video).id(video) }
                    tabs
                }
                .accessibilityHidden(keyboard.isShown)
                if keyboard.isShown { OldKeyboardPanel().aspectRatio(keyboard.shape, contentMode: .fit).frame(maxWidth: .infinity) }
            }
        }
        .environment(\.colorScheme, .light)
        .tint(Classic.color(0xC4302B))
    }

    private var content: some View {
        VStack(spacing: 0) {
            if let page = app.page { YouTubeTopBar(tab: app.tab, page: page).id(app.tab) }
            ZStack {
                // What is typed there stays while another tab is shown.
                NavigationStack { YouTubeCreatePage() }.environment(\.isTabShown, app.tab == .create).opacity(app.tab == .create ? 1 : 0).allowsHitTesting(app.tab == .create)
                if app.tab == .you {
                    NavigationStack { YouTubeAccountPage() }
                } else if let page = app.page {
                    YouTubePageView(page: page).id(app.tab)
                    if let problem = page.problem { failure(problem) { page.restart() } }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
        }
    }

    private func failure(_ text: String, again: @escaping () -> Void) -> some View {
        VStack(spacing: 14) {
            Text("Cannot Connect to YouTube").font(Classic.font(18, bold: true)).foregroundStyle(.black)
            Text(text).font(Classic.font(14)).foregroundStyle(Color(white: 0.4)).multilineTextAlignment(.center)
            Button("Try Again", action: again).buttonStyle(ClassicButtonStyle())
        }
        .padding(30).frame(maxWidth: .infinity, maxHeight: .infinity).background(.white)
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(YouTubeApp.Tab.allCases, id: \.self) { tab in
                let isSelected = tab == app.tab
                Button { app.select(tab) } label: {
                    VStack(spacing: 1) {
                        Image(systemName: tab.symbol).font(.system(size: 20)).frame(height: 26)
                            .foregroundStyle(isSelected ? Classic.gradient(0xFFE9E7, 0xF4766E, 0xD8281F)
                                             : Classic.gradient(0x9A9A9A, 0x6E6E6E, 0x5A5A5A))
                        Text(tab.title).font(.custom("HelveticaNeue-Bold", fixedSize: 10)).lineLimit(1)
                            .foregroundStyle(isSelected ? .white : Color(white: 0.6))
                    }
                    .frame(maxWidth: .infinity).frame(height: 43)
                    .background { if isSelected { RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.14)) } }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 3).frame(height: 47).background { YouTubeBar(isBlack: true) }
    }
}

private struct YouTubePageView: UIViewRepresentable {
    let page: YouTubePage

    func makeUIView(context: Context) -> WKWebView { page.view }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

/// A glossy bar, black or grey
private struct YouTubeBar: View {
    let isBlack: Bool

    var body: some View {
        let light = isBlack ? 0.27 : 0.42, middle = isBlack ? 0.12 : 0.27, low = isBlack ? 0.02 : 0.18
        LinearGradient(
            stops: [.init(color: Color(white: light), location: 0), .init(color: Color(white: middle), location: 0.5),
                    .init(color: Color(white: low), location: 0.5), .init(color: Color(white: isBlack ? 0 : 0.13), location: 1)],
            startPoint: .top, endPoint: .bottom)
            .overlay(alignment: .top) { Color.white.opacity(0.25).frame(height: 1) }
    }
}

// MARK: - The video that is open

/// What one can do with it. All but sharing needs the account.
private struct YouTubeVideoBar: View {
    let video: String
    private let account = YouTubeAccount.shared
    @State private var rating = YouTubeAccount.Rating.none
    @State private var lists: [YouTubeAccount.Item]?
    @State private var message: String?

    var body: some View {
        HStack(spacing: 0) {
            button("Like", rating == .like ? "hand.thumbsup.fill" : "hand.thumbsup") { rate(.like) }
            button("Dislike", rating == .dislike ? "hand.thumbsdown.fill" : "hand.thumbsdown") { rate(.dislike) }
            button("Save", "text.badge.plus") { lists = try await account.playlists() }
            button("Comment", "text.bubble") { YouTubeApp.shared.commented = video }
            button("Subscribe", "bell") { message = "You are subscribed to \(try await account.subscribe(toChannelOf: video))." }
            Button { share() } label: { label("Share", "square.and.arrow.up") }.buttonStyle(.plain)
        }
        .frame(height: 40).background { YouTubeBar(isBlack: false) }
        .task { if account.isSignedIn { rating = (try? await account.rating(of: video)) ?? .none } }
        .confirmationDialog("Save to", isPresented: Binding { lists != nil } set: { if !$0 { lists = nil } }, titleVisibility: .visible) {
            ForEach(lists ?? []) { list in
                Button(list.title) {
                    run {
                        try await account.save(video, in: list.id)
                        message = "It is in “\(list.title)”."
                    }
                }
            }
        } message: {
            if lists?.isEmpty == true { Text("You have no playlists yet.") }
        }
        .alert(message ?? "", isPresented: Binding { message != nil } set: { if !$0 { message = nil } }) { Button("OK") {} }
    }

    private func label(_ name: String, _ symbol: String) -> some View {
        VStack(spacing: 1) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).frame(height: 19)
            Text(name).font(.custom("HelveticaNeue-Bold", fixedSize: 9)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .foregroundStyle(.white).shadow(color: .black.opacity(0.6), radius: 0, y: -1)
        .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
    }

    private func button(_ name: String, _ symbol: String, action: @escaping () async throws -> Void) -> some View {
        Button {
            guard account.isSignedIn else {
                account.problem = "Sign in to do that."
                return YouTubeApp.shared.select(.you)
            }
            run(action)
        } label: { label(name, symbol) }
        .buttonStyle(.plain)
    }

    private func run(_ action: @escaping () async throws -> Void) {
        Task { do { try await action() } catch { message = error.localizedDescription } }
    }

    private func rate(_ new: YouTubeAccount.Rating) {
        let old = rating
        // A second tap takes it back.
        rating = old == new ? .none : new
        run {
            do { try await account.rate(video, rating) } catch {
                rating = old
                throw error
            }
        }
    }

    private func share() {
        guard let url = URL(string: "https://youtu.be/" + video) else { return }
        YouTubePage.present(UIActivityViewController(activityItems: [url], applicationActivities: nil))
    }
}

/// A page to write a comment on, as the old app had it
private struct YouTubeCommentPage: View {
    let video: String
    @State private var text = ""
    @State private var problem: String?
    @State private var isBusy = false
    @FocusState private var isWriting: Bool

    private var words: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let look = Classic.look
        VStack(spacing: 0) {
            HStack {
                button("Cancel", look.back) { close() }
                Spacer()
                button("Post", look.main) { post() }.disabled(words.isEmpty || isBusy).opacity(words.isEmpty || isBusy ? 0.5 : 1)
            }
            .overlay {
                Text("Comment").font(.custom("HelveticaNeue-Bold", fixedSize: 20)).foregroundStyle(look.isFlat ? Classic.text : .white)
                    .shadow(color: .black.opacity(look.isFlat ? 0 : 0.5), radius: 0, y: -1).accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, 6).frame(height: 44).background(Classic.gradient(look.bar))
            TextField("Everybody can read it", text: $text, axis: .vertical).focused($isWriting)
                .font(.custom("Helvetica", fixedSize: 17)).foregroundStyle(.black).padding(12)
            if let problem { Text(problem).font(Classic.font(13)).foregroundStyle(.red).padding(.horizontal, 12) }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.white)
        .onAppear { isWriting = true }
    }

    private func button(_ title: String, _ colors: [Int], action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.custom("HelveticaNeue-Bold", fixedSize: 12)).foregroundStyle(Classic.look.isFlat ? Classic.detail : .white)
                .shadow(color: .black.opacity(Classic.look.isFlat ? 0 : 0.5), radius: 0, y: -1).padding(.horizontal, 10)
        }
        .buttonStyle(BarButtonStyle(shape: RoundedRectangle(cornerRadius: 5), colors: colors))
    }

    private func close() {
        OldKeyboard.shared.close()
        YouTubeApp.shared.commented = nil
    }

    private func post() {
        isBusy = true
        Task {
            do {
                try await YouTubeAccount.shared.comment(words, on: video)
                close()
            } catch { problem = error.localizedDescription }
            isBusy = false
        }
    }
}

// MARK: - The account

private struct YouTubeAccountPage: View {
    private let account = YouTubeAccount.shared
    @State private var subscriptions: [YouTubeAccount.Item] = []
    @State private var isCopied = false

    var body: some View {
        ClassicPage(title: account.profile?.name ?? "You") {
            if let problem = account.problem { ClassicGroup { warning(problem).classicRow() } }
            if account.isSignedIn { signedIn } else { signedOut }
        }
        .task(id: account.isSignedIn) {
            guard account.isSignedIn else { return subscriptions = [] }
            do {
                if account.profile == nil { try await account.loadProfile() }
                subscriptions = try await account.subscriptions()
            } catch { account.problem = error.localizedDescription }
        }
    }

    @ViewBuilder
    private var signedIn: some View {
        ClassicGroup {
            NavigationLink { YouTubeVideoList(title: "Liked Videos") { [(account.profile?.likes ?? "LL")] } } label: {
                ClassicLabel(icon: ClassicIcon(symbol: "hand.thumbsup.fill", colors: [0xF27A62, 0xB31E12]), title: "Liked Videos", leads: true)
            }
            .buttonStyle(ClassicRowStyle())
            NavigationLink { YouTubePlaylists() } label: {
                ClassicLabel(icon: ClassicIcon(symbol: "list.bullet", colors: [0x67B2F7, 0x155FC2]), title: "Playlists", leads: true)
            }
            .buttonStyle(ClassicRowStyle())
            NavigationLink { YouTubeVideoList(title: "Your Videos") { [account.profile?.uploads].compactMap { $0 } } } label: {
                ClassicLabel(icon: ClassicIcon(symbol: "video.fill", colors: [0x8ED35A, 0x3B9112]), title: "Your Videos", leads: true)
            }
            .buttonStyle(ClassicRowStyle())
        }
        ClassicGroup(header: "Subscriptions") {
            if subscriptions.isEmpty { ClassicLabel(title: "None yet").classicRow() }
            ForEach(subscriptions) { channel in
                Button { YouTubeApp.shared.show("/channel/\(channel.id)/videos") } label: { YouTubeRow(item: channel, isRound: true) }
                    .buttonStyle(ClassicRowStyle())
            }
        }
        Button("Sign Out") { Task { await account.signOut() } }.buttonStyle(ClassicButtonStyle(tint: .red, isBig: true))
    }

    @ViewBuilder
    private var signedOut: some View {
        @Bindable var account = account
        let isReady = YouTubeAccount.isValid(clientID: account.clientID)
        if isReady {
            ClassicGroup { signIn.classicRow() }
        } else {
            ClassicGroup(footer: "With your account, you can like, save and comment on videos, upload your own, and see your subscriptions and playlists.") {
                Text("Google only lets an app use an account with a client ID. You make it once, for free.")
                    .font(Classic.font(14)).foregroundStyle(Classic.text).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).classicRow()
            }
        }
        if !isReady {
            ClassicGroup(header: "Get a Client ID") {
                step(1, "Make a project in Google’s console:").classicRow()
                open("Open the Console", "https://console.cloud.google.com/projectcreate")
                step(2, "Turn on the YouTube Data API for it:").classicRow()
                open("Open the API’s Page", "https://console.cloud.google.com/apis/library/youtube.googleapis.com")
                step(3, "Press Get Started and choose External. Then add your own address under Audience → Test users:").classicRow()
                open("Open the Audience Page", "https://console.cloud.google.com/auth/audience")
                step(4, "Create a client of the type iOS, with this Bundle ID:").classicRow()
                Button { UIPasteboard.general.string = Bundle.main.bundleIdentifier; isCopied = true } label: {
                    ClassicLabel(title: isCopied ? "Copied" : "Copy the Bundle ID")
                }
                .buttonStyle(ClassicRowStyle())
                open("Open the Clients Page", "https://console.cloud.google.com/auth/clients")
                step(5, "Copy the client ID that you get, and paste it below.").classicRow()
            }
        }
        ClassicGroup(header: "Client ID", footer: isReady ? "Google’s page opens in a window of this \(BuiltInJIT.device), and the app never sees your password."
                     : account.clientID.isEmpty ? nil : "A client ID ends with .apps.googleusercontent.com") {
            HStack {
                TextField("Paste it here", text: $account.clientID).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .font(Classic.font(13)).foregroundStyle(Classic.detail)
                PasteButton(payloadType: String.self) { words in
                    Task { @MainActor in account.clientID = (words.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
                }
                .labelStyle(.titleOnly).controlSize(.small).tint(.gray)
            }
            .classicRow()
            if !isReady { signIn.disabled(true).classicRow() }
        }
    }

    private var signIn: some View {
        Button(account.isBusy ? "Wait…" : "Sign In with Google") { Task { await account.signIn() } }
            .buttonStyle(ClassicButtonStyle(tint: .blue, isBig: true)).disabled(account.isBusy)
    }

    private func open(_ title: String, _ address: String) -> some View {
        Button { if let url = URL(string: address) { UIApplication.shared.open(url) } } label: { ClassicLabel(title: title, detail: "Safari") }
            .buttonStyle(ClassicRowStyle())
    }
}

private struct YouTubePlaylists: View {
    @State private var lists: [YouTubeAccount.Item]?
    @State private var problem: String?

    var body: some View {
        ClassicPage(title: "Playlists", back: "You") {
            ClassicGroup {
                if let problem { warning(problem).classicRow() } else if lists == nil { ProgressView().frame(maxWidth: .infinity).classicRow() }
                if lists?.isEmpty == true { ClassicLabel(title: "None yet").classicRow() }
                ForEach(lists ?? []) { list in
                    NavigationLink { YouTubeVideoList(title: list.title) { [list.id] } } label: { YouTubeRow(item: list) }
                        .buttonStyle(ClassicRowStyle())
                }
            }
        }
        .task { do { lists = try await YouTubeAccount.shared.playlists() } catch { problem = error.localizedDescription } }
    }
}

private struct YouTubeVideoList: View {
    let title: String
    /// The playlists that it has the videos of
    let playlists: () -> [String]
    @State private var videos: [YouTubeAccount.Item]?
    @State private var problem: String?

    var body: some View {
        ClassicPage(title: title, back: "Back") {
            ClassicGroup {
                if let problem { warning(problem).classicRow() } else if videos == nil { ProgressView().frame(maxWidth: .infinity).classicRow() }
                if videos?.isEmpty == true { ClassicLabel(title: "No videos").classicRow() }
                // The same one can be there twice.
                ForEach(Array((videos ?? []).enumerated()), id: \.offset) { _, video in
                    Button { YouTubeApp.shared.show("/watch?v=" + video.id) } label: { YouTubeRow(item: video) }
                        .buttonStyle(ClassicRowStyle())
                }
            }
        }
        .task {
            do {
                var all: [YouTubeAccount.Item] = []
                for list in playlists() { all += try await YouTubeAccount.shared.videos(in: list) }
                videos = all
            } catch { problem = error.localizedDescription }
        }
    }
}

/// A picture with a title, as in the lists of the old app
private struct YouTubeRow: View {
    let item: YouTubeAccount.Item
    var isRound = false

    var body: some View {
        HStack(spacing: 10) {
            AsyncImage(url: URL(string: item.picture)) { $0.resizable().scaledToFill() } placeholder: { Color(white: 0.85) }
                .frame(width: isRound ? 40 : 88, height: isRound ? 40 : 50).clipShape(RoundedRectangle(cornerRadius: isRound ? 20 : 3))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(Classic.font(15, bold: true)).foregroundStyle(Classic.text).lineLimit(2)
                if !item.detail.isEmpty { Text(item.detail).font(Classic.font(12)).foregroundStyle(Classic.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}
