import AuthenticationServices
import CryptoKit
import Observation
import Security
import UIKit

/// The user's account on YouTube. Google offers two things to apps, and this uses both as they are: signing in on a page of
/// Google in a window of the system, which this app can't look into, and the YouTube Data API. They need a client ID, which
/// everybody can get from Google. Without one, all but the account works.
@MainActor @Observable
final class YouTubeAccount {
    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    struct Profile: Equatable { var name, picture, likes, uploads: String }
    struct Item: Identifiable, Equatable { var id, title, detail, picture: String }
    enum Rating: String { case like, dislike, none }

    static let shared = YouTubeAccount()

    /// 123-abc.apps.googleusercontent.com
    var clientID = UserDefaults.standard.string(forKey: "youTubeClientID") ?? "" {
        didSet { UserDefaults.standard.set(clientID, forKey: "youTubeClientID") }
    }
    private(set) var profile: Profile?
    private(set) var isSignedIn = Keychain.read() != nil
    private(set) var isBusy = false
    var problem: String?

    @ObservationIgnored private var access: (token: String, until: Date)?
    @ObservationIgnored private var session: ASWebAuthenticationSession?
    @ObservationIgnored private let anchor = Anchor()

    private static let ending = ".apps.googleusercontent.com"
    static func isValid(clientID: String) -> Bool {
        clientID.hasSuffix(ending) && clientID.count > ending.count
            && clientID.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-".contains($0)) }
    }

    /// Where Google's page leads back to
    private var scheme: String { "com.googleusercontent.apps." + clientID.dropLast(Self.ending.count) }

    // MARK: Signing in

