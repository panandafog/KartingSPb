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
    struct Option: Identifiable {
        let id: String
        let label: String
        let group: String?
    }

    struct Filter {
        let selected: String
        let options: [Option]
    }

    struct Ranking {
        let memberID: String
        let nickname: String?
        let track: Filter
        let kart: Filter
        let gender: Filter
        let period: Filter
        let count: Int
        let challenge: Int
        let minAge: Int
        let maxAge: Int
    }

    struct Page {
        struct Row: Identifiable, Equatable {
            var id: Int { rank }
            let rank: Int
            let name: String
            let time: String
            let kart: String?
            let linkedMemberID: String?
        }

        let rows: [Row]
        let total: Int
        let nextStart: Int?
        let memberFound: Bool?
    }

    struct Selection: Hashable {
        var track: String
        var kart: String
        var gender: String
        var period: String
        var search = ""

        init(_ ranking: Ranking) {
            track = ranking.track.selected
            kart = ranking.kart.selected
            gender = ranking.gender.selected
            period = ranking.period.selected
        }
    }

    struct Account {
        let ranking: Ranking
        var cookies: PrimoCookies
    }

    private static let origin = "https://www.apex-timing.com"
    static let center = "51"
    static let cabinet = URL(string: origin + "/gokarts/")!
    private static let loginURL = URL(string: "login.php?center=" + center, relativeTo: cabinet)!.absoluteURL
    private static let resultsURL = URL(string: "results.php?center=" + center, relativeTo: cabinet)!.absoluteURL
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
        let legacyCookies = try? decoder.decode(PrimoCookies.self, from: saved)
        return SavedLogin(cookies: legacyCookies, credentials: nil)
    }

    func restore(cookies: PrimoCookies) async throws -> Account {
        guard !cookies.isEmpty else { throw PrimoAccountError.expired }
        return try await account(cookies: cookies)
    }

    func signIn(login: String, password: String) async throws -> Account {
        let bootstrap = try await request(Self.loginURL, cookies: .init())
        let endpoint = URL(string: "functions/request_login.php", relativeTo: Self.cabinet)!.absoluteURL
        let form = ["type": "login", "center_id": Self.center, "pseudo_email": login, "password": password]
        let result = try await request(endpoint, cookies: bootstrap.cookies, form: form, referer: Self.loginURL)
        let reply = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty, !reply.lowercased().hasPrefix("<!doctype"), !reply.lowercased().hasPrefix("<html") else {
            throw PrimoAccountError.format
        }
        guard reply == "ok" else { throw PrimoAccountError.credentials }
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
        let config = account.ranking
        let gender = selection.gender.components(separatedBy: ";")
        let period = selection.period.components(separatedBy: ";")
        let search = start == 1 ? selection.search : ""
        let fields = [
            "center_id": Self.center, "challenge_id": String(config.challenge), "track_id": selection.track, "kart_id": selection.kart,
            "sex": gender[0], "weight": gender.dropFirst().first ?? "0",
            "period_id": period[0], "period_start": period.dropFirst().first ?? "", "period_end": period.dropFirst(2).first ?? "",
            "age_min": String(config.minAge), "age_max": String(config.maxAge), "start": String(start), "count": String(config.count),
            "search": search
        ]
        let endpoint = URL(string: "functions/request_results.php", relativeTo: Self.cabinet)!.absoluteURL
        let result = try await request(endpoint, cookies: account.cookies, form: fields, referer: Self.resultsURL)
        let page = try Self.parsePage(Data(result.text.utf8), searched: !search.isEmpty)
        return (page, result.cookies)
    }

    private func account(cookies: PrimoCookies) async throws -> Account {
        let result = try await request(Self.resultsURL, cookies: cookies)
        let ranking = try Self.parseRanking(result.text)
        return Account(ranking: ranking, cookies: result.cookies)
    }

    func request(_ url: URL, cookies: PrimoCookies, form: [String: String]? = nil,
                         referer: URL? = nil) async throws -> (text: String, cookies: PrimoCookies) {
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
        let (data, response) = try await http.response(for: request)
        let redirect = response.value(forHTTPHeaderField: "Location").flatMap { URL(string: $0, relativeTo: url) }
        if response.statusCode == 401 || ((300..<400).contains(response.statusCode) && redirect?.path == loginPath) {
            throw PrimoAccountError.expired
        }
        guard (200..<300).contains(response.statusCode) else { throw HTTPResponseError(status: response.statusCode) }
        guard let text = String(data: data, encoding: .utf8) else { throw PrimoAccountError.format }
        if url.path != loginPath, text.contains("class=\"login_form ax-form\"") { throw PrimoAccountError.expired }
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
        let redirect = response.value(forHTTPHeaderField: "Location").flatMap { URL(string: $0, relativeTo: url) }
        if response.statusCode == 401 || ((300..<400).contains(response.statusCode) && redirect?.path == Self.loginURL.path) {
            throw PrimoAccountError.expired
        }
        guard response.statusCode == 200, response.mimeType?.hasPrefix("image/") == true, (1...5_000_000).contains(data.count) else {
            throw PrimoAccountError.format
        }
        var updated = cookies
        updated.accept(response: response, from: url)
        return (data, updated)
    }

    static func isCabinetURL(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == cabinet.host && (url.port == nil || url.port == 443)
            && url.user == nil && url.password == nil && url.path.hasPrefix("/gokarts/")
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

extension PrimoBestTimesClient {
    static func parseRanking(_ html: String) throws -> Ranking {
        guard let config = ArchiveHTML.firstCapture(#"(?s)\bvar\s+results_config\s*=\s*\{(.*?)\};"#, in: html) else {
            throw PrimoAccountError.format
        }
        let member = configValue("member_log_id", in: config)
        guard let member else { throw PrimoAccountError.format }
        guard !member.isEmpty, member != "0" else { throw PrimoAccountError.expired }
        guard let count = configValue("count", in: config).flatMap(Int.init), (1...100).contains(count) else {
            throw PrimoAccountError.format
        }
        let nickname = configValue("member_log_name", in: config).map(ArchiveHTML.plainText)
        return Ranking(memberID: member, nickname: nickname, track: filter("track", defaultID: "0", in: html),
                       kart: filter("kart", defaultID: "0", in: html), gender: filter("gender", defaultID: "0;0", in: html), period: filter("period", defaultID: "0", in: html), count: count,
                       challenge: configValue("challenge_id", in: config).flatMap(Int.init) ?? 0,
                       minAge: configValue("age_min", in: config).flatMap(Int.init) ?? 0,
                       maxAge: configValue("age_max", in: config).flatMap(Int.init) ?? 0)
    }

    static func configValue(_ key: String, in config: String) -> String? {
        let pattern = #"(?m)^\s*"?\#(key)"?\s*:\s*("(?:\\.|[^"\\])*"|-?\d+)\s*,?"#
        guard let value = ArchiveHTML.firstCapture(pattern, in: config) else { return nil }
        if value.hasPrefix("\"") { return try? JSONDecoder().decode(String.self, from: Data(value.utf8)) }
        return value
    }

    static func attribute(_ name: String, in tag: String) -> String? {
        ArchiveHTML.firstCapture(#"(?:^|\s)\#(name)\s*=\s*"([^"]*)""#, in: tag)
    }

    private static func filter(_ name: String, defaultID: String, in html: String) -> Filter {
        let pattern = #"(?is)<div\b[^>]*\sid="filter_\#(name)"[^>]*>(.*?)</div>"#
        guard let section = ArchiveHTML.firstCapture(pattern, in: html) else { return Filter(selected: defaultID, options: []) }
        let itemPattern = #"(?is)<li\b([^>]*)>\s*(.*?)(?=</li>|<li\b)"#
        var seen = Set<String>()
        var groups: [String: String] = [:]
        var selected: String?
        let options = ArchiveHTML.matches(itemPattern, in: section).compactMap { match -> Option? in
            guard let tag = ArchiveHTML.group(1, of: match, in: section), let id = attribute("data-value", in: tag),
                  let content = ArchiveHTML.group(2, of: match, in: section),
                  ArchiveHTML.matches(#"(?i)(?:^|\s)(?:disabled|data-hidden|data-unactive)(?=[\s=]|$)"#, in: tag).isEmpty else { return nil }
            let label = ArchiveHTML.plainText(content)
            guard !label.isEmpty else { return nil }
            if let group = attribute("data-parent_group", in: tag) {
                groups[group] = label
                return nil
            }
            guard seen.insert(id).inserted else { return nil }
            if attribute("data-selected", in: tag) == "1" { selected = id }
            let groupID = id.contains(";") ? id.components(separatedBy: ";").first : nil
            return Option(id: id, label: label, group: groupID.flatMap { groups[$0] })
        }
        return Filter(selected: selected ?? (options.contains { $0.id == defaultID } ? defaultID : options.first?.id ?? defaultID),
                      options: options)
    }

    static func parsePage(_ data: Data, searched: Bool) throws -> Page {
        struct Response: Decodable {
            let html: String
            let member_found: Bool?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              let table = ArchiveHTML.firstCapture(#"(?is)<table\b([^>]*\bclass="ranking_table"[^>]*)>"#, in: response.html),
              let total = attribute("data-result_number", in: table).flatMap(Int.init), total >= 0 else { throw PrimoAccountError.format }
        let rows = ArchiveHTML.matches(#"(?is)<tr\b([^>]*)>(.*?)</tr>"#, in: response.html).compactMap { match -> Page.Row? in
            guard let tag = ArchiveHTML.group(1, of: match, in: response.html),
                  let html = ArchiveHTML.group(2, of: match, in: response.html),
                  let rank = cell("rank", in: html).map(ArchiveHTML.plainText).flatMap(Int.init), rank > 0,
                  let name = cell("pseudo", in: html).map(ArchiveHTML.plainText), !name.isEmpty,
                  let time = cell("value", in: html).map(ArchiveHTML.plainText), !time.isEmpty else { return nil }
            let kart = cell("kart", in: html).map(ArchiveHTML.plainText).flatMap { $0.isEmpty ? nil : $0 }
            return Page.Row(rank: rank, name: name, time: time, kart: kart, linkedMemberID: linkedMemberID(in: tag))
        }
        guard total == 0 || !rows.isEmpty else { throw PrimoAccountError.format }
        let last = attribute("data-last_rank", in: table).flatMap(Int.init) ?? rows.last?.rank ?? 0
        return Page(rows: rows, total: total, nextStart: last > 0 && last < total ? last + 1 : nil,
                    memberFound: searched ? response.member_found : nil)
    }

    static func cell(_ name: String, in html: String) -> String? {
        ArchiveHTML.firstCapture(#"(?is)<td\b[^>]*\bclass="\#(name)"[^>]*>(.*?)</td>"#, in: html)
    }
}

// URLSession's storage is disabled for this client. Only the single Apex HTTPS origin can use these cookies.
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
