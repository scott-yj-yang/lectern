import Foundation
@testable import LecternKit

/// Loads `Fixtures/<name>.json` (copies of the API contract examples, plan "API contract").
func fixture(_ name: String) throws -> Data {
    guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures") else {
        throw FixtureMissing(name: name)
    }
    return try Data(contentsOf: url)
}

func decodeFixture<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
    try StudioJSON.decode(type, from: fixture(name))
}

struct FixtureMissing: Error { let name: String }

/// The contrast (WCAG 2) of a text colour, `opacity` of it, on a background; both as 0xRRGGBB.
func contrast(_ text: UInt32, over background: UInt32, opacity: Double = 1) -> Double {
    func luminance(_ channel: (Int) -> Double) -> Double {
        zip([16, 8, 0], [0.2126, 0.7152, 0.0722]).reduce(0) { sum, part in
            let v = channel(part.0) / 255
            return sum + part.1 * (v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4))
        }
    }
    func value(_ color: UInt32, _ shift: Int) -> Double { Double((color >> UInt32(shift)) & 0xFF) }
    let pair = [luminance { value(text, $0) * opacity + value(background, $0) * (1 - opacity) },
                luminance { value(background, $0) }].sorted()
    return (pair[1] + 0.05) / (pair[0] + 0.05)
}
