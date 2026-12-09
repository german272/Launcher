import Foundation

/// Calculator cards beyond arithmetic: world clock, date maths, Unix time, number bases and colours.
/// Input is already lowercased by `Calculator.clean`.
enum Extras {
    static func evaluate(_ s: String) -> CalcResult? {
        color(s) ?? unixTime(s) ?? base(s) ?? WorldClock.evaluate(s) ?? DateMath.evaluate(s)
    }

    // MARK: Colours

    /// "#ff8800" → rgb/hsl, "rgb(255, 136, 0)" → hex. With a swatch.
    static func color(_ s: String) -> CalcResult? {
        if let m = match(#"^#([0-9a-f]{3}|[0-9a-f]{6})$"#, s), var hex = m[1] {
            if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard let v = Int(hex, radix: 16) else { return nil }
            let r = (v >> 16) & 255, g = (v >> 8) & 255, b = v & 255
            let rgb = "rgb(\(r), \(g), \(b))"
            return CalcResult(input: "#" + hex.uppercased(), inputLabel: "HEX", output: rgb, outputLabel: hsl(r, g, b),
                              copyValue: rgb, swatch: [Double(r) / 255, Double(g) / 255, Double(b) / 255])
        }
        if let m = match(#"^rgba?\(\s*(\d{1,3})\s*[, ]\s*(\d{1,3})\s*[, ]\s*(\d{1,3})\s*(?:[,/][^)]*)?\)?$"#, s),
           let r = Int(m[1] ?? ""), let g = Int(m[2] ?? ""), let b = Int(m[3] ?? ""), r < 256, g < 256, b < 256 {
            let hex = String(format: "#%02X%02X%02X", r, g, b)
            return CalcResult(input: "rgb(\(r), \(g), \(b))", inputLabel: "RGB", output: hex, outputLabel: hsl(r, g, b),
                              copyValue: hex, swatch: [Double(r) / 255, Double(g) / 255, Double(b) / 255])
        }
        return nil
    }

    private static func hsl(_ r: Int, _ g: Int, _ b: Int) -> String {
        let rf = Double(r) / 255, gf = Double(g) / 255, bf = Double(b) / 255
        let mx = max(rf, gf, bf), mn = min(rf, gf, bf), l = (mx + mn) / 2, d = mx - mn
        var h = 0.0, sat = 0.0
        if d > 0 {
            sat = d / (1 - abs(2 * l - 1))
            switch mx {
            case rf: h = 60 * ((gf - bf) / d).truncatingRemainder(dividingBy: 6)
            case gf: h = 60 * ((bf - rf) / d + 2)
            default: h = 60 * ((rf - gf) / d + 4)
            }
            if h < 0 { h += 360 }
        }
        return "hsl(\(Int(h.rounded()))°, \(Int((sat * 100).rounded()))%, \(Int((l * 100).rounded()))%)"
    }

    // MARK: Unix time

    /// "1765100000" (or milliseconds) → the date; "unix" / "timestamp" → now as a Unix timestamp.
    static func unixTime(_ s: String) -> CalcResult? {
        if ["unix", "timestamp", "unix time", "юникс", "unixtime", "epoch"].contains(s) {
            let now = Int(Date().timeIntervalSince1970)
            return CalcResult(input: dateTime(Date()), inputLabel: "Сейчас", output: String(now),
                              outputLabel: "Unix-время, секунды", copyValue: String(now))
        }
        guard s.allSatisfy(\.isNumber), s.count == 10 || s.count == 13, let n = Double(s) else { return nil }
        let seconds = s.count == 13 ? n / 1000 : n
        guard (946_684_800...4_102_444_800).contains(seconds) else { return nil }   // 2000…2100: not a phone number
        let date = Date(timeIntervalSince1970: seconds)
        let iso = ISO8601DateFormatter().string(from: date)
        return CalcResult(input: s, inputLabel: s.count == 13 ? "Unix-время, мс" : "Unix-время",
                          output: dateTime(date), outputLabel: relative(date) + " · " + iso, copyValue: iso)
    }

    // MARK: Number bases

    private static let bases: [(prefix: String, radix: Int, label: String, mark: String)] = [
        ("hex", 16, "Шестнадцатеричное", "0x"), ("шестнадцатеричн", 16, "Шестнадцатеричное", "0x"),
        ("bin", 2, "Двоичное", "0b"), ("двоичн", 2, "Двоичное", "0b"),
        ("oct", 8, "Восьмеричное", "0o"), ("восьмеричн", 8, "Восьмеричное", "0o"),
        ("dec", 10, "Десятичное", ""), ("десятичн", 10, "Десятичное", ""),
    ]

    /// "255 in hex", "0xff to bin", "1010 в десятичную" (from binary only when written as 0b…).
    static func base(_ s: String) -> CalcResult? {
        let (left, right) = Converter.split(s)
        guard let right, let target = bases.first(where: { right.hasPrefix($0.prefix) }),
              let tokens = MathParser.tokenize(left), let value = MathParser.evaluate(tokens),
              value == value.rounded(), abs(value) < 9e15 else { return nil }
        let n = Int(value)
        let digits = String(abs(n), radix: target.radix).uppercased()
        let output = (n < 0 ? "-" : "") + target.mark + digits
        return CalcResult(input: left, inputLabel: left.hasPrefix("0x") ? "Шестнадцатеричное" : left.hasPrefix("0b") ? "Двоичное" : "Десятичное",
                          output: output, outputLabel: target.label, copyValue: output)
    }

    // MARK: Helpers

    static func match(_ pattern: String, _ s: String) -> [String?]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } }
    }

    static func dateTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMM yyyy, HH:mm"
        return f.string(from: date)
    }

    static func relative(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "ru_RU")
        return f.localizedString(for: date, relativeTo: Date())
    }

    /// 1 день, 2 дня, 5 дней.
    static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let a = abs(n) % 100, b = a % 10
        let word = (11...14).contains(a) ? many : b == 1 ? one : (2...4).contains(b) ? few : many
        return "\(n) \(word)"
    }
}

