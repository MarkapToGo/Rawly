/// What is going on in a photo, more exact than `AutoAdjust.Scene`. Decides which looks are suggested first.
public enum Occasion: String, CaseIterable, Sendable {
    case wedding, birthday, baby, pets, sports, beach, snow, sunset, blossom, mountains, harbor, concert

    /// Names from the system's image classifier.
    var labels: [String] {
        switch self {
        case .wedding: ["wedding", "wedding_dress", "bride", "groom"]
        case .birthday: ["birthday_cake", "balloon"]
        case .baby: ["baby"]
        case .pets: ["dog", "cat", "canine", "feline", "horse", "bird"]
        case .sports: ["sport", "soccer", "stadium", "basketball", "tennis", "cycling", "surfing", "skateboarding"]
        case .beach: ["beach"]
        case .snow: ["snow", "snowman", "skiing"]
        case .sunset: ["sunset_sunrise"]
        case .blossom: ["blossom"]
        case .mountains: ["mountain"]
        case .harbor: ["boat"]
        case .concert: ["concert", "fireworks"]
        }
    }

    var looks: [String] {
        switch self {
        case .wedding: ["occasion.wedding", "cinematic.pastel-cinema"]
        case .birthday: ["occasion.birthday", "vintage.flash-party"]
        case .baby: ["occasion.newborn", "film.soft-portrait"]
        case .pets: ["occasion.pets", "film.golden-roll"]
        case .sports: ["occasion.sports", "vintage.pushed-film"]
        case .beach: ["occasion.beach-day", "vintage.holiday-slide-1965"]
        case .snow: ["occasion.snow-day", "travel.high-alps"]
        case .sunset: ["occasion.sunset", "travel.last-evening"]
        case .blossom: ["occasion.spring-blossom", "cinematic.pastel-cinema"]
        case .mountains: ["travel.high-alps", "cinematic.wide-horizon"]
        case .harbor: ["travel.harbor", "vintage.super-eight"]
        case .concert: ["night.electric", "vintage.pushed-film"]
        }
    }

    /// Only the clearest one. Strong colors for the sky would harm skin, and a dark photo is no day at the beach.
    static func find(_ found: [String: Float], scene: AutoAdjust.Scene) -> Occasion? {
        let possible = allCases.filter {
            switch $0 {
            case .sunset, .blossom, .mountains, .harbor: scene != .portrait && scene != .night
            case .beach, .snow: scene != .night
            case .concert: scene == .night || scene == .portrait
            default: true
            }
        }
        let rated = possible.map { occasion in (occasion, occasion.labels.compactMap { found[$0] }.max() ?? 0) }
        // The first of equal ones wins: the order goes from special to common.
        return rated.filter { $0.1 >= 0.25 }.reduce(nil as (Occasion, Float)?) { best, next in next.1 > (best?.1 ?? 0) + 0.15 || best == nil ? next : best }?.0
    }

    /// Puts the looks of the occasion in front and keeps the number.
    static func merge(_ occasion: Occasion?, into ids: [String]) -> [String] {
        guard let occasion else { return ids }
        // The last one is the black and white look and stays.
        let rest = ids.dropLast().filter { !occasion.looks.contains($0) }.prefix(ids.count - occasion.looks.count - 1)
        return occasion.looks + rest + ids.suffix(1)
    }
}
