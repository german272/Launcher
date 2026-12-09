import Foundation

struct CalcResult {
    let input: String
    let inputLabel: String
    let output: String
    let outputLabel: String
    /// What ↩ copies: the number without grouping spaces.
    let copyValue: String
    /// RGB 0…1 for a colour swatch next to the result.
    var swatch: [Double]? = nil
}

/// Inline calculator: arithmetic, %, functions, units and currencies (also mixed in one expression, crypto included),
/// time zones, dates, number bases and colours — typed straight into the search field.
enum Calculator {
    static func evaluate(_ text: String) -> CalcResult? {
        let s = clean(text)
        guard !s.isEmpty, s.count < 200 else { return nil }
        if let r = Extras.evaluate(s) { return r }
        if let r = Converter.convert(s) { return r }
        // Half-typed target ("… to", "… в"): keep showing the sum so the card doesn't blink out while typing.
        if let m = Extras.match(#"^(.*\S)\s+(?:t|to|i|in|int|into|в|во|-|->|=|=>|→)$"#, s), let left = m[1],
           let r = Converter.convert(left, partial: true) { return r }
        guard let tokens = MathParser.tokenize(s), let value = MathParser.evaluate(tokens), value.isFinite else { return nil }
        // A lone number isn't worth a card — except a hex/binary literal, which reads as its decimal value.
        let literal = tokens.count == 1 && (s.hasPrefix("0x") || s.hasPrefix("0b"))
        guard MathParser.looksLikeMath(tokens) || literal else { return nil }
        let output = format(value)
        return CalcResult(input: s, inputLabel: literal ? "Литерал" : "Выражение", output: output,
                          outputLabel: words(value) ?? "Результат", copyValue: plain(value))
    }

    /// True for what is being typed as a calculation ("(20usd + 2", "15% of"), so the launcher doesn't run a
    /// file search over half-typed maths on every key.
    static func looksLikeExpression(_ text: String) -> Bool {
        let s = clean(text)
        if s.hasPrefix("(") || s.hasPrefix("=") || s.hasPrefix("√") { return true }
        let left = Converter.split(s).left
        guard let tokens = MathParser.tokenize(left, units: true), tokens.count >= 2,
              tokens.contains(where: { if case .number = $0 { return true }; return false }) else { return false }
        return tokens.contains { t in
            switch t {
            case .op, .percent, .factorial, .lparen, .rparen, .unit: true
            default: false
            }
        }
    }

    /// Lowercased, "ё" → "е", without "сколько будет" / "what is" in front.
    static func clean(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "ё", with: "е")
        for filler in ["сколько будет ", "посчитай ", "calculate ", "calc ", "what is ", "what's ", "="] where s.hasPrefix(filler) {
            s = String(s.dropFirst(filler.count)).trimmingCharacters(in: .whitespaces)
        }
        return s
    }

    static func format(_ value: Double, maxFraction: Int = 10) -> String {
        let v = tidy(value)
        if v != 0 && (abs(v) >= 1e15 || abs(v) < 1e-9) { return String(format: "%.6g", v) }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = maxFraction
        f.usesGroupingSeparator = true
        return f.string(from: NSNumber(value: v)) ?? "\(v)"
    }

    /// Money: 2 decimals, or enough to show a small amount of crypto ("0,00105").
    static func moneyDigits(_ v: Double) -> Int {
        let a = abs(v)
        guard a > 0, a < 1 else { return 2 }
        return min(10, Int((-log10(a)).rounded(.up)) + 3)
    }

    static func plain(_ value: Double) -> String {
        format(value).replacingOccurrences(of: "\u{00A0}", with: "").replacingOccurrences(of: "\u{202F}", with: "")
            .replacingOccurrences(of: " ", with: "")
    }

    /// Removes binary floating point noise: 0.1 + 0.2 → 0.3.
    static func tidy(_ v: Double) -> Double { Double(String(format: "%.12g", v)) ?? v }