// MARK: - World clock

/// "время в токио", "time in london", "tokyo time", "15:00 msk to pst", "10am в нью-йорке", "18:30 pst".
enum WorldClock {
    private struct Place {
        let zone: TimeZone
        let name: String
    }

    /// Russian stems (matched with up to two letters of ending: "лондоне", "москве") and English names.
    private static let places: [String: (String, String)] = [
        "москв": ("Europe/Moscow", "Москва"), "moscow": ("Europe/Moscow", "Москва"), "мск": ("Europe/Moscow", "Москва"), "msk": ("Europe/Moscow", "Москва"),
        "питер": ("Europe/Moscow", "Санкт-Петербург"), "санкт-петербург": ("Europe/Moscow", "Санкт-Петербург"), "спб": ("Europe/Moscow", "Санкт-Петербург"),
        "калининград": ("Europe/Kaliningrad", "Калининград"), "самар": ("Europe/Samara", "Самара"),
        "екатеринбург": ("Asia/Yekaterinburg", "Екатеринбург"), "екб": ("Asia/Yekaterinburg", "Екатеринбург"),
        "омск": ("Asia/Omsk", "Омск"), "новосибирск": ("Asia/Novosibirsk", "Новосибирск"), "красноярск": ("Asia/Krasnoyarsk", "Красноярск"),
        "иркутск": ("Asia/Irkutsk", "Иркутск"), "якутск": ("Asia/Yakutsk", "Якутск"), "хабаровск": ("Asia/Vladivostok", "Хабаровск"),
        "владивосток": ("Asia/Vladivostok", "Владивосток"), "магадан": ("Asia/Magadan", "Магадан"), "камчатк": ("Asia/Kamchatka", "Камчатка"),
        "лондон": ("Europe/London", "Лондон"), "англи": ("Europe/London", "Лондон"), "великобритани": ("Europe/London", "Лондон"),
        "париж": ("Europe/Paris", "Париж"), "франци": ("Europe/Paris", "Париж"), "берлин": ("Europe/Berlin", "Берлин"), "германи": ("Europe/Berlin", "Берлин"),
        "мадрид": ("Europe/Madrid", "Мадрид"), "барселон": ("Europe/Madrid", "Барселона"), "испани": ("Europe/Madrid", "Мадрид"),
        "рим": ("Europe/Rome", "Рим"), "милан": ("Europe/Rome", "Милан"), "итали": ("Europe/Rome", "Рим"),
        "амстердам": ("Europe/Amsterdam", "Амстердам"), "прага": ("Europe/Prague", "Прага"), "праге": ("Europe/Prague", "Прага"), "чехи": ("Europe/Prague", "Прага"),
        "варшав": ("Europe/Warsaw", "Варшава"), "польш": ("Europe/Warsaw", "Варшава"), "вена": ("Europe/Vienna", "Вена"), "вене": ("Europe/Vienna", "Вена"),
        "лиссабон": ("Europe/Lisbon", "Лиссабон"), "португали": ("Europe/Lisbon", "Лиссабон"), "хельсинки": ("Europe/Helsinki", "Хельсинки"), "финлянди": ("Europe/Helsinki", "Хельсинки"),
        "рига": ("Europe/Riga", "Рига"), "риге": ("Europe/Riga", "Рига"), "таллин": ("Europe/Tallinn", "Таллин"), "вильнюс": ("Europe/Vilnius", "Вильнюс"),
        "белград": ("Europe/Belgrade", "Белград"), "серби": ("Europe/Belgrade", "Белград"), "черногори": ("Europe/Podgorica", "Черногория"), "будва": ("Europe/Podgorica", "Будва"),
        "минск": ("Europe/Minsk", "Минск"), "беларус": ("Europe/Minsk", "Минск"), "киев": ("Europe/Kyiv", "Киев"), "кипр": ("Asia/Nicosia", "Кипр"), "лимасол": ("Asia/Nicosia", "Лимасол"),
        "стамбул": ("Europe/Istanbul", "Стамбул"), "турци": ("Europe/Istanbul", "Стамбул"), "анталь": ("Europe/Istanbul", "Анталья"),
        "тбилиси": ("Asia/Tbilisi", "Тбилиси"), "грузи": ("Asia/Tbilisi", "Тбилиси"), "батуми": ("Asia/Tbilisi", "Батуми"),
        "ереван": ("Asia/Yerevan", "Ереван"), "армени": ("Asia/Yerevan", "Ереван"), "баку": ("Asia/Baku", "Баку"), "азербайджан": ("Asia/Baku", "Баку"),
        "алмат": ("Asia/Almaty", "Алматы"), "астан": ("Asia/Almaty", "Астана"), "казахстан": ("Asia/Almaty", "Алматы"),
        "ташкент": ("Asia/Tashkent", "Ташкент"), "узбекистан": ("Asia/Tashkent", "Ташкент"), "бишкек": ("Asia/Bishkek", "Бишкек"), "киргизи": ("Asia/Bishkek", "Бишкек"),
        "дубай": ("Asia/Dubai", "Дубай"), "дубае": ("Asia/Dubai", "Дубай"), "оаэ": ("Asia/Dubai", "Дубай"), "тель-авив": ("Asia/Jerusalem", "Тель-Авив"), "израил": ("Asia/Jerusalem", "Тель-Авив"),
        "дели": ("Asia/Kolkata", "Дели"), "мумба": ("Asia/Kolkata", "Мумбаи"), "инди": ("Asia/Kolkata", "Индия"), "гоа": ("Asia/Kolkata", "Гоа"),
        "бангкок": ("Asia/Bangkok", "Бангкок"), "таиланд": ("Asia/Bangkok", "Бангкок"), "тайланд": ("Asia/Bangkok", "Бангкок"), "пхукет": ("Asia/Bangkok", "Пхукет"),
        "вьетнам": ("Asia/Ho_Chi_Minh", "Вьетнам"), "нячанг": ("Asia/Ho_Chi_Minh", "Нячанг"), "бали": ("Asia/Makassar", "Бали"),
        "сингапур": ("Asia/Singapore", "Сингапур"), "гонконг": ("Asia/Hong_Kong", "Гонконг"), "пекин": ("Asia/Shanghai", "Пекин"), "шанха": ("Asia/Shanghai", "Шанхай"), "кита": ("Asia/Shanghai", "Китай"),
        "токио": ("Asia/Tokyo", "Токио"), "япони": ("Asia/Tokyo", "Токио"), "сеул": ("Asia/Seoul", "Сеул"), "коре": ("Asia/Seoul", "Сеул"),
        "сидне": ("Australia/Sydney", "Сидней"), "мельбурн": ("Australia/Melbourne", "Мельбурн"), "австрали": ("Australia/Sydney", "Сидней"),
        "нью-йорк": ("America/New_York", "Нью-Йорк"), "нью йорк": ("America/New_York", "Нью-Йорк"), "ny": ("America/New_York", "Нью-Йорк"), "nyc": ("America/New_York", "Нью-Йорк"),
        "сша": ("America/New_York", "Нью-Йорк"), "майами": ("America/New_York", "Майами"), "вашингтон": ("America/New_York", "Вашингтон"), "бостон": ("America/New_York", "Бостон"),
        "чикаго": ("America/Chicago", "Чикаго"), "денвер": ("America/Denver", "Денвер"), "лос-анджелес": ("America/Los_Angeles", "Лос-Анджелес"), "la": ("America/Los_Angeles", "Лос-Анджелес"),
        "сан-франциско": ("America/Los_Angeles", "Сан-Франциско"), "sf": ("America/Los_Angeles", "Сан-Франциско"), "san francisco": ("America/Los_Angeles", "Сан-Франциско"),
        "сиэтл": ("America/Los_Angeles", "Сиэтл"), "калифорни": ("America/Los_Angeles", "Калифорния"), "торонто": ("America/Toronto", "Торонто"), "ванкувер": ("America/Vancouver", "Ванкувер"),
        "мехико": ("America/Mexico_City", "Мехико"), "мексик": ("America/Mexico_City", "Мехико"), "сан-паулу": ("America/Sao_Paulo", "Сан-Паулу"), "буэнос-айрес": ("America/Argentina/Buenos_Aires", "Буэнос-Айрес"),
        "utc": ("UTC", "UTC"), "gmt": ("GMT", "GMT"), "pst": ("America/Los_Angeles", "Тихоокеанское (PT)"), "pdt": ("America/Los_Angeles", "Тихоокеанское (PT)"),
        "pt": ("America/Los_Angeles", "Тихоокеанское (PT)"), "est": ("America/New_York", "Восточное (ET)"), "edt": ("America/New_York", "Восточное (ET)"), "et": ("America/New_York", "Восточное (ET)"),
        "cst": ("America/Chicago", "Центральное (CT)"), "cdt": ("America/Chicago", "Центральное (CT)"), "mst": ("America/Denver", "Горное (MT)"),
        "cet": ("Europe/Berlin", "Центральная Европа"), "cest": ("Europe/Berlin", "Центральная Европа"), "eet": ("Europe/Helsinki", "Восточная Европа"),
        "bst": ("Europe/London", "Лондон"), "ist": ("Asia/Kolkata", "Индия"), "jst": ("Asia/Tokyo", "Токио"), "kst": ("Asia/Seoul", "Сеул"),
        "aest": ("Australia/Sydney", "Сидней"), "sgt": ("Asia/Singapore", "Сингапур"), "hkt": ("Asia/Hong_Kong", "Гонконг"), "gst": ("Asia/Dubai", "Дубай"),
    ]

