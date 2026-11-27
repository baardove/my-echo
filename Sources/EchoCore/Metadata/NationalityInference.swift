import Foundation

/// Normalizes & infers Artist Nationality (where an artist is from) and Audience (which nationalities listen to them).
/// Default rule: an artist's audience matches their nationality, except for global breakout acts (e.g. Alan Walker:
/// Artist Nationality = "Norwegian", Audience = ["International"]).
public enum NationalityInference {
    public static let commonPresets: [String] = [
        "Norwegian",
        "International",
        "Nordic",
        "Swedish",
        "Danish",
        "American",
        "British",
        "German",
        "French",
        "Canadian",
        "Australian",
        "Irish",
        "Dutch",
        "Italian",
        "Spanish",
        "Icelandic",
        "Finnish",
        "Japanese",
        "South Korean",
        "Brazilian"
    ]

    private struct Entry {
        let canonical: String
        let aliases: [String]
        let countries: [String]
    }

    private static let catalog: [Entry] = [
        Entry(canonical: "International", aliases: ["international", "global", "worldwide", "world", "int"], countries: []),
        Entry(canonical: "Nordic", aliases: ["nordic", "scandinavian", "scandinavia", "nordics"], countries: ["scandinavia"]),
        Entry(canonical: "Norwegian", aliases: ["norwegian", "norsk", "norske", "norge", "no"], countries: ["norway"]),
        Entry(canonical: "Swedish", aliases: ["swedish", "svensk", "svenska", "sverige", "se"], countries: ["sweden"]),
        Entry(canonical: "Danish", aliases: ["danish", "dansk", "danske", "danmark", "dk"], countries: ["denmark"]),
        Entry(canonical: "Finnish", aliases: ["finnish", "finsk", "fi"], countries: ["finland"]),
        Entry(canonical: "Icelandic", aliases: ["icelandic", "islandsk", "is"], countries: ["iceland"]),
        Entry(canonical: "American", aliases: ["american", "amerikansk", "u.s.", "us"], countries: ["united states", "u.s.", "usa"]),
        Entry(canonical: "British", aliases: ["british", "english", "scottish", "welsh", "northern irish", "britisk", "engelsk", "uk", "gb"], countries: ["united kingdom", "england", "scotland", "wales", "london", "manchester", "liverpool"]),
        Entry(canonical: "Irish", aliases: ["irish", "irsk", "ie"], countries: ["ireland", "dublin"]),
        Entry(canonical: "Canadian", aliases: ["canadian", "kanadisk", "ca"], countries: ["canada", "toronto", "montreal"]),
        Entry(canonical: "Australian", aliases: ["australian", "australsk", "au"], countries: ["australia", "sydney", "melbourne"]),
        Entry(canonical: "New Zealander", aliases: ["new zealander", "new zealand", "nz"], countries: ["new zealand", "auckland"]),
        Entry(canonical: "German", aliases: ["german", "tysk", "de"], countries: ["germany", "berlin", "munich", "hamburg"]),
        Entry(canonical: "French", aliases: ["french", "fransk", "fr"], countries: ["france", "paris"]),
        Entry(canonical: "Dutch", aliases: ["dutch", "nederlandsk", "nl"], countries: ["netherlands", "holland", "amsterdam"]),
        Entry(canonical: "Belgian", aliases: ["belgian", "belgisk", "be"], countries: ["belgium", "brussels"]),
        Entry(canonical: "Swiss", aliases: ["swiss", "sveitsisk", "ch"], countries: ["switzerland", "zurich"]),
        Entry(canonical: "Austrian", aliases: ["austrian", "østerriksk", "at"], countries: ["austria", "vienna"]),
        Entry(canonical: "Italian", aliases: ["italian", "italiensk", "it"], countries: ["italy", "rome", "milan"]),
        Entry(canonical: "Spanish", aliases: ["spanish", "spansk", "es"], countries: ["spain", "madrid", "barcelona"]),
        Entry(canonical: "Portuguese", aliases: ["portuguese", "portugisisk", "pt"], countries: ["portugal", "lisbon"]),
        Entry(canonical: "Polish", aliases: ["polish", "polsk", "pl"], countries: ["poland", "warsaw"]),
        Entry(canonical: "Czech", aliases: ["czech", "tsjekkisk", "cz"], countries: ["czech republic", "czechia", "prague"]),
        Entry(canonical: "Slovak", aliases: ["slovak", "sk"], countries: ["slovakia"]),
        Entry(canonical: "Hungarian", aliases: ["hungarian", "ungarsk", "hu"], countries: ["hungary", "budapest"]),
        Entry(canonical: "Romanian", aliases: ["romanian", "rumensk", "ro"], countries: ["romania"]),
        Entry(canonical: "Greek", aliases: ["greek", "gresk", "gr"], countries: ["greece", "athens"]),
        Entry(canonical: "Turkish", aliases: ["turkish", "tyrkisk", "tr"], countries: ["turkey", "istanbul"]),
        Entry(canonical: "Russian", aliases: ["russian", "russisk", "ru"], countries: ["russia", "moscow"]),
        Entry(canonical: "Ukrainian", aliases: ["ukrainian", "ukrainsk", "ua"], countries: ["ukraine", "kyiv"]),
        Entry(canonical: "Estonian", aliases: ["estonian", "ee"], countries: ["estonia"]),
        Entry(canonical: "Latvian", aliases: ["latvian", "lv"], countries: ["latvia"]),
        Entry(canonical: "Lithuanian", aliases: ["lithuanian", "lt"], countries: ["lithuania"]),
        Entry(canonical: "Croatian", aliases: ["croatian", "hr"], countries: ["croatia"]),
        Entry(canonical: "Serbian", aliases: ["serbian", "rs"], countries: ["serbia"]),
        Entry(canonical: "Brazilian", aliases: ["brazilian", "brasiliansk", "br"], countries: ["brazil", "rio de janeiro", "são paulo"]),
        Entry(canonical: "Argentinian", aliases: ["argentinian", "argentine", "ar"], countries: ["argentina", "buenos aires"]),
        Entry(canonical: "Mexican", aliases: ["mexican", "meksikansk", "mx"], countries: ["mexico"]),
        Entry(canonical: "Colombian", aliases: ["colombian", "co"], countries: ["colombia"]),
        Entry(canonical: "Chilean", aliases: ["chilean", "cl"], countries: ["chile"]),
        Entry(canonical: "Cuban", aliases: ["cuban", "cu"], countries: ["cuba"]),
        Entry(canonical: "Puerto Rican", aliases: ["puerto rican", "pr"], countries: ["puerto rico"]),
        Entry(canonical: "Jamaican", aliases: ["jamaican", "jm"], countries: ["jamaica"]),
        Entry(canonical: "Japanese", aliases: ["japanese", "japansk", "jp"], countries: ["japan", "tokyo"]),
        Entry(canonical: "South Korean", aliases: ["south korean", "korean", "koreansk", "kr"], countries: ["south korea", "seoul"]),
        Entry(canonical: "Chinese", aliases: ["chinese", "kinesisk", "cn"], countries: ["china", "beijing", "shanghai"]),
        Entry(canonical: "Taiwanese", aliases: ["taiwanese", "tw"], countries: ["taiwan"]),
        Entry(canonical: "Indian", aliases: ["indian", "indisk", "in"], countries: ["india", "mumbai"]),
        Entry(canonical: "Indonesian", aliases: ["indonesian", "id"], countries: ["indonesia"]),
        Entry(canonical: "Filipino", aliases: ["filipino", "ph"], countries: ["philippines"]),
        Entry(canonical: "Israeli", aliases: ["israeli", "il"], countries: ["israel"]),
        Entry(canonical: "Nigerian", aliases: ["nigerian", "ng"], countries: ["nigeria"]),
        Entry(canonical: "South African", aliases: ["south african", "za"], countries: ["south africa"]),
        Entry(canonical: "Moroccan", aliases: ["moroccan", "ma"], countries: ["morocco"]),
        Entry(canonical: "Egyptian", aliases: ["egyptian", "eg"], countries: ["egypt"]),
        Entry(canonical: "Senegalese", aliases: ["senegalese", "sn"], countries: ["senegal"]),
        Entry(canonical: "Malian", aliases: ["malian", "ml"], countries: ["mali"]),
        Entry(canonical: "Faroese", aliases: ["faroese", "fo"], countries: ["faroe islands"]),
        Entry(canonical: "Latin American", aliases: ["latin american", "latin", "latam"], countries: ["latin america"]),
        Entry(canonical: "European", aliases: ["european", "europe"], countries: ["europe"])
    ]