    /// "1 234" → "одна тысяча двести тридцать четыре".
    private static func words(_ value: Double) -> String? {
        let v = tidy(value)
        guard v == v.rounded(), abs(v) < 1e12 else { return nil }
        let f = NumberFormatter()
        f.numberStyle = .spellOut
        return f.string(from: NSNumber(value: v))?.capitalizedFirst
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

// MARK: - Arithmetic with units

/// A number, optionally with a unit ("20 USD"), and whether it was written as a percent.
struct Quantity {
    var value: Double
    var unit: CalcUnit?
    var percent = false
    var number: Double { percent ? value / 100 : value }
}

enum MathParser {
    enum Token: Equatable {
        case number(Double)
        case op(Character)      // + - * / ^
        case lparen, rparen
        case ident(String)
        case percent, factorial
        case unit(CalcUnit)
    }

    private static let functions: [String: (Double) -> Double] = [
        "sqrt": { $0.squareRoot() }, "√": { $0.squareRoot() }, "cbrt": cbrt, "abs": abs,
        "sin": sin, "cos": cos, "tan": tan, "tg": tan, "asin": asin, "acos": acos, "atan": atan,
        "ln": log, "log": log10, "lg": log10, "log2": log2, "exp": exp,
        "round": { $0.rounded() }, "floor": floor, "ceil": ceil,
    ]
    private static let constants: [String: Double] = ["pi": .pi, "π": .pi, "e": M_E, "пи": .pi]
    private static let symbols: [Character: String] = [
        "$": "usd", "€": "eur", "£": "gbp", "₽": "rub", "₸": "kzt", "₴": "uah", "₺": "try", "₾": "gel",
        "₹": "inr", "₩": "krw", "₪": "ils", "฿": "thb", "₿": "btc",
    ]

    /// With `units`, unit and currency names become `.unit` tokens ("20usd", "$5", "3 km/h"),
    /// and "of"/"от" multiply ("15% of 200").
    static func tokenize(_ s: String, units: Bool = false) -> [Token]? {
        var tokens: [Token] = []
        let chars = Array(s.lowercased())
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == " " { i += 1; continue }
            if c.isNumber || (c == "." && i + 1 < chars.count && chars[i + 1].isNumber) {
                // Hex / binary literals.
                if c == "0", i + 1 < chars.count, chars[i + 1] == "x" || chars[i + 1] == "b" {
                    let radix = chars[i + 1] == "x" ? 16 : 2
                    var j = i + 2
                    var digits = ""
                    while j < chars.count, chars[j].isHexDigit { digits.append(chars[j]); j += 1 }
                    guard let v = Int(digits, radix: radix) else { return nil }
                    tokens.append(.number(Double(v)))
                    i = j
                    continue
                }
                var text = ""
                var seenDot = false
                while i < chars.count {
                    let d = chars[i]
                    if d.isNumber { text.append(d); i += 1; continue }
                    // "3,5" and "3.5" are both decimals; "1 000 000" is one number.
                    if (d == "." || d == ","), !seenDot, i + 1 < chars.count, chars[i + 1].isNumber {
                        seenDot = true; text.append("."); i += 1; continue
                    }
                    if d == " ", !seenDot, groupOfThree(chars, at: i + 1) {
                        i += 1; continue
                    }
                    break
                }
                guard let v = Double(text) else { return nil }
                tokens.append(.number(v))
                continue
            }
            if c.isLetter || c == "√" || c == "π" {
                var name = String(c)
                i += 1
                if c != "√" {
                    while i < chars.count, chars[i].isLetter || chars[i].isNumber { name.append(chars[i]); i += 1 }
                }
                if functions[name] != nil || constants[name] != nil {
                    tokens.append(.ident(name))
                } else if name == "x" || name == "х" {
                    tokens.append(.op("*"))
                } else if name == "of" || name == "от" {
                    tokens.append(.op("*"))
                } else if units {
                    // "km/h", "м/с": a unit with a slash in it.
                    if i + 1 < chars.count, chars[i] == "/", chars[i + 1].isLetter {
                        var j = i + 1, tail = ""
                        while j < chars.count, chars[j].isLetter { tail.append(chars[j]); j += 1 }
                        if let u = Converter.unit(named: name + "/" + tail, exactOnly: true) {
                            tokens.append(.unit(u)); i = j; continue
                        }
                    }
                    guard let u = Converter.unit(named: name) else { return nil }
                    tokens.append(.unit(u))
                } else {
                    return nil
                }
                continue
            }
            if units, let code = symbols[c], let u = Converter.unit(named: code) {
                tokens.append(.unit(u)); i += 1; continue
            }
            switch c {
            case "+": tokens.append(.op("+"))
            case "-", "−", "–": tokens.append(.op("-"))
            case "*", "×", "·": tokens.append(.op("*"))
            case "/", "÷", ":": tokens.append(.op("/"))
            case "^": tokens.append(.op("^"))
            case "(": tokens.append(.lparen)
            case ")": tokens.append(.rparen)
            case "%": tokens.append(.percent)
            case "!": tokens.append(.factorial)
            default: return nil
            }
            i += 1
        }
        return tokens
    }

    private static func groupOfThree(_ chars: [Character], at i: Int) -> Bool {
        guard i + 2 < chars.count, chars[i].isNumber, chars[i + 1].isNumber, chars[i + 2].isNumber else { return false }
        return i + 3 == chars.count || !chars[i + 3].isNumber
    }

    /// A lone number isn't worth a calculator card; an operation or a function is.
    static func looksLikeMath(_ tokens: [Token]) -> Bool {
        guard tokens.count >= 2 else { return false }
        return tokens.contains { t in
            switch t {
            case .op, .percent, .factorial, .ident: true
            default: false
            }
        }
    }

    /// A plain number (nil when the expression has units).
    static func evaluate(_ tokens: [Token]) -> Double? {
        guard let q = quantity(tokens), q.unit == nil else { return nil }
        return q.number
    }

    static func quantity(_ tokens: [Token]) -> Quantity? {
        var parser = Parser(tokens: tokens)
        guard let v = parser.expression(), parser.atEnd else { return nil }
        return v
    }

    private struct Parser {
        let tokens: [Token]
        var pos = 0

        var atEnd: Bool { pos == tokens.count }
        var peek: Token? { pos < tokens.count ? tokens[pos] : nil }

        mutating func expression() -> Quantity? {
            guard var left = term() else { return nil }
            while case .op(let o)? = peek, o == "+" || o == "-" {
                pos += 1
                guard let right = term(), let sum = Self.add(left, right, minus: o == "-") else { return nil }
                left = sum
            }
            return left
        }

        /// "200 + 10%" = 220, like on a pocket calculator; "20 USD + 20 EUR" adds in dollars;
        /// "100 USD + 5" means 105 USD.
        static func add(_ l: Quantity, _ r: Quantity, minus: Bool) -> Quantity? {
            let sign: Double = minus ? -1 : 1
            if r.percent { return Quantity(value: l.number + sign * l.number * r.value / 100, unit: l.unit) }
            switch (l.unit, r.unit) {
            case (nil, nil): return Quantity(value: l.number + sign * r.number)
            case (let u?, nil): return Quantity(value: l.number + sign * r.number, unit: u)
            case (nil, let u?): return Quantity(value: l.number + sign * r.number, unit: u)
            case (let a?, let b?):
                guard a.kind == b.kind, let rv = Converter.convertValue(r.number, from: b, to: a) else { return nil }
                return Quantity(value: l.number + sign * rv, unit: a)
            }
        }

        mutating func term() -> Quantity? {
            guard var left = unary() else { return nil }
            while true {
                if case .op(let o)? = peek, o == "*" || o == "/" {
                    pos += 1
                    guard let right = unary(), let v = Self.multiply(left, right, divide: o == "/") else { return nil }
                    left = v
                } else if let t = peek, t == .lparen || isIdent(t) || isNumber(t) {
                    // Implicit multiplication: "2pi", "3(4+1)" — and "1 h 30 min", "5 ft 11 in" add up.
                    guard let right = unary() else { return nil }
                    if let a = left.unit, let b = right.unit, a.kind == b.kind {
                        guard let sum = Self.add(left, right, minus: false) else { return nil }
                        left = sum
                    } else {
                        guard let v = Self.multiply(left, right, divide: false) else { return nil }
                        left = v
                    }
                } else {
                    return left
                }
            }
        }

        static func multiply(_ l: Quantity, _ r: Quantity, divide: Bool) -> Quantity? {
            switch (l.unit, r.unit) {
            case (nil, nil): return Quantity(value: divide ? l.number / r.number : l.number * r.number)
            case (let u?, nil): return Quantity(value: divide ? l.number / r.number : l.number * r.number, unit: u)
            case (nil, let u?): return divide ? nil : Quantity(value: l.number * r.number, unit: u)
            case (let a?, let b?):
                // "1 BTC / 1 ETH" — a ratio of the same kind.
                guard divide, a.kind == b.kind, let rv = Converter.convertValue(r.number, from: b, to: a) else { return nil }
                return Quantity(value: l.number / rv)
            }
        }

        mutating func unary() -> Quantity? {
            if case .op(let o)? = peek, o == "-" || o == "+" {
                pos += 1
                guard var v = unary() else { return nil }
                if o == "-" { v.value = -v.value }
                return v
            }
            return power()
        }

        mutating func power() -> Quantity? {
            guard let base = postfix() else { return nil }
            if case .op("^")? = peek {
                pos += 1
                guard let exp = unary(), base.unit == nil, exp.unit == nil else { return nil }
                return Quantity(value: pow(base.number, exp.number))
            }
            return base
        }

        mutating func postfix() -> Quantity? {
            guard var v = primary() else { return nil }
            while let t = peek {
                if t == .percent { pos += 1; v.percent = true } else if t == .factorial {
                    pos += 1
                    let n = v.number
                    guard v.unit == nil, n >= 0, n == n.rounded(), n <= 170 else { return nil }
                    v = Quantity(value: (1...max(Int(n), 1)).reduce(1.0) { $0 * Double($1) })
                } else if case .unit(let u) = t {
                    // "20 usd", "(10 + 5) km"
                    guard v.unit == nil else { return v }
                    pos += 1
                    v.unit = u
                } else { break }
            }
            return v
        }

        mutating func primary() -> Quantity? {
            guard let t = peek else { return nil }
            pos += 1
            switch t {
            case .number(let n): return Quantity(value: n)
            case .lparen:
                // A missing ")" at the very end is forgiven while typing: "(20usd + 20 eur".
                guard let v = expression() else { return nil }
                if peek == .rparen { pos += 1 } else if !atEnd { return nil }
                return v
            case .unit(let u):
                // "$20", "€(10+5)"
                guard var v = postfix(), v.unit == nil else { return nil }
                v.unit = u
                return v
            case .ident(let name):
                if let c = MathParser.constants[name] { return Quantity(value: c) }
                guard let f = MathParser.functions[name], let arg = power(), arg.unit == nil else { return nil }
                return Quantity(value: f(arg.number))
            default: return nil
            }
        }

        private func isIdent(_ t: Token) -> Bool { if case .ident = t { return true }; return false }
        private func isNumber(_ t: Token) -> Bool { if case .number = t { return true }; return false }
    }
}

// MARK: - Units and currencies

struct CalcUnit: Equatable {
    enum Kind { case length, mass, temperature, data, time, volume, speed, area, currency }
    let kind: Kind
    let short: String
    let name: String
    let factor: Double          // to the base unit of the kind (for currency: unused)
    var aliases: [String]