    func signIn() async {
        guard !isBusy else { return }
        guard Self.isValid(clientID: clientID) else {
            problem = "This is not a client ID. It ends in \(Self.ending)."
            return
        }
        isBusy = true
        defer { isBusy = false }
        problem = nil
        do {
            let secret = Self.random(), state = Self.random(), back = scheme + ":/signed-in"
            let proof = Self.base64(Data(SHA256.hash(data: Data(secret.utf8))))
            var page = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
            page.queryItems = [
                "client_id": clientID, "redirect_uri": back, "response_type": "code", "state": state,
                "scope": "https://www.googleapis.com/auth/youtube.force-ssl", "code_challenge": proof, "code_challenge_method": "S256"
            ].map { URLQueryItem(name: $0.key, value: $0.value) }
            let answer = try await ask(page.url!)
            let values = URLComponents(url: answer, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String? { values.first { $0.name == name }?.value }
            guard value("state") == state, let code = value("code") else {
                throw Problem("Google did not allow it: \(value("error") ?? "no answer").")
            }
            try await getToken(["grant_type": "authorization_code", "code": code, "code_verifier": secret, "redirect_uri": back])
            isSignedIn = true
            try await loadProfile()
        } catch {
            if (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin { problem = error.localizedDescription }
        }
    }

    private func ask(_ page: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            var waiting: CheckedContinuation<URL, Error>? = continuation
            func finish(_ result: Result<URL, Error>) {
                waiting?.resume(with: result)
                waiting = nil
            }
            let session = ASWebAuthenticationSession(url: page, callbackURLScheme: scheme) { url, error in
                DispatchQueue.main.async {
                    if let url { finish(.success(url)) } else { finish(.failure(error ?? Problem("Google did not answer."))) }
                }
            }
            session.presentationContextProvider = anchor
            self.session = session
            if !session.start() { finish(.failure(Problem("Google’s page does not open."))) }
        }
    }

    func signOut() async {
        let token = Keychain.read()
        Keychain.write(nil)
        (access, profile, isSignedIn, problem) = (nil, nil, false, nil)
        guard let token else { return }
        // Google forgets it too.
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke")!)
        request.httpMethod = "POST"
        request.httpBody = Self.form(["token": token])
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        _ = try? await URLSession.shared.data(for: request)
    }

    private func getToken(_ values: [String: String]) async throws {
        struct Answer: Decodable { var access_token: String, expires_in: Double, refresh_token: String? }
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.httpBody = Self.form(values.merging(["client_id": clientID]) { old, _ in old })
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else {
            if (response as? HTTPURLResponse)?.statusCode == 400, values["refresh_token"] != nil {
                // While a client ID is in its test, Google only lets it in for seven days.
                Keychain.write(nil)
                (access, profile, isSignedIn) = (nil, nil, false)
                throw Problem("Google wants you to sign in again.")
            }
            throw Problem(Self.message(data) ?? "Google did not answer.")
        }
        access = (answer.access_token, Date() + answer.expires_in - 60)
        if let token = answer.refresh_token { Keychain.write(token) }
    }

    // MARK: The YouTube Data API

    private typealias Object = [String: Any]

    @discardableResult
    private func call(_ name: String, _ query: [String: String], method: String = "GET", body: Object? = nil) async throws -> Object {
        var address = URLComponents(string: "https://www.googleapis.com/youtube/v3/" + name)!
        address.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        address.percentEncodedQuery = address.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: address.url!)
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, _) = try await send(request)
        return (try? JSONSerialization.jsonObject(with: data)) as? Object ?? [:]
    }

    /// Sends something in the name of the user. An upload that goes on has the status 308.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if access.map({ $0.until < Date() }) ?? true {
            guard let token = Keychain.read() else { throw Problem("Sign in first, in the tab You.") }
            try await getToken(["grant_type": "refresh_token", "refresh_token": token])
        }
        var request = request
        request.setValue("Bearer \(access?.token ?? "")", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse, 200..<300 ~= response.statusCode || response.statusCode == 308 else {
            throw Problem(Self.message(data) ?? "YouTube did not answer.")
        }
        return (data, response)
    }

    func loadProfile() async throws {
        let answer = try await call("channels", ["part": "snippet,contentDetails", "mine": "true"])
        guard let channel = (answer["items"] as? [Object])?.first else {
            throw Problem("This account has no channel yet. Make one on YouTube’s website first.")
        }
        let lists = (channel["contentDetails"] as? Object)?["relatedPlaylists"] as? Object
        let item = Self.item(channel, id: "")
        profile = Profile(name: item.title, picture: item.picture, likes: lists?["likes"] as? String ?? "LL",
                          uploads: lists?["uploads"] as? String ?? "")
    }

    /// The first 50, which is the most that comes at once
    func subscriptions() async throws -> [Item] {
        try await items("subscriptions", ["mine": "true", "order": "relevance"]) {
            (($0["snippet"] as? Object)?["resourceId"] as? Object)?["channelId"] as? String
        }
    }

    func playlists() async throws -> [Item] { try await items("playlists", ["mine": "true"]) { $0["id"] as? String } }

    func videos(in playlist: String) async throws -> [Item] {
        try await items("playlistItems", ["playlistId": playlist]) {
            (($0["snippet"] as? Object)?["resourceId"] as? Object)?["videoId"] as? String
        }
    }

    private func items(_ name: String, _ query: [String: String], id: (Object) -> String?) async throws -> [Item] {
        let answer = try await call(name, query.merging(["part": "snippet", "maxResults": "50"]) { old, _ in old })
        return (answer["items"] as? [Object] ?? []).compactMap { object in id(object).map { Self.item(object, id: $0) } }
    }

    private static func item(_ object: Object, id: String) -> Item {
        let about = object["snippet"] as? Object ?? [:], pictures = about["thumbnails"] as? Object ?? [:]
        let picture = ["medium", "default"].lazy.compactMap { (pictures[$0] as? Object)?["url"] as? String }.first ?? ""
        return Item(id: id, title: about["title"] as? String ?? "", detail: about["videoOwnerChannelTitle"] as? String ?? "", picture: picture)
    }

    func rating(of video: String) async throws -> Rating {
        let answer = try await call("videos/getRating", ["id": video])
        return ((answer["items"] as? [Object])?.first?["rating"] as? String).flatMap(Rating.init) ?? .none
    }

    func rate(_ video: String, _ rating: Rating) async throws {
        try await call("videos/rate", ["id": video, "rating": rating.rawValue], method: "POST")
    }

    func save(_ video: String, in playlist: String) async throws {
        try await call("playlistItems", ["part": "snippet"], method: "POST", body: [
            "snippet": ["playlistId": playlist, "resourceId": ["kind": "youtube#video", "videoId": video]]
        ])
    }

    /// Gives the name of the channel.
    func subscribe(toChannelOf video: String) async throws -> String {
        let about = try await snippet(of: video)
        try await call("subscriptions", ["part": "snippet"], method: "POST", body: [
            "snippet": ["resourceId": ["kind": "youtube#channel", "channelId": about["channelId"] as? String ?? ""]]
        ])
        return about["channelTitle"] as? String ?? "the channel"
    }

    func comment(_ text: String, on video: String) async throws {
        let channel = try await snippet(of: video)["channelId"] as? String ?? ""
        try await call("commentThreads", ["part": "snippet"], method: "POST", body: [
            "snippet": ["channelId": channel, "videoId": video, "topLevelComment": ["snippet": ["textOriginal": text]]]
        ])
    }

    private func snippet(of video: String) async throws -> Object {
        let answer = try await call("videos", ["part": "snippet", "id": video])
        return (answer["items"] as? [Object])?.first?["snippet"] as? Object ?? [:]
    }

    // MARK: Small things

    private static func message(_ data: Data) -> String? {
        guard let answer = (try? JSONSerialization.jsonObject(with: data)) as? Object else { return nil }
        let text = (answer["error"] as? Object)?["message"] as? String ?? answer["error_description"] as? String
        // Some have links in them.
        return text?.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
    }

    private static func form(_ values: [String: String]) -> Data {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return Data(values.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }
            .joined(separator: "&").utf8)
    }

    private static func base64(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func random() -> String { base64(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }) }

    private final class Anchor: NSObject, ASWebAuthenticationPresentationContextProviding {
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            MainActor.assumeIsolated {
                UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
            }
        }
    }

    /// What lets the app in again, until the user signs out
    private enum Keychain {
        private static let place: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "YouTube", kSecAttrAccount: "account"]

        static func read() -> String? {
            var found: CFTypeRef?
            let query = place.merging([kSecReturnData: true]) { old, _ in old }
            guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }

        static func write(_ token: String?) {
            SecItemDelete(place as CFDictionary)
            guard let token else { return }
            let item = place.merging([kSecValueData: Data(token.utf8), kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]) { old, _ in old }
            SecItemAdd(item as CFDictionary, nil)
        }
    }
}