    private static func place(_ raw: String) -> Place? {
        let name = raw.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "?"))
        guard !name.isEmpty else { return nil }
        func make(_ entry: (String, String)) -> Place? { TimeZone(identifier: entry.0).map { Place(zone: $0, name: entry.1) } }
        if let e = places[name] { return make(e) }
        // "utc+3", "gmt-5"
        if let m = Extras.match(#"^(?:utc|gmt)\s*([+-])\s*(\d{1,2})(?::?(\d{2}))?$"#, name), let h = Int(m[2] ?? "") {
            let minutes = Int(m[3] ?? "") ?? 0
            let sign = m[1] == "-" ? -1 : 1
            if let zone = TimeZone(secondsFromGMT: sign * (h * 3600 + minutes * 60)) { return Place(zone: zone, name: name.uppercased()) }
        }
        for (stem, e) in places where stem.count >= 4 && name.hasPrefix(stem) && name.count - stem.count <= 2 { return make(e) }
        // Any city with its own zone: "tokyo", "new york", "kathmandu".
        let wanted = name.replacingOccurrences(of: " ", with: "_")
        if let id = TimeZone.knownTimeZoneIdentifiers.first(where: { $0.split(separator: "/").last?.lowercased() == wanted }),
           let zone = TimeZone(identifier: id) {
            return Place(zone: zone, name: String(id.split(separator: "/").last ?? "").replacingOccurrences(of: "_", with: " "))
        }
        return nil
    }

    static func evaluate(_ s: String) -> CalcResult? {
        // Current time somewhere.
        if let m = Extras.match(#"^(?:time|время|сколько времени|который час|current time|время сейчас)\s+(?:in|в|во)\s+(.+)$"#, s)
            ?? Extras.match(#"^(?:время|time)\s+(.+)$"#, s) ?? Extras.match(#"^(.+?)\s+(?:time|время)$"#, s),
           let dst = place(m[1] ?? "") {
            return card(Date(), from: .current, fromName: "У вас", to: dst, nowCard: true)
        }
        // A time of day from one zone in another: "15:00 msk to pst", "10am в токио", "18:30 pst".
        let time = #"(\d{1,2})(?:[:.](\d{2}))?\s*(am|pm)?"#
        if let m = Extras.match("^\(time)(?:\\s+(.+?))?\\s+(?:in|to|в|во|->|→)\\s+(.+)$", s),
           m[2] != nil || m[3] != nil, let dst = place(m[5] ?? "") {
            let src = m[4].map(place) ?? Place(zone: .current, name: "У вас")
            guard let src, let date = moment(m, in: src.zone) else { return nil }
            return card(date, from: src.zone, fromName: src.name, to: dst, nowCard: false)
        }
        if let m = Extras.match("^\(time)\\s+(.+)$", s), m[2] != nil || m[3] != nil, let src = place(m[4] ?? ""),
           let date = moment(m, in: src.zone) {
            return card(date, from: src.zone, fromName: src.name, to: Place(zone: .current, name: "У вас"), nowCard: false)
        }
        return nil
    }

    /// Today's date at the typed hour and minute, in `zone`.
    private static func moment(_ m: [String?], in zone: TimeZone) -> Date? {
        guard var hour = Int(m[1] ?? "") else { return nil }
        let minute = Int(m[2] ?? "") ?? 0
        if let ampm = m[3] {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (ampm == "pm" ? 12 : 0)
        }
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        var parts = cal.dateComponents([.year, .month, .day], from: Date())
        parts.hour = hour
        parts.minute = minute
        return cal.date(from: parts)
    }

    private static func card(_ date: Date, from: TimeZone, fromName: String, to: Place, nowCard: Bool) -> CalcResult {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "HH:mm"
        f.timeZone = from
        let input = f.string(from: date)
        f.timeZone = to.zone
        let output = f.string(from: date)
        let diff = to.zone.secondsFromGMT(for: date) - from.secondsFromGMT(for: date)
        var notes: [String] = [to.name]
        // "завтра" / "вчера" when the day changes.
        var a = Calendar(identifier: .gregorian), b = a
        a.timeZone = from
        b.timeZone = to.zone
        let dayA = a.ordinality(of: .day, in: .era, for: date) ?? 0, dayB = b.ordinality(of: .day, in: .era, for: date) ?? 0
        if dayB > dayA { notes.append("завтра") } else if dayB < dayA { notes.append("вчера") }
        if diff == 0 {
            notes.append("то же время")
        } else {
            let h = abs(diff) / 3600, m = abs(diff) % 3600 / 60
            notes.append((diff > 0 ? "+" : "−") + (m == 0 ? "\(h) ч" : "\(h):\(String(format: "%02d", m)) ч"))
        }
        let fromLabel = nowCard ? "Сейчас у вас" : fromName
        return CalcResult(input: input, inputLabel: fromLabel, output: output, outputLabel: notes.joined(separator: " · "),
                          copyValue: output)
    }
}

// MARK: - Dates

/// "сегодня + 45 дней", "через 3 недели", "in 10 days", "100 дней назад", "дней до нового года", "days until 31.12".
enum DateMath {
    private static func component(_ word: String) -> Calendar.Component? {
        let w = word.lowercased()
        if ["d", "day", "days", "дн", "день", "дня", "дней", "сутки", "суток"].contains(w) { return .day }
        if ["w", "wk", "week", "weeks", "нед", "неделя", "недели", "недель", "неделю"].contains(w) { return .weekOfYear }
        if ["mo", "month", "months", "мес", "месяц", "месяца", "месяцев"].contains(w) { return .month }
        if ["y", "yr", "year", "years", "год", "года", "лет"].contains(w) { return .year }
        if ["h", "hr", "hour", "hours", "ч", "час", "часа", "часов"].contains(w) { return .hour }
        return nil
    }

    static func evaluate(_ s: String) -> CalcResult? {
        let cal = Calendar.current
        var offset: (Int, Calendar.Component)?
        if let m = Extras.match(#"^(?:сегодня|today|now|сейчас)\s*([+-])\s*(\d+)\s*(\p{L}+)$"#, s),
           let n = Int(m[2] ?? ""), let c = component(m[3] ?? "") {
            offset = (m[1] == "-" ? -n : n, c)
        } else if let m = Extras.match(#"^(?:через|in)\s+(\d+)\s*(\p{L}+)$"#, s), let n = Int(m[1] ?? ""), let c = component(m[2] ?? "") {
            offset = (n, c)
        } else if let m = Extras.match(#"^(\d+)\s*(\p{L}+)\s+(?:назад|ago)$"#, s), let n = Int(m[1] ?? ""), let c = component(m[2] ?? "") {
            offset = (-n, c)
        }
        if let (n, c) = offset, abs(n) < 100_000, let date = cal.date(byAdding: c, value: n, to: Date()) {
            let output = c == .hour ? Extras.dateTime(date) : long(date)
            return CalcResult(input: n >= 0 ? "Через \(describe(n, c))" : "\(describe(-n, c)) назад", inputLabel: "Сегодня, " + short(Date()),
                              output: output, outputLabel: weekday(date), copyValue: output)
        }

        // Days until a date.
        guard let m = Extras.match(#"^(?:сколько\s+)?(?:дней|days)\s+(?:до|until|till|to)\s+(.+)$"#, s)
                ?? Extras.match(#"^(?:до|until)\s+(.+)$"#, s),
              let target = date(m[1] ?? "") else { return nil }
        let today = cal.startOfDay(for: Date())
        let days = cal.dateComponents([.day], from: today, to: cal.startOfDay(for: target)).day ?? 0
        let weeks = abs(days) >= 14 ? " · \(Extras.plural(abs(days) / 7, "неделя", "недели", "недель"))" + (abs(days) % 7 > 0 ? " \(Extras.plural(abs(days) % 7, "день", "дня", "дней"))" : "") : ""
        let output = days >= 0 ? Extras.plural(days, "день", "дня", "дней") : "прошло " + Extras.plural(-days, "день", "дня", "дней")
        return CalcResult(input: long(target), inputLabel: weekday(target), output: output,
                          outputLabel: (days == 0 ? "сегодня" : "с сегодняшнего дня") + weeks, copyValue: String(days))
    }

    private static func describe(_ n: Int, _ c: Calendar.Component) -> String {
        switch c {
        case .weekOfYear: Extras.plural(n, "неделю", "недели", "недель")
        case .month: Extras.plural(n, "месяц", "месяца", "месяцев")
        case .year: Extras.plural(n, "год", "года", "лет")
        case .hour: Extras.plural(n, "час", "часа", "часов")
        default: Extras.plural(n, "день", "дня", "дней")
        }
    }

    private static let months: [(String, Int)] = [
        ("январ", 1), ("феврал", 2), ("март", 3), ("апрел", 4), ("ма", 5), ("июн", 6), ("июл", 7), ("август", 8),
        ("сентябр", 9), ("октябр", 10), ("ноябр", 11), ("декабр", 12),
        ("jan", 1), ("feb", 2), ("mar", 3), ("apr", 4), ("may", 5), ("jun", 6), ("jul", 7), ("aug", 8),
        ("sep", 9), ("oct", 10), ("nov", 11), ("dec", 12),
    ]

    /// "нового года", "new year", "31.12", "31.12.2027", "2027-01-01", "8 марта", "march 8". The next one if the year is left out.
    private static func date(_ raw: String) -> Date? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        let cal = Calendar.current
        let now = Date()
        let year = cal.component(.year, from: now)
        var d: Int?, mo: Int?, y: Int?
        if ["нового года", "нг", "new year", "new year's", "новый год"].contains(s) {
            d = 1; mo = 1; y = year + 1
        } else if let m = Extras.match(#"^(\d{4})-(\d{1,2})-(\d{1,2})$"#, s) {
            y = Int(m[1] ?? ""); mo = Int(m[2] ?? ""); d = Int(m[3] ?? "")
        } else if let m = Extras.match(#"^(\d{1,2})[./](\d{1,2})(?:[./](\d{2,4}))?$"#, s) {
            d = Int(m[1] ?? ""); mo = Int(m[2] ?? ""); y = m[3].flatMap { Int($0) }.map { $0 < 100 ? 2000 + $0 : $0 }
        } else if let m = Extras.match(#"^(\d{1,2})\s+(\p{L}+)(?:\s+(\d{4}))?$"#, s) {
            d = Int(m[1] ?? ""); mo = month(m[2] ?? ""); y = m[3].flatMap { Int($0) }
        } else if let m = Extras.match(#"^(\p{L}+)\s+(\d{1,2})(?:,?\s+(\d{4}))?$"#, s) {
            d = Int(m[2] ?? ""); mo = month(m[1] ?? ""); y = m[3].flatMap { Int($0) }
        }
        guard let d, let mo, (1...12).contains(mo), (1...31).contains(d) else { return nil }
        var parts = DateComponents(year: y ?? year, month: mo, day: d)
        guard var date = cal.date(from: parts), cal.component(.day, from: date) == d else { return nil }
        if y == nil, date < cal.startOfDay(for: now) {
            parts.year = year + 1
            date = cal.date(from: parts) ?? date
        }
        return date
    }

    private static func month(_ word: String) -> Int? {
        let w = word.lowercased()
        // "мая"/"май" need the exact forms: "ма" alone is too short to be a stem.
        if ["май", "мая", "мае"].contains(w) { return 5 }
        return months.first { $0.0 != "ма" && w.hasPrefix($0.0) }?.1
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = format
        return f
    }

    private static func long(_ date: Date) -> String { formatter("d MMMM yyyy").string(from: date) }
    private static func short(_ date: Date) -> String { formatter("d MMM").string(from: date) }
    private static func weekday(_ date: Date) -> String { formatter("EEEE").string(from: date).capitalizedFirst }
}
