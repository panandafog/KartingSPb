import Foundation

struct LicenseScan {
    let venue: String
    let code: String
    private static let license = "https://smstim.in?"
    private static let transfer = "KartingSPb:login:1:"

    init?(_ payload: String) {
        guard payload.utf8.count <= 256 else { return nil }
        let fields: [String]
        if payload.hasPrefix(Self.license) {
            let suffix = payload.dropFirst(Self.license.count)
            guard let json = String(suffix).removingPercentEncoding,
                  let pair = try? JSONDecoder().decode([String].self, from: Data(json.utf8)) else { return nil }
            fields = pair
        } else if payload.hasPrefix(Self.transfer) {
            fields = payload.dropFirst(Self.transfer.count).components(separatedBy: ":")
        } else { return nil }
        guard fields.count == 2, fields[0].range(of: #"\A[a-z0-9]{1,64}\z"#, options: .regularExpression) != nil,
              fields[1].range(of: #"\A[a-zA-Z0-9]{4,32}\z"#, options: .regularExpression) != nil else { return nil }
        venue = fields[0]
        code = fields[1].lowercased()
    }

    static func transferPayload(license: String, code: String) -> String? {
        guard license.hasPrefix(Self.license), Self(license)?.code != code.lowercased(),
              let fields = try? JSONDecoder().decode([String].self, from: Data(license.dropFirst(Self.license.count).utf8)),
              fields.count == 2 else { return nil }
        let payload = transfer + fields[0] + ":" + code
        return Self(payload) == nil ? nil : payload
    }

    enum Failure: LocalizedError {
        case invalid, club, rejected
        var errorDescription: String? {
            switch self {
            case .invalid: String(localized: "Нужен QR-код входа или лицензии Activity Box.")
            case .club: String(localized: "QR-код другого клуба. Выберите его в приложении.")
            case .rejected: String(localized: "Клуб отклонил код. Попробуйте QR-код входа или войдите по почте.")
            }
        }
    }
}