    static func == (a: CalcUnit, b: CalcUnit) -> Bool { a.kind == b.kind && a.short == b.short }
}

enum Converter {
    private static let units: [CalcUnit] = [
        CalcUnit(kind: .length, short: "мм", name: "Миллиметры", factor: 0.001, aliases: ["mm", "мм", "миллиметр", "миллиметров"]),
        CalcUnit(kind: .length, short: "см", name: "Сантиметры", factor: 0.01, aliases: ["cm", "см", "сантиметр", "сантиметров"]),
        CalcUnit(kind: .length, short: "м", name: "Метры", factor: 1, aliases: ["m", "м", "метр", "метров", "метра", "meter", "meters"]),
        CalcUnit(kind: .length, short: "км", name: "Километры", factor: 1000, aliases: ["km", "км", "километр", "километров", "километра"]),
        CalcUnit(kind: .length, short: "in", name: "Дюймы", factor: 0.0254, aliases: ["in", "inch", "inches", "дюйм", "дюйма", "дюймов", "\""]),
        CalcUnit(kind: .length, short: "ft", name: "Футы", factor: 0.3048, aliases: ["ft", "foot", "feet", "фут", "футов", "фута"]),
        CalcUnit(kind: .length, short: "yd", name: "Ярды", factor: 0.9144, aliases: ["yd", "yard", "yards", "ярд", "ярдов"]),
        CalcUnit(kind: .length, short: "mi", name: "Мили", factor: 1609.344, aliases: ["mi", "mile", "miles", "миля", "миль", "мили"]),
        CalcUnit(kind: .length, short: "nmi", name: "Морские мили", factor: 1852, aliases: ["nmi", "мор. миль"]),
        CalcUnit(kind: .mass, short: "мг", name: "Миллиграммы", factor: 0.000001, aliases: ["mg", "мг"]),
        CalcUnit(kind: .mass, short: "г", name: "Граммы", factor: 0.001, aliases: ["g", "г", "гр", "грамм", "граммов", "gram", "grams"]),
        CalcUnit(kind: .mass, short: "кг", name: "Килограммы", factor: 1, aliases: ["kg", "кг", "килограмм", "килограммов", "kilo", "kilos"]),
        CalcUnit(kind: .mass, short: "т", name: "Тонны", factor: 1000, aliases: ["t", "т", "тонна", "тонн", "тонны", "tons", "tonne", "tonnes"]),
        CalcUnit(kind: .mass, short: "oz", name: "Унции", factor: 0.028349523125, aliases: ["oz", "ounce", "ounces", "унция", "унций", "унции"]),
        CalcUnit(kind: .mass, short: "lb", name: "Фунты", factor: 0.45359237, aliases: ["lb", "lbs", "pound", "pounds", "фунт", "фунтов", "фунта"]),
        CalcUnit(kind: .temperature, short: "°C", name: "Цельсий", factor: 1, aliases: ["c", "°c", "°с", "celsius", "цельсий", "цельсия"]),
        CalcUnit(kind: .temperature, short: "°F", name: "Фаренгейт", factor: 1, aliases: ["f", "°f", "fahrenheit", "фаренгейт", "фаренгейта"]),
        CalcUnit(kind: .temperature, short: "K", name: "Кельвин", factor: 1, aliases: ["k", "kelvin", "кельвин", "кельвинов"]),
        CalcUnit(kind: .data, short: "Б", name: "Байты", factor: 1, aliases: ["b", "byte", "bytes", "байт", "байта", "байтов"]),
        CalcUnit(kind: .data, short: "КБ", name: "Килобайты", factor: 1e3, aliases: ["kb", "кб", "килобайт"]),
        CalcUnit(kind: .data, short: "МБ", name: "Мегабайты", factor: 1e6, aliases: ["mb", "мб", "мегабайт"]),
        CalcUnit(kind: .data, short: "ГБ", name: "Гигабайты", factor: 1e9, aliases: ["gb", "гб", "гигабайт"]),
        CalcUnit(kind: .data, short: "ТБ", name: "Терабайты", factor: 1e12, aliases: ["tb", "тб", "терабайт"]),
        CalcUnit(kind: .data, short: "КиБ", name: "Кибибайты", factor: 1024, aliases: ["kib", "киб"]),
        CalcUnit(kind: .data, short: "МиБ", name: "Мебибайты", factor: 1_048_576, aliases: ["mib", "миб"]),
        CalcUnit(kind: .data, short: "ГиБ", name: "Гибибайты", factor: 1_073_741_824, aliases: ["gib", "гиб"]),
        CalcUnit(kind: .time, short: "мс", name: "Миллисекунды", factor: 0.001, aliases: ["ms", "мс"]),
        CalcUnit(kind: .time, short: "с", name: "Секунды", factor: 1, aliases: ["s", "sec", "secs", "seconds", "сек", "секунд", "секунды", "секунда"]),
        CalcUnit(kind: .time, short: "мин", name: "Минуты", factor: 60, aliases: ["min", "mins", "minutes", "мин", "минут", "минуты", "минута"]),
        CalcUnit(kind: .time, short: "ч", name: "Часы", factor: 3600, aliases: ["h", "hr", "hrs", "hours", "ч", "час", "часа", "часов"]),
        CalcUnit(kind: .time, short: "дн", name: "Дни", factor: 86400, aliases: ["d", "day", "days", "дн", "день", "дня", "дней"]),
        CalcUnit(kind: .time, short: "нед", name: "Недели", factor: 604_800, aliases: ["wk", "week", "weeks", "нед", "неделя", "недели", "недель"]),
        CalcUnit(kind: .time, short: "лет", name: "Годы", factor: 31_557_600, aliases: ["yr", "year", "years", "год", "года", "лет"]),
        CalcUnit(kind: .volume, short: "мл", name: "Миллилитры", factor: 0.001, aliases: ["ml", "мл"]),
        CalcUnit(kind: .volume, short: "л", name: "Литры", factor: 1, aliases: ["l", "л", "литр", "литров", "литра", "liter", "liters"]),
        CalcUnit(kind: .volume, short: "gal", name: "Галлоны (США)", factor: 3.785411784, aliases: ["gal", "gallon", "gallons", "галлон", "галлонов"]),
        CalcUnit(kind: .volume, short: "fl oz", name: "Жидкие унции", factor: 0.0295735295625, aliases: ["floz", "fl oz"]),
        CalcUnit(kind: .volume, short: "tbsp", name: "Столовые ложки", factor: 0.01478676478125, aliases: ["tbsp", "стл"]),
        CalcUnit(kind: .volume, short: "tsp", name: "Чайные ложки", factor: 0.00492892159375, aliases: ["tsp", "чл"]),
        CalcUnit(kind: .volume, short: "pt", name: "Пинты (США)", factor: 0.473176473, aliases: ["pint", "pints", "пинта", "пинты", "пинт"]),
        CalcUnit(kind: .volume, short: "cup", name: "Чашки (США)", factor: 0.2365882365, aliases: ["cup", "cups", "чашка", "чашки", "чашек"]),
        CalcUnit(kind: .speed, short: "км/ч", name: "Километры в час", factor: 1 / 3.6, aliases: ["kmh", "km/h", "кмч", "км/ч"]),
        CalcUnit(kind: .speed, short: "м/с", name: "Метры в секунду", factor: 1, aliases: ["m/s", "мс/", "м/с"]),
        CalcUnit(kind: .speed, short: "mph", name: "Мили в час", factor: 0.44704, aliases: ["mph"]),
        CalcUnit(kind: .speed, short: "уз", name: "Узлы", factor: 0.514444, aliases: ["kn", "knot", "knots", "узел", "узлов", "уз"]),
        CalcUnit(kind: .area, short: "м²", name: "Квадратные метры", factor: 1, aliases: ["m2", "м2", "м²", "m²", "кв.м", "квм"]),
        CalcUnit(kind: .area, short: "км²", name: "Квадратные километры", factor: 1e6, aliases: ["km2", "км2", "км²"]),
        CalcUnit(kind: .area, short: "га", name: "Гектары", factor: 10_000, aliases: ["ha", "га", "гектар", "гектаров"]),
        CalcUnit(kind: .area, short: "сот.", name: "Сотки", factor: 100, aliases: ["сотка", "сотки", "соток", "сот"]),
        CalcUnit(kind: .area, short: "ft²", name: "Квадратные футы", factor: 0.09290304, aliases: ["ft2", "ft²", "sqft"]),
        CalcUnit(kind: .area, short: "acre", name: "Акры", factor: 4046.8564224, aliases: ["acre", "acres", "акр", "акров"]),
    ] + Currency.units

