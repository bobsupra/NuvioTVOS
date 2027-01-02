import XCTest
@testable import NuvioTV

/// "Who's watching?" on a phone.
@MainActor
final class PhoneProfilesTests: XCTestCase {
    private let phone = "phone1"
    private let locked = Profile(id: "phone-test-locked", name: "Locked", isPinProtected: true)
    private let open = Profile(id: "phone-test-open", name: "Open")
    private var model: ProfileViewModel!
    private var profiles: [Profile] = []
    private var folder: URL!

    override func setUp() async throws {
        profiles = PhoneMenu.shared.profiles
        PhoneMenu.shared.profiles = [open, locked]
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("phone-profiles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        model = ProfileViewModel(profileManager: try ProfileManager(baseDir: folder.path))
        model.configureRemotePinVerifier { _, pin in pin == "2580" ? .unlocked : .incorrect }
    }

    override func tearDown() async throws {
        PhoneMenu.shared.profiles = profiles
        try? FileManager.default.removeItem(at: folder)
    }

    private func made() -> PhoneProfiles {
        let faces = PhoneProfiles()
        faces.model = model
        return faces
    }

    private func refusal(_ faces: PhoneProfiles, _ profile: Profile, _ pin: String, onTelevision: Bool = false) async -> String? {
        await faces.open(PhonePlayer.mark(profile.id), pin: pin, on: phone, isForTelevision: onTelevision)
    }

    func testALockedProfileNeedsItsPinEveryTimeAPhoneStartsToPlayUnderIt() async {
        let faces = made()
        XCTAssertTrue(faces.mayPlay(open, on: phone))
        XCTAssertFalse(faces.mayPlay(locked, on: phone))
        let wrong = await refusal(faces, locked, "0000")
        XCTAssertNotNil(wrong)
        XCTAssertFalse(faces.mayPlay(locked, on: phone))
        let right = await refusal(faces, locked, "2580")
        XCTAssertNil(right)
        XCTAssertTrue(faces.mayPlay(locked, on: phone))
        XCTAssertFalse(faces.mayPlay(locked, on: "phone2"), "only the phone that gave the PIN")
        faces.close(phone)
        XCTAssertFalse(faces.mayPlay(locked, on: phone), "a remote again")
    }

    func testAPhoneThatGuessesThePinHasToWait() async {
        let faces = made()
        for _ in 0..<5 { _ = await refusal(faces, locked, "1111") }
        let right = await refusal(faces, locked, "2580")
        XCTAssertNotNil(right)
        XCTAssertFalse(faces.mayPlay(locked, on: phone))
    }

    func testTheTelevisionOpensALockedProfileOnlyWithItsPin() async {
        let faces = made()
        var opened: [String] = []
        let hears = faces.chosen.sink { opened.append($0.id); faces.refusal = nil }
        defer { hears.cancel() }
        let without = await refusal(faces, locked, "", onTelevision: true)
        XCTAssertNotNil(without)
        XCTAssertEqual(opened, [])
        let with = await refusal(faces, locked, "2580", onTelevision: true)
        XCTAssertNil(with)
        XCTAssertEqual(opened, [locked.id])
    }

    func testTheFacesCarryNoAddressAndNoPin() throws {
        PhoneMenu.shared.profiles = [Profile(id: "a", name: "A", avatarId: "https://example.com/face.png?key=1", profileBackgroundUrl: "https://example.com/back.jpg?key=1")]
        let faces = made()
        let told = String(decoding: try JSONSerialization.data(withJSONObject: ["own": faces.faces, "who": faces.words]), as: UTF8.self)
        XCTAssertFalse(told.contains("example.com"))
        XCTAssertNotNil(faces.faces.first?["bg"])
        XCTAssertEqual(faces.background("back:" + PhonePlayer.mark("a"))?.host, "example.com")
    }

    func testSettingsTellAPhoneNoAddressButEveryWord() {
        XCTAssertEqual(PhoneSettings.told("A manifest link or stremio:// install URL", 200), "A manifest link or stremio:// install URL")
        XCTAssertEqual(PhoneSettings.told("Enter your keys.\n\nhttps://example.com/list.json?key=1", 200), "Enter your keys.\n\nexample.com")
        XCTAssertEqual(PhoneSettings.told("abcdef", 3), "abc…")
    }

    func testALogThatIsTooLongKeepsItsNewestLines() {
        let lines = (1...400).map { "line \($0) " + String(repeating: "x", count: 200) }
        let live = PhoneSettings.logged(lines.joined(separator: "\n"), isLive: true).components(separatedBy: "\n")
        XCTAssertEqual(live.last, lines.last)
        XCTAssertLessThan(live.count, 100)
        let past = PhoneSettings.logged(lines.joined(separator: "\n"), isLive: false).components(separatedBy: "\n")
        XCTAssertEqual(past.first, lines.first)
        XCTAssertEqual(PhoneSettings.logged("from https://example.com/a?key=1", isLive: true), "from example.com")
    }
}
