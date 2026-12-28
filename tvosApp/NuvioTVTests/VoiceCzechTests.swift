import XCTest
@testable import NuvioTV

final class VoiceCzechTests: XCTestCase {
    private func assert(_ said: String, _ english: String, line: UInt = #line) {
        XCTAssertEqual(VoiceCzech.english(said), english, line: line)
    }

    func testCommands() {
        assert("Pauza.", "pause")
        assert("Pokračuj!", "continue")
        assert("Prosím, další díl", "next episode")
        assert("Přeskoč úvod", "skip intro")
        assert("Zapni titulky.", "turn on subtitles")
        assert("Vypni titulky, prosím", "turn off subtitles")
        assert("Otevři knihovnu", "open library")
        assert("Co se vysílá zítra?", "what's on tomorrow")
        assert("Domů", "home")
        assert("Zpět", "go back")
    }

    func testTitles() {
        assert("Přehraj Kmotra", "play Kmotra")
        assert("Pusť film Kmotr", "play the movie Kmotr")
        assert("Najdi Hvězdné války", "search for Hvězdné války")
        assert("Stáhni Shrek", "download Shrek")
        assert("Přehraj Simpsonovy druhá série pátý díl", "play Simpsonovy season 2 episode 5")
        assert("Pusť seriál Dark 1. série 3. díl od začátku", "play Dark season 1 episode 3 from the beginning")
        assert("Přehraj poslední díl One Piece", "play the latest episode of One Piece")
        assert("Kmotr", "Kmotr")
    }

    func testTime() {
        assert("Přetoč o 30 sekund dopředu", "skip forward 30 seconds")
        assert("Vrať o deset sekund", "skip back 10 seconds")
        assert("minutu zpět", "skip back 1 minutes")
        assert("Přetoč na 10 minut", "go to 10 minutes")
        assert("Posuň dopředu", "skip forward")
        // Titles with a time in them.
        assert("Sedm minut po půlnoci", "Sedm minut po půlnoci")
        assert("60 sekund", "60 sekund")
    }

    /// Every English phrase the Czech ones turn into is a command over a video.
    func testAreUnderstood() {
        for said in ["pauza", "pokračuj", "zastav", "další díl", "předchozí díl", "přeskoč úvod", "od začátku", "zpět", "domů", "hledání", "knihovna", "kalendář", "nastavení", "stahování", "televize", "překvap mě", "co je dnes", "co je zítra", "zapni titulky", "vypni titulky", "titulky", "zvuk", "díly", "zdroje", "rychleji", "pomaleji", "normální rychlost", "co můžu říct", "pozastav stahování", "stáhni to", "přetoč o 30 sekund dopředu", "vrať o deset sekund", "přetoč na 10 minut"] {
            let english = VoiceCzech.english(said), command = VoiceCommand(heard: english, inPlayer: true)
            if case .title = command { XCTFail("\(said) → \(english) is taken for a title") }
            if case .name = command { XCTFail("\(said) → \(english) is taken for a name") }
            if case .search(let request) = command, !request.title.isEmpty { XCTFail("\(said) → \(english) searches for \(request.title)") }
        }
    }

    func testFormsOfTitles() {
        XCTAssertTrue(VoiceCzech.names(for: "Kmotra").contains("Kmotr"))
        XCTAssertTrue(VoiceCzech.names(for: "Hru o trůny").contains("Hra o trůny"))
        XCTAssertTrue(VoiceCzech.names(for: "Perníkového tátu").contains("Perníkový táta"))
        XCTAssertTrue(VoiceCzech.names(for: "Simpsonovy").contains("Simpsonovi"))
        XCTAssertTrue(VoiceCzech.names(for: "Pána prstenů").contains("Pán prstenů"))
        XCTAssertTrue(VoiceCzech.names(for: "Zaklínače").contains("Zaklínač"))
        XCTAssertTrue(VoiceCzech.names(for: "Kmotr").isEmpty)
    }
}
