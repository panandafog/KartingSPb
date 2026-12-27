import KartingCore
import Foundation

enum PrimoAccountError: LocalizedError {
    case credentials, expired, format, storage

    var errorDescription: String? {
        switch self {
        case .credentials: String(localized: "Primo не принял логин или пароль.")
        case .expired: String(localized: "Сессия Primo истекла. Войдите снова.")
        case .format: String(localized: "Ответ Primo не удалось прочитать.")
        case .storage: String(localized: "Не удалось обновить сохранённую сессию Primo.")
        }
    }
}

struct PrimoBestTimesClient {
    typealias Option = PrimoCabinet.Option
    typealias Filter = PrimoCabinet.Filter
    typealias Ranking = PrimoCabinet.Ranking
    typealias Page = PrimoCabinet.Page
    typealias Selection = PrimoCabinet.Selection

    struct Account {
        let ranking: Ranking
        var cookies: PrimoCookies
    }

    static let center = PrimoCabinet.center
    static let cabinet = PrimoCabinet.cabinet
    private static let loginURL = PrimoCabinet.loginURL
    private static let resultsURL = PrimoCabinet.resultsURL
    private let http: URLSessionHTTPTransport
    private let keychain: any ActivityBoxTrackStorage

    struct Credentials: Codable {
        let login: String
        let password: String
        let memberID: String
    }

    struct SavedLogin: Codable {
        let cookies: PrimoCookies?
        let credentials: Credentials?
    }

    init(http: URLSessionHTTPTransport = .privateRequests(),
         keychain: any ActivityBoxTrackStorage = ActivityBoxKeychain(service: "com.panandafog.karting.primo.session")) {
        self.http = http
        self.keychain = keychain
    }

    func savedLogin() throws -> SavedLogin? {
        let saved: Data?
        do { saved = try keychain.load(for: .primo) } catch { throw PrimoAccountError.storage }
        guard let saved else { return nil }
        let decoder = JSONDecoder()
        if let login = try? decoder.decode(SavedLogin.self, from: saved), login.cookies != nil || login.credentials != nil {
            return login
        }
        guard let legacyCookies = try? decoder.decode(PrimoCookies.self, from: saved) else {
            throw PrimoAccountError.storage
        }
        return SavedLogin(cookies: legacyCookies, credentials: nil)
    }

    func restore(cookies: PrimoCookies) async throws -> Account {
        guard !cookies.isEmpty else { throw PrimoAccountError.expired }
        return try await account(cookies: cookies)
    }

    func signIn(login: String, password: String) async throws -> Account {
        let bootstrap = try await request(Self.loginURL, cookies: .init())
        var form = PrimoCabinet.loginFields(login: login)
        form["password"] = password
        let result = try await request(PrimoCabinet.loginEndpoint, cookies: bootstrap.cookies, form: form, referer: Self.loginURL)
        try Self.decode { try PrimoCabinet.checkLogin(result.text) }
        return try await account(cookies: result.cookies)
    }

    func save(cookies: PrimoCookies, credentials: Credentials?) throws {
        guard !cookies.isEmpty else { throw PrimoAccountError.expired }
        do {
            try keychain.save(JSONEncoder().encode(SavedLogin(cookies: cookies, credentials: credentials)), for: .primo)
        } catch {
            throw PrimoAccountError.storage
        }
    }

    func clear() throws {
        do { try keychain.remove(for: .primo) } catch { throw PrimoAccountError.storage }
    }

    func page(selection: Selection, start: Int, account: Account) async throws -> (Page, PrimoCookies) {
        guard !account.cookies.isEmpty else { throw PrimoAccountError.expired }
        let fields = PrimoCabinet.fields(selection, start: start, config: account.ranking)
        let result = try await request(PrimoCabinet.resultsEndpoint, cookies: account.cookies, form: fields, referer: Self.resultsURL)
        let page = try Self.decode {
            try PrimoCabinet.parsePage(Data(result.text.utf8), searched: start == 1 && !selection.search.isEmpty)
        }
        return (page, result.cookies)
    }

    private func account(cookies: PrimoCookies) async throws -> Account {
        let result = try await request(Self.resultsURL, cookies: cookies, retry: true)
        let ranking = try Self.decode { try PrimoCabinet.parseRanking(result.text) }
        guard !result.cookies.isEmpty else { throw PrimoAccountError.expired }
        return Account(ranking: ranking, cookies: result.cookies)
    }