    private static let aliasMap: [String: String] = {
        var map: [String: String] = [:]
        for entry in catalog {
            map[entry.canonical.lowercased()] = entry.canonical
            for a in entry.aliases { map[a.lowercased()] = entry.canonical }
            for c in entry.countries { map[c.lowercased()] = entry.canonical }
        }
        return map
    }()

    private static let summaryDemonymRegexes: [(regex: NSRegularExpression, canonical: String)] = {
        let skipCanon: Set<String> = ["International", "Nordic", "European", "Latin American"]
        let nonEnglishAliases: Set<String> = ["norsk", "norske", "norge", "svensk", "svenska", "sverige", "dansk", "danske", "danmark", "finsk", "islandsk", "tysk", "fransk", "spansk", "polsk", "gresk", "irsk", "u.s."]
        var out: [(NSRegularExpression, String)] = []
        for entry in catalog where !skipCanon.contains(entry.canonical) {
            for a in entry.aliases where a.count >= 4 && !nonEnglishAliases.contains(a) {
                if let re = try? NSRegularExpression(pattern: "\\b\(NSRegularExpression.escapedPattern(for: a))\\b", options: [.caseInsensitive]) {
                    out.append((re, entry.canonical))
                }
            }
        }
        return out
    }()

    private static let summaryCountryRegexes: [(regex: NSRegularExpression, canonical: String)] = {
        let skipCanon: Set<String> = ["International", "Nordic", "European", "Latin American"]
        var out: [(NSRegularExpression, String)] = []
        for entry in catalog where !skipCanon.contains(entry.canonical) {
            for c in entry.countries where c.count >= 4 {
                if let re = try? NSRegularExpression(pattern: "\\b(?:from|in|of)\\s+(?:[A-Za-z\\s]+,\\s*)?\(NSRegularExpression.escapedPattern(for: c))\\b", options: [.caseInsensitive]) {
                    out.append((re, entry.canonical))
                }
            }
        }
        return out
    }()