    private static let byAlias: [String: CalcUnit] = {
        var map: [String: CalcUnit] = [:]
        for u in units { for a in u.aliases { map[a] = map[a] ?? u } }
        return map
    }()
    private static let aliasesByLength = byAlias.keys.sorted { $0.count > $1.count }

    private static let separators = [" in ", " to ", " в ", " во ", " -> ", " → ", " = ", " => ", " into ", " к "]

    /// Splits "… to rub" at the rightmost separator: "5 ft 11 in to cm" → ("5 ft 11 in", "cm").
    static func split(_ s: String) -> (left: String, right: String?) {
        var best: Range<String.Index>?
        for sep in separators {
            if let r = s.range(of: sep, options: .backwards), best.map({ r.lowerBound > $0.lowerBound }) ?? true { best = r }
        }
        guard let best else { return (s, nil) }
        return (String(s[..<best.lowerBound]).trimmingCharacters(in: .whitespaces),
                String(s[best.upperBound...]).trimmingCharacters(in: .whitespaces))
    }

    /// Currency names that mean "show me the rate" when typed alone ("usd", "биткоин"); other short aliases
    /// ("р", "сум", "try") would pop a card up in the middle of typing an ordinary word.
    private static let bareRateWords: Set<String> = [
        "usd", "eur", "gbp", "cny", "jpy", "kzt", "uah", "byn", "gel", "amd", "azn", "uzs", "kgs", "chf", "aed",
        "thb", "inr", "krw", "ils", "pln", "czk", "cad", "aud", "sek", "nok", "rsd", "vnd", "idr", "hkd", "sgd",
        "mxn", "brl", "rub", "btc", "eth", "usdt", "usdc", "ton", "bnb", "xrp", "doge", "trx", "ltc", "xmr", "shib",
        "доллар", "евро", "юань", "биткоин", "биткоина", "биток", "эфир", "эфириум", "тенге", "лари", "фунт стерлингов",
    ]