    func request(_ url: URL, cookies: PrimoCookies, form: [String: String]? = nil,
                 referer: URL? = nil, retry: Bool = false) async throws -> (text: String, cookies: PrimoCookies) {
        guard let host = url.host, Self.isCabinetURL(url) || Self.isMobileURL(url) else { throw PrimoAccountError.format }
        let mobile = Self.isMobileURL(url)
        let loginPath = mobile ? "/gokarts/app/login.php" : Self.loginURL.path
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: form == nil ? 15 : 30)
        request.setValue(cookies.header(for: url), forHTTPHeaderField: "Cookie")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        if mobile && url.path.hasPrefix("/gokarts/functions/") {
            request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        }
        if let form {
            request.httpMethod = "POST"
            request.httpBody = Self.formBody(form)
            request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
            request.setValue("https://" + host, forHTTPHeaderField: "Origin")
            request.setValue(referer?.absoluteString, forHTTPHeaderField: "Referer")
        }
        let (data, response) = try await http.response(for: request, retry: retry)
        try checkSession(response, for: url, loginPath: loginPath)
        guard (200..<300).contains(response.statusCode) else { throw HTTPResponseError(status: response.statusCode) }
        guard let text = String(data: data, encoding: .utf8) else { throw PrimoAccountError.format }
        if url.path != loginPath, text.contains("class=\"login_form ax-form\"") || text.trimmingCharacters(in: .whitespacesAndNewlines) == "not_log" {
            throw PrimoAccountError.expired
        }
        var updated = cookies
        updated.accept(response: response, from: url)
        return (text, updated)
    }

    func portrait(at url: URL, cookies: PrimoCookies) async throws -> (Data, PrimoCookies) {
        guard Self.isCabinetURL(url) else { throw PrimoAccountError.format }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue(cookies.header(for: url), forHTTPHeaderField: "Cookie")
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        let (data, response) = try await http.response(for: request)
        try checkSession(response, for: url, loginPath: Self.loginURL.path)
        guard response.statusCode == 200, response.mimeType?.hasPrefix("image/") == true, (1...5_000_000).contains(data.count) else {
            throw PrimoAccountError.format
        }
        var updated = cookies
        updated.accept(response: response, from: url)
        return (data, updated)
    }

    private func checkSession(_ response: HTTPURLResponse, for url: URL, loginPath: String) throws {
        if response.statusCode == 401 { throw PrimoAccountError.expired }
        guard (300..<400).contains(response.statusCode),
              let location = response.value(forHTTPHeaderField: "Location"),
              let redirect = URL(string: location, relativeTo: url)?.absoluteURL,
              redirect.host == url.host, redirect.path == loginPath,
              Self.isCabinetURL(redirect) || Self.isMobileURL(redirect) else { return }
        throw PrimoAccountError.expired
    }

    static func isCabinetURL(_ url: URL) -> Bool { PrimoCabinet.isCabinetURL(url) }

    static func decode<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch PrimoCabinetError.expired {
            throw PrimoAccountError.expired
        } catch PrimoCabinetError.credentials {
            throw PrimoAccountError.credentials
        } catch {
            throw PrimoAccountError.format
        }
    }

    static func isMobileURL(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "app.primokarting.ru" && (url.port == nil || url.port == 443)
            && url.user == nil && url.password == nil && url.path.hasPrefix("/gokarts/")
    }

    static func formBody(_ fields: [String: String]) -> Data {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func encode(_ value: String) -> String {
            value.addingPercentEncoding(withAllowedCharacters: allowed)?.replacingOccurrences(of: "%20", with: "+") ?? ""
        }
        return Data(fields.keys.sorted().map { "\(encode($0))=\(encode(fields[$0, default: ""]))" }.joined(separator: "&").utf8)
    }
}

// Keep cabinet cookies separate from the mobile site and system cookie storage.
struct PrimoCookies: Codable, Equatable {
    private struct Entry: Codable, Equatable {
        let name: String
        let value: String
        let domain: String
        let path: String
        let expires: Date?
        let httpOnly: Bool?

        var isValid: Bool { expires.map { $0 > .now } ?? true }

        func matchesPath(_ requested: String) -> Bool {
            path == requested || requested.hasPrefix(path.hasSuffix("/") ? path : path + "/")
        }

        func sameKey(as other: Entry) -> Bool { name == other.name && domain == other.domain && path == other.path }
    }

    private var entries: [Entry] = []

    var isEmpty: Bool { !entries.contains(where: \.isValid) }

    var webCookies: [HTTPCookie] {
        entries.filter { $0.isValid && ($0.domain == "apex-timing.com" || $0.domain == "www.apex-timing.com") }.compactMap { entry in
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: entry.name, .value: entry.value, .path: entry.path, .secure: "TRUE",
                .domain: entry.domain == "apex-timing.com" ? ".apex-timing.com" : entry.domain
            ]
            if let expires = entry.expires { properties[.expires] = expires }
            if entry.httpOnly == true { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            return HTTPCookie(properties: properties)
        }
    }

    func header(for url: URL) -> String? {
        guard let domains = Self.allowedDomains(for: url) else { return nil }
        let value = entries.filter { domains.contains($0.domain) && $0.isValid && $0.matchesPath(url.path) }
            .sorted { $0.path.count > $1.path.count }
            .map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        return value.isEmpty ? nil : value
    }

    mutating func accept(response: HTTPURLResponse, from url: URL) {
        guard let domains = Self.allowedDomains(for: url) else { return }
        let fields = response.allHeaderFields.reduce(into: [String: String]()) { fields, header in
            if let key = header.key as? String, let value = header.value as? String { fields[key] = value }
        }
        entries.removeAll { !$0.isValid }
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url) {
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            guard domains.contains(domain) else { continue }
            let entry = Entry(name: cookie.name, value: cookie.value, domain: domain, path: cookie.path,
                              expires: cookie.expiresDate, httpOnly: cookie.isHTTPOnly)
            entries.removeAll { $0.sameKey(as: entry) }
            if entry.isValid, !entry.value.isEmpty { entries.append(entry) }
        }
    }

    private static func allowedDomains(for url: URL) -> Set<String>? {
        if PrimoBestTimesClient.isCabinetURL(url) { return ["apex-timing.com", "www.apex-timing.com"] }
        if PrimoBestTimesClient.isMobileURL(url) { return ["primokarting.ru", "app.primokarting.ru"] }
        return nil
    }
}
