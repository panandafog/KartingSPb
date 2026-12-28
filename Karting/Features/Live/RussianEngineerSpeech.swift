import Foundation

enum RussianEngineerStyle: String, Codable, CaseIterable {
    case decimal, concise, timeFirst, team, detailed
}

/// The timing board, a duration and a change of position use different forms of the same number.
/// Keep the vocabulary finite so that a locked phone can play any result from prepared clips.
struct RussianEngineerSpeech {
    let style: RussianEngineerStyle
    let format: EngineerTimeFormat

    private enum Form { case number, feminine, accusative }

    private static let small = [
        "ноль", "один", "два", "три", "четыре", "пять", "шесть", "семь", "восемь", "девять",
        "десять", "одиннадцать", "двенадцать", "тринадцать", "четырнадцать", "пятнадцать",
        "шестнадцать", "семнадцать", "восемнадцать", "девятнадцать"
    ]
    private static let tens = ["двадцать", "тридцать", "сорок", "пятьдесят", "шестьдесят", "семьдесят", "восемьдесят", "девяносто"]
    private static let hundreds = ["сто", "двести", "триста", "четыреста", "пятьсот", "шестьсот", "семьсот", "восемьсот", "девятьсот"]
    private static let places = [
        "первое", "второе", "третье", "четвёртое", "пятое", "шестое", "седьмое", "восьмое", "девятое", "десятое",
        "одиннадцатое", "двенадцатое", "тринадцатое", "четырнадцатое", "пятнадцатое", "шестнадцатое",
        "семнадцатое", "восемнадцатое", "девятнадцатое", "двадцатое"
    ]

    private static func number(_ value: Int, _ form: Form = .number) -> String {
        if value > 999 {
            return String(value).compactMap(\.wholeNumberValue).map { small[$0] }.joined(separator: " ")
        }
        if value >= 100 {
            let prefix = hundreds[value / 100 - 1]
            return value % 100 == 0 ? prefix : prefix + " " + number(value % 100, form)
        }
        if value >= 20 {
            let prefix = tens[value / 10 - 2]
            return value % 10 == 0 ? prefix : prefix + " " + number(value % 10, form)
        }
        if value == 1, form != .number { return form == .feminine ? "одна" : "одну" }
        if value == 2, form != .number { return "две" }
        return small[value]
    }

    private static func noun(_ value: Int, _ one: String, _ few: String, _ many: String) -> String {
        if (11...14).contains(value % 100) { return many }
        switch value % 10 {
        case 1: return one
        case 2...4: return few
        default: return many
        }
    }

    private static func seconds(_ value: Int, _ form: Form, omitOne: Bool) -> String {
        let unit = noun(value, form == .accusative ? "секунду" : "секунда", "секунды", "секунд")
        return omitOne && value == 1 ? unit : number(value, form) + " " + unit
    }

    private static func fraction(_ value: Int, scale: Int, form: Form) -> String {
        let root = scale == 10 ? "десят" : scale == 100 ? "сот" : "тысячн"
        let ending = noun(value, form == .accusative ? "ую" : "ая", "ых", "ых")
        return number(value, form) + " " + root + ending
    }

    func position(_ place: Int, finish: Bool = false) -> String {
        guard (1...Self.places.count).contains(place) else { return "позиция " + Self.number(place) }
        let ordinal = Self.places[place - 1]
        if style == .team, !finish {
            if place == 1 { return "лидируем" }
            if place == 3 { return "идём третьими" }
            return "идём " + ordinal.dropLast(2) + "ыми"
        }
        return ordinal + " место"
    }

    func movement(_ change: Int) -> String {
        let count = abs(change)
        let gained = change > 0
        let action: String
        switch style {
        case .team: action = gained ? "отыграли" : "уступили"
        case .detailed: action = gained ? "поднялись на" : "опустились на"
        default: action = gained ? "плюс" : "минус"
        }
        let signed = style != .team && style != .detailed
        let amount = Self.number(count, signed ? .feminine : .accusative)
        return action + " " + amount + " " + Self.noun(count, signed ? "позиция" : "позицию", "позиции", "позиций")
    }