    /// `partial`: the text is a half-typed query; only a sum with units counts.
    static func convert(_ text: String, partial: Bool = false) -> CalcResult? {
        var s = text
        // "курс доллара", "курс btc к рублю", "price eth"
        var ratePhrase = false
        for prefix in ["курс ", "rate ", "price ", "цена ", "стоимость "] where s.hasPrefix(prefix) {
            s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            ratePhrase = true
        }
        var (left, right) = split(s)
        if !ratePhrase, right != nil, s.contains(" к ") { return nil }  // " к " only in "курс X к Y"

        var target: CalcUnit?
        if let right {
            if let u = unit(named: right) {
                target = u
            } else if let r = legacy(s) {
                return r
            } else {
                // "… to ru" while typing "rub": the sum without a target, if the left side is one.
                let r = partial ? nil : convert(left, partial: true)
                return r
            }
        }

        guard var tokens = MathParser.tokenize(left, units: true), !tokens.isEmpty,
              tokens.contains(where: { if case .unit = $0 { return true }; return false }) else { return partial ? nil : legacy(s) }
        if partial, tokens.count < 2 { return nil }
        // A currency on its own: "usd", "btc to rub", "курс евро" — one of it.
        if tokens.count == 1, case .unit(let u) = tokens[0] {
            guard u.kind == .currency, ratePhrase || right != nil || bareRateWords.contains(left) else { return nil }
            tokens = [.number(1), .unit(u)]
            left = "1 " + u.short
        }

        // Rates not loaded yet (first launch, offline): say so instead of failing silently.
        let codes = (tokens.compactMap { t -> CalcUnit? in if case .unit(let u) = t { return u }; return nil } + [target].compactMap { $0 })
            .filter { $0.kind == .currency }.map(\.short)
        if let missing = codes.first(where: { Currency.shared.rate($0) == nil }) {
            Currency.shared.refreshIfNeeded()
            let unit = Converter.unit(named: missing.lowercased())
            return CalcResult(input: describe(tokens), inputLabel: unit?.name ?? missing,
                              output: "…", outputLabel: Currency.shared.status(for: codes), copyValue: "")
        }

        guard let q = MathParser.quantity(tokens), q.number.isFinite else { return legacy(s) }
        guard let from = q.unit else {
            // "1 eth / 1 btc" — a plain ratio.
            guard right == nil else { return nil }
            return CalcResult(input: describe(tokens), inputLabel: "Выражение", output: Calculator.format(q.number, maxFraction: 8),
                              outputLabel: "Отношение" + (codes.isEmpty ? "" : " · " + Currency.shared.status(for: codes)),
                              copyValue: Calculator.plain(q.number))
        }
        let single = tokens.count == 2
        let currencies = Set(codes)
        let to: CalcUnit
        if let target {
            guard target.kind == from.kind, !(single && target == from) else { return nil }
            to = target
        } else if from.kind == .currency {
            // Fiat goes to the local currency (roubles go to dollars); crypto to dollars, with the local sum alongside.
            let local = Currency.localUnit ?? Currency.usd
            if Currency.shared.isCrypto(from.short), !Currency.stablecoins.contains(from.short) {
                to = Currency.usd
            } else if !single, currencies.count == 1 {
                // "200 usd - 15%" is a sum in dollars; the local amount goes alongside.
                to = from
            } else {
                to = single && from == local ? Currency.usd : local
            }
        } else {
            // "2 km + 300 m" — in the first unit; a lone "5 km" isn't worth a card.
            guard !single else { return nil }
            to = from
        }
        guard let result = convertValue(q.number, from: from, to: to) else { return nil }

        let money = to.kind == .currency
        let digits = money ? Calculator.moneyDigits(result) : 6
        var label = to.name
        if money {
            if target == nil, to != Currency.localUnit, Currency.shared.isCrypto(from.short) || (!single && currencies.count == 1),
               let local = Currency.localUnit, let inLocal = convertValue(result, from: to, to: local) {
                label = "≈ " + Calculator.format(inLocal, maxFraction: 0) + " " + local.short
            }
            label += " · " + Currency.shared.status(for: codes)
        }
        return CalcResult(input: single ? "\(Calculator.format(q.number)) \(from.short)" : describe(tokens),
                          inputLabel: single ? from.name : "Выражение",
                          output: "\(Calculator.format(result, maxFraction: digits)) \(to.short)",
                          outputLabel: label,
                          copyValue: Calculator.plain(Double(String(format: "%.\(digits)f", result)) ?? result))
    }