    private static let hyphenDualRegex = try? NSRegularExpression(pattern: "\\b([A-Za-z]+)-([A-Za-z]+)\\b", options: [])

    private static let internationalHints: [String] = [
        "internationally",
        "international success",
        "international acclaim",
        "international fame",
        "international recognition",
        "worldwide",
        "global phenomenon",
        "global success",
        "billboard hot 100",
        "uk singles chart",
        "best-selling music artists",
        "grammy award",
        "eurovision song contest"
    ]

    public static func normalizeNationality(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let canon = aliasMap[trimmed.lowercased()] {
            return canon
        }
        return trimmed
            .split(whereSeparator: \.isWhitespace)
            .map { word -> String in
                let s = String(word)
                return s.prefix(1).uppercased() + s.dropFirst().lowercased()
            }
            .joined(separator: " ")
    }

    public static func normalizeAudienceList(_ rawValues: [String]?) -> [String] {
        guard let rawValues, !rawValues.isEmpty else { return [] }
        var seen: Set<String> = []
        var out: [String] = []
        for raw in rawValues {
            let parts = raw.components(separatedBy: CharacterSet(charactersIn: ",;/"))
            for part in parts {
                guard let norm = normalizeNationality(part) else { continue }
                let key = norm.lowercased()
                if seen.insert(key).inserted {
                    out.append(norm)
                }
            }
        }
        return out
    }