    func lapTime(_ milliseconds: Int, best: Bool = false) -> String? {
        guard let (seconds, fraction) = format.rounded(milliseconds) else { return nil }
        let scale = 1_000 / format.precision.rawValue
        let detailed = style == .detailed
        let form: Form = detailed && !best ? .accusative : .feminine
        let prefix = detailed && !best ? "круг за " : ""
        if scale == 1 { return prefix + Self.seconds(seconds, form, omitOne: false) }
        if style == .decimal {
            let whole = Self.number(seconds, .feminine) + " " + Self.noun(seconds, "целая", "целых", "целых")
            return whole + " " + Self.fraction(fraction, scale: scale, form: .feminine)
        }
        // In the short call the implied noun is «секунда». The digits after the pause stand alone.
        let shortForm: Form = style == .team ? .number : .feminine
        if fraction == 0 {
            if detailed { return prefix + "ровно " + Self.seconds(seconds, form, omitOne: false) }
            return Self.number(seconds, shortForm) + " ровно"
        }
        if style == .concise && format.precision == .tenths {
            return Self.number(seconds, .feminine) + " и " + Self.number(fraction, .feminine)
        }
        // A short group like "восемьдесят пять" must never turn 32.085 into 32.85.
        if detailed || scale == 10 || (scale == 1_000 && fraction < 100) || seconds == 0 {
            let tail = Self.fraction(fraction, scale: scale, form: form)
            if seconds == 0 { return prefix + tail }
            let head = scale == 10 && !detailed ? Self.number(seconds, form) : Self.seconds(seconds, form, omitOne: false)
            return prefix + head + " и " + tail
        }
        let head = Self.number(seconds, shortForm)
        let tail = (fraction < 10 ? "ноль " : "") + Self.number(fraction)
        return head + (style == .team ? " и " : ", ") + tail
    }

    /// Differences are rounded once, then expressed in the shortest exact unit.
    private func duration(_ milliseconds: Int, form: Form) -> String? {
        guard let (seconds, fraction) = format.rounded(milliseconds) else { return nil }
        var amount = fraction
        var scale = 1_000 / format.precision.rawValue
        if amount == 0 { return Self.seconds(seconds, form, omitOne: true) }
        while amount.isMultiple(of: 10) {
            amount /= 10
            scale /= 10
        }
        if scale == 10 && amount == 5 {
            if seconds == 0 { return "полсекунды" }
            if seconds == 1 { return "полторы секунды" }
        }
        let tail = Self.fraction(amount, scale: scale, form: form)
        if seconds == 0 { return tail }
        return Self.seconds(seconds, form, omitOne: true) + " и " + tail
    }

    func comparison(_ change: Int) -> String? {
        guard let gap = duration(abs(change), form: style == .timeFirst ? .feminine : .accusative) else { return nil }
        let faster = change < 0
        switch style {
        case .decimal, .concise: return "на " + gap + (faster ? " быстрее" : " медленнее")
        case .timeFirst: return (faster ? "минус " : "плюс ") + gap
        case .team: return (faster ? "сняли " : "потеряли ") + gap
        case .detailed: return (faster ? "быстрее на " : "медленнее на ") + gap
        }
    }

    func interval(_ milliseconds: Int) -> String? {
        duration(milliseconds, form: .feminine)
    }

    // All inflections are available at all precisions, even after changing rounding mid-race.
    var vocabulary: [String] {
        var keys = Self.small + Self.tens + Self.hundreds + ["одна", "одну", "две", "ровно", "и"]
        keys += ["секунда", "секунду", "секунды", "секунд", "полсекунды", "полторы секунды"]
        for root in ["десят", "сот", "тысячн"] {
            keys += ["ая", "ую", "ых"].map { root + $0 }
        }
        keys += ["позиция", "позицию", "позиции", "позиций"]
        keys += (1...Self.places.count).map { position($0, finish: true) }
        switch style {
        case .decimal, .concise:
            keys += ["плюс", "минус", "на", "быстрее", "медленнее"]
            if style == .decimal { keys += ["целая", "целых"] }
        case .timeFirst: keys += ["плюс", "минус"]
        case .team:
            keys += ["сняли", "потеряли", "отыграли", "уступили"]
            keys += (1...Self.places.count).map { position($0) }
        case .detailed: keys += ["круг за", "быстрее на", "медленнее на", "поднялись на", "опустились на"]
        }
        return keys
    }

    /// Prefer a single intonation for a pair of digits, with the smaller words above as a fallback.
    static let groups: [String] = {
        var keys = (1...9).map { "ноль " + number($0) }
        for value in 21...99 where !value.isMultiple(of: 10) {
            keys.append(number(value))
            if value % 10 == 1 || value % 10 == 2 { keys.append(number(value, .feminine)) }
            if value % 10 == 1 { keys.append(number(value, .accusative)) }
        }
        return keys
    }()
}