    /// The expression as it'll read in the card: "(20 USD + 20 EUR)".
    private static func describe(_ tokens: [MathParser.Token]) -> String {
        var parts: [String] = []
        var i = 0
        while i < tokens.count {
            switch tokens[i] {
            case .number(let n): parts.append(Calculator.format(n))
            case .unit(let u):
                // "$20" reads as "20 USD".
                let leading = i == 0 || { if case .op = tokens[i - 1] { return true }; return tokens[i - 1] == .lparen }()
                if leading, i + 1 < tokens.count, case .number(let n) = tokens[i + 1] {
                    parts.append(Calculator.format(n) + " " + u.short); i += 1
                } else if !parts.isEmpty, tokens[i - 1] != .rparen {
                    parts[parts.count - 1] += " " + u.short
                } else {
                    parts.append(u.short)
                }
            case .op(let o):
                parts.append(["+": "+", "-": "−", "*": "×", "/": "÷", "^": "^"][o] ?? String(o))
            case .lparen: parts.append("(")
            case .rparen: parts.append(")")
            case .percent: if !parts.isEmpty { parts[parts.count - 1] += "%" }
            case .factorial: if !parts.isEmpty { parts[parts.count - 1] += "!" }
            case .ident(let name): parts.append(name)
            }
            i += 1
        }
        return parts.joined(separator: " ").replacingOccurrences(of: "( ", with: "(").replacingOccurrences(of: " )", with: ")")
    }

    static func convertValue(_ value: Double, from: CalcUnit, to: CalcUnit) -> Double? {
        guard from.kind == to.kind else { return nil }
        switch from.kind {
        case .temperature: return convertTemperature(value, from.short, to.short)
        case .currency: return from == to ? value : Currency.shared.convert(value, from: from.short, to: to.short)
        default: return value * from.factor / to.factor
        }
    }

    /// Exact alias, any currency code the rate providers know ("pepe", "nzd"), or a word form of an alias:
    /// "фунты" → "фунт", "рублях" → "руб".
    static func unit(named name: String, exactOnly: Bool = false) -> CalcUnit? {
        if let u = byAlias[name] { return u }
        if exactOnly { return nil }
        if (3...6).contains(name.count), name.allSatisfy({ $0.isASCII && $0.isLetter }), let u = Currency.dynamicUnit(name) { return u }
        for alias in aliasesByLength where alias.count >= 3 && name.hasPrefix(alias) && name.count - alias.count <= 3 {
            return byAlias[alias]
        }
        return nil
    }

    /// The old single-amount path, for aliases the tokenizer can't read ("fl oz", "кв.м", "мор. миль").
    private static func legacy(_ s: String) -> CalcResult? {
        let (left, right) = split(s)
        guard let right, let (value, from) = splitAmount(left), let to = unit(named: right),
              to.kind == from.kind, to != from, from.kind != .currency,
              let result = convertValue(value, from: from, to: to) else { return nil }
        return CalcResult(input: "\(Calculator.format(value)) \(from.short)", inputLabel: from.name,
                          output: "\(Calculator.format(result, maxFraction: 6)) \(to.short)", outputLabel: to.name,
                          copyValue: Calculator.plain(Double(String(format: "%.6f", result)) ?? result))
    }

    /// "2*5 km" → (10, km). The unit is the longest alias the text ends with.
    private static func splitAmount(_ text: String) -> (Double, CalcUnit)? {
        for alias in aliasesByLength where text.hasSuffix(alias) {
            let number = String(text.dropLast(alias.count)).trimmingCharacters(in: .whitespaces)
            guard !number.isEmpty else { continue }
            // A one-letter alias glued to a word ("sin" ending with "n") is not a unit.
            if let last = number.last, last.isLetter, alias.first?.isLetter == true { continue }
            guard let tokens = MathParser.tokenize(number), let value = MathParser.evaluate(tokens),
                  value.isFinite, let unit = byAlias[alias] else { continue }
            return (value, unit)
        }
        return nil
    }

    private static func convertTemperature(_ v: Double, _ from: String, _ to: String) -> Double {
        let kelvin: Double
        switch from {
        case "°C": kelvin = v + 273.15
        case "°F": kelvin = (v - 32) * 5 / 9 + 273.15
        default: kelvin = v
        }
        switch to {
        case "°C": return kelvin - 273.15
        case "°F": return (kelvin - 273.15) * 9 / 5 + 32
        default: return kelvin
        }
    }

    fileprivate static func currencyUnit(code: String, name: String, aliases: [String]) -> CalcUnit {
        CalcUnit(kind: .currency, short: code, name: name, factor: 1, aliases: [code.lowercased()] + aliases)
    }
}

/// Exchange rates: fiat from open.er-api.com (refreshed every 12 hours), crypto from Coinbase's public rates
/// (every 10 minutes, CoinGecko as a fallback). Free, no keys; the requests carry nothing about the user.
final class Currency {
    static let shared = Currency()
    static let ratesUpdated = Notification.Name("LauncherRatesUpdated")

    private struct Cache: Codable {
        var rates: [String: Double]   // units per 1 USD
        var updated: Date             // when the provider published these rates
        var fetched: Date
    }

    private var cache: Cache?
    private var crypto: Cache?
    private var loading = false
    private var loadingCrypto = false

    private init() {
        cache = Storage.load(Cache.self, from: "rates.json")
        crypto = Storage.load(Cache.self, from: "crypto-rates.json")
    }

