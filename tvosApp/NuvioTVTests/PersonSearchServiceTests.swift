import XCTest
@testable import NuvioTV

final class PersonSearchServiceTests: XCTestCase {
    private func decode(_ json: String) throws -> PersonSearchService.SearchPayload {
        try JSONDecoder().decode(PersonSearchService.SearchPayload.self, from: Data(json.utf8))
    }

    func testMapsResultsToPeopleWithKnownForTitle() throws {
        let payload = try decode("""
        {"results": [
          {"id": 1253360, "name": "Pedro Pascal", "adult": false,
           "profile_path": "/abc.jpg", "known_for_department": "Acting",
           "known_for": [{"name": "The Last of Us"}, {"title": "Gladiator II"}]}
        ]}
        """)

        let people = PersonSearchService.people(from: payload)

        XCTAssertEqual(people.count, 1)
        XCTAssertEqual(people[0].name, "Pedro Pascal")
        XCTAssertEqual(people[0].tmdbId, 1253360)
        XCTAssertEqual(people[0].role, "The Last of Us")
        XCTAssertEqual(people[0].profileURL, "https://image.tmdb.org/t/p/w342/abc.jpg")
    }

    func testNamesakesWithoutPhotoOrWorkGoLastAndAdultAndNamelessAreDropped() throws {
        let payload = try decode("""
        {"results": [
          {"id": 1, "name": "Nobody Known", "known_for": []},
          {"id": 2, "name": "Adult Result", "adult": true, "profile_path": "/x.jpg"},
          {"id": 3, "name": "  ", "profile_path": "/y.jpg"},
          {"id": 4, "name": "Famous Director", "known_for_department": "Directing",
           "known_for": [{"title": "  "}]}
        ]}
        """)

        let people = PersonSearchService.people(from: payload)

        XCTAssertEqual(people.map(\.tmdbId), [4, 1])
        XCTAssertNil(people[1].profileURL)
        // No usable title: falls back to the department.
        XCTAssertNotNil(people[0].role)
    }
}