    public static func extractNationality(fromSummary summary: String?) -> String? {
        guard let summary else { return nil }
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lead = String(trimmed.prefix(340))
        let nsLead = lead as NSString
        let fullRange = NSRange(location: 0, length: nsLead.length)

        // Check hyphenated dual nationalities first (e.g. "British-Norwegian" -> "Norwegian", "Cuban-American" -> "American")
        if let regex = hyphenDualRegex {
            for match in regex.matches(in: lead, options: [], range: fullRange) where match.numberOfRanges == 3 {
                let first = nsLead.substring(with: match.range(at: 1)).lowercased()
                let second = nsLead.substring(with: match.range(at: 2)).lowercased()
                if let c1 = aliasMap[first], let c2 = aliasMap[second],
                   c1 != "International", c2 != "International" {
                    return c2
                }
            }
        }

        var bestPos = Int.max
        var bestCanon: String? = nil
        for item in summaryDemonymRegexes {
            if let match = item.regex.firstMatch(in: lead, options: [], range: fullRange),
               match.range.location < bestPos {
                bestPos = match.range.location
                bestCanon = item.canonical
            }
        }
        if let bestCanon { return bestCanon }

        bestPos = Int.max
        for item in summaryCountryRegexes {
            if let match = item.regex.firstMatch(in: lead, options: [], range: fullRange),
               match.range.location < bestPos {
                bestPos = match.range.location
                bestCanon = item.canonical
            }
        }
        return bestCanon
    }

    public static func inferAudience(artistNationality: String?, artistFans: Int?, summary: String?) -> [String] {
        let nat = normalizeNationality(artistNationality)
        let fans = artistFans ?? 0
        let lower = (summary ?? "").lowercased()
        let hasGlobalHint = internationalHints.contains { lower.contains($0) }

        guard let nat else {
            return (fans >= 250_000 || hasGlobalHint) ? ["International"] : []
        }
        if nat == "International" {
            return ["International"]
        }

        switch nat {
        case "American", "British", "Canadian", "Australian":
            if fans >= 180_000 || hasGlobalHint { return ["International"] }
        case "French", "Brazilian", "German", "Spanish", "Italian", "Mexican", "Japanese", "South Korean":
            if fans >= 1_200_000 || hasGlobalHint { return ["International"] }
        default:
            if fans >= 250_000 || (hasGlobalHint && fans >= 100_000) || (hasGlobalHint && fans == 0) {
                return ["International"]
            }
        }
        return [nat]
    }

    public static func inferNationalityAndAudience(summary: String?, artistFans: Int?) -> (nationality: String?, audience: [String]) {
        let nat = extractNationality(fromSummary: summary)
        let aud = inferAudience(artistNationality: nat, artistFans: artistFans, summary: summary)
        return (nat, aud)
    }

    public static func resolveEffective(
        trackOverrideNat: String? = nil,
        trackOverrideAud: [String]? = nil,
        trackTagNat: String? = nil,
        trackTagAud: [String]? = nil,
        albumNat: String? = nil,
        albumAud: [String]? = nil,
        albumArtistSummary: String? = nil,
        albumArtistFans: Int? = nil,
        artistNat: String? = nil,
        artistAud: [String]? = nil,
        artistSummary: String? = nil,
        artistFans: Int? = nil
    ) -> (nationality: String?, audience: [String]) {
        var nat = normalizeNationality(trackOverrideNat)
            ?? normalizeNationality(trackTagNat)
            ?? normalizeNationality(albumNat)
            ?? normalizeNationality(artistNat)

        var aud: [String] = []
        for candidate in [trackOverrideAud, trackTagAud, albumAud, artistAud] {
            let norm = normalizeAudienceList(candidate)
            if !norm.isEmpty {
                aud = norm
                break
            }
        }

        if nat == nil || aud.isEmpty {
            let summary = (artistSummary?.isEmpty == false) ? artistSummary : albumArtistSummary
            let fans = artistFans ?? albumArtistFans
            if nat == nil {
                nat = extractNationality(fromSummary: summary)
            }
            if aud.isEmpty {
                aud = inferAudience(artistNationality: nat, artistFans: fans, summary: summary)
            }
        }

        if aud.isEmpty, let nat {
            aud = [nat]
        }
        return (nat, aud)
    }

    public static func displaySummary(nationality: String?, audience: [String]) -> String? {
        let n = nationality?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let aList = audience.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if n.isEmpty && aList.isEmpty { return nil }
        if !n.isEmpty && !aList.isEmpty {
            if aList.count == 1 && aList[0].caseInsensitiveCompare(n) == .orderedSame {
                return n
            }
            return "\(n) · Audience: \(aList.joined(separator: ", "))"
        }
        return !n.isEmpty ? n : "Audience: \(aList.joined(separator: ", "))"
    }
}
