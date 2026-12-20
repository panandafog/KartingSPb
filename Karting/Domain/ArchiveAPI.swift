import Foundation

enum ArchiveAPI: String, CaseIterable, Identifiable, Sendable {
    case standard
    case activityBox

    var id: Self { self }

    func effective(on track: RaceTrack) -> Self {
        track.usesActivityBox ? self : .standard
    }

    var title: String {
        switch self {
        case .standard: String(localized: "Kart Chrono и публичный архив")
        case .activityBox: "Activity Box"
        }
    }
}

enum DataSource: Hashable, Sendable {
    case kartChronoArchive, kartChronoLive, publicArchive, publicLive
    case apexPhoto, apexMemberHistory, apexMemberStandings, apexMemberCard
    case apexLive, apexRecords, apexBestTimes, apexMemberProfile, primoMobile, kartCenterArchive
    case activityBoxProfile, activityBoxPhoto, activityBoxHistory, activityBoxProtocol, activityBoxRanking
    case activityBoxClub, activityBoxLive, activityBoxSaved, activityBoxCatalogue, onDevice

    private static let publicSite = URL(string: "https://timing.batyrshin.name")!
    private static let kartChronoSite = URL(string: "https://rodeodrive.kartchrono.com")!
    private static let kartChronoSocket = URL(string: "wss://kartchrono.com:9180")!
    static var publicArchiveHost: String { publicSite.host ?? "" }

    var title: String {
        switch self {
        case .kartChronoArchive: String(localized: "Архив Kart Chrono · \(Self.kartChronoSite.host ?? "")")
        case .kartChronoLive: String(localized: "Табло Kart Chrono · \(Self.kartChronoSocket.host ?? "")")
        case .publicArchive: String(localized: "Публичный архив · \(Self.publicSite.host ?? "")")
        case .publicLive: String(localized: "Публичное табло · \(Self.publicSite.host ?? "")")
        case .activityBoxClub: String(localized: "Activity Box API · клуб")
        case .activityBoxProfile: String(localized: "Activity Box API · профиль")
        case .activityBoxPhoto: String(localized: "Activity Box API · фото")
        case .activityBoxHistory: String(localized: "Activity Box API · личная история")
        case .activityBoxProtocol: String(localized: "Activity Box API · протоколы")
        case .activityBoxRanking: String(localized: "Activity Box API · рейтинг")
        case .activityBoxLive: String(localized: "Табло Activity Box · WebSocket")
        case .activityBoxSaved: String(localized: "Табло Activity Box · записи на устройстве")
        case .activityBoxCatalogue: String(localized: "Activity Box API · каталог методов")
        case .apexLive: String(localized: "Табло Apex Timing")
        case .apexPhoto: String(localized: "Apex Timing · фотография")
        case .apexBestTimes: String(localized: "Apex Timing · лучшие круги")
        case .apexRecords: String(localized: "Рекорды Apex Timing")
        case .apexMemberProfile: String(localized: "Apex Timing · профиль")
        case .apexMemberHistory: String(localized: "Apex Timing · история заездов")
        case .apexMemberStandings: String(localized: "Apex Timing · результаты заезда")
        case .apexMemberCard: String(localized: "Apex Timing · карта участника")
        case .primoMobile: "app.primokarting.ru"
        case .kartCenterArchive: String(localized: "Архив Kart-Center")
        case .onDevice: String(localized: "На этом устройстве")
        }
    }

    static func live(on track: RaceTrack, origin: LiveTimingOrigin) -> Self {
        switch origin {
        case .standard:
            switch track {
            case .drive: .kartChronoLive
            case .primo: .apexLive
            default: .publicLive
            }
        case .activityBox: .activityBoxLive
        }
    }
}

extension RaceTrack {
    var archiveDataSource: DataSource {
        switch self {
        case .drive: .kartChronoArchive
        case .primo: .kartCenterArchive
        default: .publicArchive
        }
    }

    var publicCatalogSource: DataSource { self == .primo ? .kartCenterArchive : .publicArchive }
}

struct ActivityBoxAccessCheck: Identifiable, Sendable {
    enum Status: Equatable, Sendable {
        case authorizationRequired
        case raceAPIAvailable
        case raceAPIUnavailable
        case serverError(Int)
        case networkError

        var title: String {
            switch self {
            case .authorizationRequired: String(localized: "Требуется авторизация")
            case .raceAPIAvailable: String(localized: "Методы объявлены")
            case .raceAPIUnavailable: String(localized: "Часть методов отсутствует")
            case .serverError(let code): String(localized: "Сервер вернул HTTP \(code)")
            case .networkError: String(localized: "Проверка недоступна")
            }
        }
    }

    let track: RaceTrack
    let status: Status

    var id: RaceTrack { track }
}

protocol ActivityBoxAccessChecking: Sendable {
    func checkAccess() async throws -> [ActivityBoxAccessCheck]
}
