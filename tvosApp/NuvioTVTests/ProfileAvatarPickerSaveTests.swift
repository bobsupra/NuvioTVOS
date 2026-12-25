import XCTest
@testable import NuvioTV

@MainActor
final class ProfileAvatarPickerSaveTests: XCTestCase {
    private let oldLink = "https://example.com/old-avatar.jpg"

    func testAnEmptiedLinkFieldDoesNotSaveTheLinkItHeld() {
        // The sheet opens with the profile's link in both the field and the
        // selection; emptying the field leaves the selection untouched.
        XCTAssertNil(ProfileAvatarPickerSheet.avatarToSave(selectedAvatarId: oldLink, customAvatarURL: ""))
        XCTAssertNil(ProfileAvatarPickerSheet.avatarToSave(selectedAvatarId: oldLink, customAvatarURL: "  \n"))
    }

    func testACatalogAvatarIsSavedOnceTheLinkFieldIsEmpty() {
        XCTAssertEqual(
            ProfileAvatarPickerSheet.avatarToSave(selectedAvatarId: "avatar-row-1", customAvatarURL: ""),
            "avatar-row-1"
        )
    }

    func testTheLinkInTheFieldIsSaved() {
        XCTAssertEqual(
            ProfileAvatarPickerSheet.avatarToSave(selectedAvatarId: oldLink, customAvatarURL: " \(oldLink) "),
            oldLink
        )
        XCTAssertEqual(
            ProfileAvatarPickerSheet.avatarToSave(
                selectedAvatarId: "avatar-row-1",
                customAvatarURL: "https://example.com/new-avatar.png"
            ),
            "https://example.com/new-avatar.png"
        )
    }

    func testNothingIsSavedForAnInvalidLinkOrNoChoice() {
        XCTAssertNil(ProfileAvatarPickerSheet.avatarToSave(selectedAvatarId: "avatar-row-1", customAvatarURL: "not a link"))
        XCTAssertNil(ProfileAvatarPickerSheet.avatarToSave(selectedAvatarId: "", customAvatarURL: ""))
    }
}