    fileprivate static let fiatUnits: [CalcUnit] = [
        Converter.currencyUnit(code: "USD", name: "Доллар США", aliases: ["$", "доллар", "доллара", "долларов", "бакс", "баксов", "dollar", "dollars"]),
        Converter.currencyUnit(code: "EUR", name: "Евро", aliases: ["€", "евро", "euro", "euros"]),
        Converter.currencyUnit(code: "RUB", name: "Российский рубль", aliases: ["₽", "руб", "рубль", "рубля", "рублей", "р"]),
        Converter.currencyUnit(code: "GBP", name: "Фунт стерлингов", aliases: ["£"]),
        Converter.currencyUnit(code: "CNY", name: "Китайский юань", aliases: ["юань", "юаня", "юаней"]),
        Converter.currencyUnit(code: "JPY", name: "Японская иена", aliases: ["иена", "иен", "йена", "yen"]),
        Converter.currencyUnit(code: "KZT", name: "Казахстанский тенге", aliases: ["₸", "тенге"]),
        Converter.currencyUnit(code: "UAH", name: "Украинская гривна", aliases: ["₴", "гривна", "гривны", "гривен"]),
        Converter.currencyUnit(code: "BYN", name: "Белорусский рубль", aliases: []),
        Converter.currencyUnit(code: "TRY", name: "Турецкая лира", aliases: ["₺", "лира", "лиры", "лир"]),
        Converter.currencyUnit(code: "GEL", name: "Грузинский лари", aliases: ["₾", "лари"]),
        Converter.currencyUnit(code: "AMD", name: "Армянский драм", aliases: ["драм", "драмов"]),
        Converter.currencyUnit(code: "AZN", name: "Азербайджанский манат", aliases: ["манат"]),
        Converter.currencyUnit(code: "UZS", name: "Узбекский сум", aliases: ["сум", "сумов"]),
        Converter.currencyUnit(code: "KGS", name: "Киргизский сом", aliases: ["сом", "сомов"]),
        Converter.currencyUnit(code: "CHF", name: "Швейцарский франк", aliases: ["франк", "франков"]),
        Converter.currencyUnit(code: "AED", name: "Дирхам ОАЭ", aliases: ["дирхам", "дирхамов"]),
        Converter.currencyUnit(code: "THB", name: "Тайский бат", aliases: ["฿", "бат", "батов"]),
        Converter.currencyUnit(code: "INR", name: "Индийская рупия", aliases: ["₹", "рупия", "рупий"]),
        Converter.currencyUnit(code: "KRW", name: "Южнокорейская вона", aliases: ["₩"]),
        Converter.currencyUnit(code: "ILS", name: "Израильский шекель", aliases: ["₪", "шекель", "шекелей"]),
        Converter.currencyUnit(code: "PLN", name: "Польский злотый", aliases: ["злотый", "злотых"]),
        Converter.currencyUnit(code: "CZK", name: "Чешская крона", aliases: []),
        Converter.currencyUnit(code: "CAD", name: "Канадский доллар", aliases: []),
        Converter.currencyUnit(code: "AUD", name: "Австралийский доллар", aliases: []),
        Converter.currencyUnit(code: "SEK", name: "Шведская крона", aliases: []),
        Converter.currencyUnit(code: "NOK", name: "Норвежская крона", aliases: []),
        Converter.currencyUnit(code: "RSD", name: "Сербский динар", aliases: ["динар", "динаров"]),
        Converter.currencyUnit(code: "VND", name: "Вьетнамский донг", aliases: ["донг", "донгов"]),
        Converter.currencyUnit(code: "IDR", name: "Индонезийская рупия", aliases: []),
        Converter.currencyUnit(code: "HKD", name: "Гонконгский доллар", aliases: []),
        Converter.currencyUnit(code: "SGD", name: "Сингапурский доллар", aliases: []),
        Converter.currencyUnit(code: "MXN", name: "Мексиканское песо", aliases: []),
        Converter.currencyUnit(code: "BRL", name: "Бразильский реал", aliases: []),
    ]

    fileprivate static let cryptoUnits: [CalcUnit] = [
        Converter.currencyUnit(code: "BTC", name: "Bitcoin", aliases: ["₿", "bitcoin", "биткоин", "биткоина", "биткоинов", "биткойн", "биток", "битка", "битков"]),
        Converter.currencyUnit(code: "SAT", name: "Сатоши", aliases: ["sats", "satoshi", "сатоши", "сат"]),
        Converter.currencyUnit(code: "ETH", name: "Ethereum", aliases: ["ether", "ethereum", "эфир", "эфира", "эфириум", "эфириума"]),
        Converter.currencyUnit(code: "USDT", name: "Tether", aliases: ["tether", "тезер"]),
        Converter.currencyUnit(code: "USDC", name: "USD Coin", aliases: []),
        Converter.currencyUnit(code: "TON", name: "Toncoin", aliases: ["toncoin", "тон", "тонкоин"]),
        Converter.currencyUnit(code: "SOL", name: "Solana", aliases: ["solana", "солана", "соланы"]),
        Converter.currencyUnit(code: "BNB", name: "BNB", aliases: []),
        Converter.currencyUnit(code: "XRP", name: "XRP", aliases: ["ripple", "рипл"]),
        Converter.currencyUnit(code: "DOGE", name: "Dogecoin", aliases: ["dogecoin", "доги", "догикоин"]),
        Converter.currencyUnit(code: "TRX", name: "TRON", aliases: ["tron", "трон"]),
        Converter.currencyUnit(code: "LTC", name: "Litecoin", aliases: ["litecoin", "лайткоин"]),
        Converter.currencyUnit(code: "ADA", name: "Cardano", aliases: ["cardano", "кардано"]),
        Converter.currencyUnit(code: "XMR", name: "Monero", aliases: ["monero", "монеро"]),
        Converter.currencyUnit(code: "DOT", name: "Polkadot", aliases: ["polkadot"]),
        Converter.currencyUnit(code: "AVAX", name: "Avalanche", aliases: ["avalanche"]),
        Converter.currencyUnit(code: "LINK", name: "Chainlink", aliases: ["chainlink"]),
        Converter.currencyUnit(code: "SHIB", name: "Shiba Inu", aliases: []),
        Converter.currencyUnit(code: "POL", name: "Polygon", aliases: ["matic", "polygon"]),
    ]

    fileprivate static var units: [CalcUnit] { fiatUnits + cryptoUnits }
    fileprivate static let stablecoins: Set<String> = ["USDT", "USDC", "DAI"]
    private static let cryptoCodes = Set(cryptoUnits.map(\.short))

