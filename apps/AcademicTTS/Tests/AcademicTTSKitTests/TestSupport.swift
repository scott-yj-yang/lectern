import Foundation
@testable import AcademicTTSKit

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