    fileprivate static var localUnit: CalcUnit? {
        let code = Locale.current.currency?.identifier ?? "RUB"
        return fiatUnits.first { $0.short == code } ?? fiatUnits.first { $0.short == "RUB" }
    }

    /// "100 rub" with no target (and roubles being local) goes to dollars instead.
    fileprivate static var usd: CalcUnit { fiatUnits[0] }

    /// A currency we have no alias for but a provider has a rate for: "nzd", "pepe".
    fileprivate static func dynamicUnit(_ name: String) -> CalcUnit? {
        let code = name.uppercased()
        guard shared.rate(code) != nil else { return nil }
        let title = Locale(identifier: "ru_RU").localizedString(forCurrencyCode: code) ?? code
        return CalcUnit(kind: .currency, short: code, name: title.capitalizedFirst, factor: 1, aliases: [])
    }

    func isCrypto(_ code: String) -> Bool {
        Self.cryptoCodes.contains(code) || (cache?.rates[code] == nil && crypto?.rates[code] != nil)
    }

    /// Units of `code` per 1 USD.
    func rate(_ code: String) -> Double? {
        if code == "SAT" { return rate("BTC").map { $0 * 1e8 } }
        if !Self.cryptoCodes.contains(code), let r = cache?.rates[code] { return r }
        return crypto?.rates[code] ?? cache?.rates[code]
    }

    func convert(_ value: Double, from: String, to: String) -> Double? {
        guard let a = rate(from), let b = rate(to), a > 0 else { return nil }
        return value / a * b
    }

    func status(for codes: [String]) -> String {
        let f = DateFormatter()
        if codes.contains(where: isCrypto) {
            guard let crypto else { return loadingCrypto ? "загружаю курсы…" : "нет курсов (офлайн?)" }
            f.dateFormat = Calendar.current.isDateInToday(crypto.updated) ? "HH:mm" : "d MMM HH:mm"
            return "курс на \(f.string(from: crypto.updated))"
        }
        guard let cache else { return loading ? "загружаю курсы…" : "нет курсов (офлайн?)" }
        f.dateFormat = "d MMM HH:mm"
        return "курс на \(f.string(from: cache.updated))"
    }

    func refreshIfNeeded() {
        refreshFiat()
        refreshCrypto()
    }

    private func refreshFiat() {
        if let cache, Date().timeIntervalSince(cache.fetched) < 12 * 3600 { return }
        guard !loading else { return }
        loading = true
        URLSession.shared.dataTask(with: URL(string: "https://open.er-api.com/v6/latest/USD")!) { [weak self] data, _, _ in
            struct Response: Decodable {
                let rates: [String: Double]
                let time_last_update_unix: TimeInterval?
            }
            let response = data.flatMap { try? JSONDecoder().decode(Response.self, from: $0) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.loading = false
                guard let response else { return }
                let updated = response.time_last_update_unix.map { Date(timeIntervalSince1970: $0) } ?? Date()
                let cache = Cache(rates: response.rates, updated: updated, fetched: Date())
                self.cache = cache
                Storage.save(cache, to: "rates.json")
                NotificationCenter.default.post(name: Currency.ratesUpdated, object: nil)
            }
        }.resume()
    }

    private func refreshCrypto() {
        if let crypto, Date().timeIntervalSince(crypto.fetched) < 600 { return }
        guard !loadingCrypto else { return }
        loadingCrypto = true
        Self.fetchCoinbase { [weak self] rates in
            if let rates { self?.storeCrypto(rates); return }
            Self.fetchCoinGecko { rates in self?.storeCrypto(rates) }
        }
    }

    private func storeCrypto(_ rates: [String: Double]?) {
        DispatchQueue.main.async {
            self.loadingCrypto = false
            guard let rates, !rates.isEmpty else { return }
            let cache = Cache(rates: rates, updated: Date(), fetched: Date())
            self.crypto = cache
            Storage.save(cache, to: "crypto-rates.json")
            NotificationCenter.default.post(name: Currency.ratesUpdated, object: nil)
        }
    }

    /// Every asset Coinbase lists, as units per 1 USD.
    private static func fetchCoinbase(_ done: @escaping ([String: Double]?) -> Void) {
        let url = URL(string: "https://api.coinbase.com/v2/exchange-rates?currency=USD")!
        URLSession.shared.dataTask(with: url) { data, _, _ in
            struct Response: Decodable {
                struct Payload: Decodable { let rates: [String: String] }
                let data: Payload
            }
            guard let data, let response = try? JSONDecoder().decode(Response.self, from: data) else { done(nil); return }
            let rates = response.data.rates.compactMapValues { Double($0) }.filter { $0.value > 0 }
            done(rates.isEmpty ? nil : rates)
        }.resume()
    }

    private static let geckoIDs: [String: String] = [
        "bitcoin": "BTC", "ethereum": "ETH", "tether": "USDT", "usd-coin": "USDC", "the-open-network": "TON",
        "solana": "SOL", "binancecoin": "BNB", "ripple": "XRP", "dogecoin": "DOGE", "tron": "TRX",
        "litecoin": "LTC", "cardano": "ADA", "monero": "XMR", "polkadot": "DOT", "avalanche-2": "AVAX",
        "chainlink": "LINK", "shiba-inu": "SHIB", "polygon-ecosystem-token": "POL",
    ]

    private static func fetchCoinGecko(_ done: @escaping ([String: Double]?) -> Void) {
        let ids = geckoIDs.keys.sorted().joined(separator: ",")
        let url = URL(string: "https://api.coingecko.com/api/v3/simple/price?ids=\(ids)&vs_currencies=usd")!
        URLSession.shared.dataTask(with: url) { data, _, _ in
            guard let data, let json = try? JSONDecoder().decode([String: [String: Double]].self, from: data) else { done(nil); return }
            var rates: [String: Double] = [:]
            for (id, prices) in json { if let code = geckoIDs[id], let usd = prices["usd"], usd > 0 { rates[code] = 1 / usd } }
            done(rates.isEmpty ? nil : rates)
        }.resume()
    }
}
