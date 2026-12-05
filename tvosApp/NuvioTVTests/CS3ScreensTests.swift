import XCTest
@testable import NuvioTV

/// A CloudStream extension's screen as the engine describes it: the tree read from a `ui` event, the
/// patterns drawn as one row, and the log's names of methods the engine couldn't convert.
final class CS3ScreensTests: XCTestCase {
    private func node(_ id: Int, _ kind: String, _ extra: [String: Any] = [:]) -> [String: Any] {
        let base: [String: Any] = ["id": NSNumber(value: id), "kind": kind]
        return base.merging(extra) { _, new in new }
    }

    func testAWindowIsReadFromTheEvent() throws {
        let json: [String: Any] = [
            "id": "w1", "kind": "dialog", "cancelable": false,
            "root": node(1, "column", ["children": [
                node(2, "text", ["text": "Server", "heading": true]),
                node(3, "switch", ["text": "Use proxy", "checked": true, "tappable": true]),
                node(4, "dropdown", ["options": ["A", "B"], "selected": NSNumber(value: 1)]),
                node(5, "field", ["text": "key", "input": "password", "enabled": false])
            ]])
        ]
        let window = try XCTUnwrap(CS3UiWindow(json: json))
        XCTAssertEqual(window.id, "w1")
        XCTAssertFalse(window.cancelable)
        let children = window.root.children
        XCTAssertEqual(children.map(\.kind), [.text, .toggle, .dropdown, .field])
        XCTAssertTrue(children[0].heading)
        XCTAssertTrue(children[1].checked)
        XCTAssertEqual(children[2].options, ["A", "B"])
        XCTAssertEqual(children[2].selected, 1)
        XCTAssertEqual(children[3].input, "password")
        XCTAssertFalse(children[3].enabled)
    }

    func testACheckboxWithItsWordsIsOneRow() throws {
        let row = CS3UiNode(id: 1, kind: .row, children: [
            CS3UiNode(id: 2, kind: .checkbox),
            CS3UiNode(id: 3, kind: .column, children: [
                CS3UiNode(id: 4, kind: .text, text: "Show dubbed"),
                CS3UiNode(id: 5, kind: .text, text: "Only where a dub exists")
            ])
        ])
        let toggle = try XCTUnwrap(row.toggleRow)
        XCTAssertEqual(toggle.toggle.id, 2)
        XCTAssertEqual(toggle.title, "Show dubbed")
        XCTAssertEqual(toggle.subtitle, "Only where a dub exists")
    }

    func testAToggleRowKeepsItsButtonsBesideIt() throws {
        let row = CS3UiNode(id: 1, kind: .row, children: [
            CS3UiNode(id: 2, kind: .checkbox),
            CS3UiNode(id: 3, kind: .text, text: "2Embed"),
            CS3UiNode(id: 4, kind: .button, text: "TEST", tappable: true)
        ])
        let toggle = try XCTUnwrap(row.toggleRow)
        XCTAssertEqual(toggle.toggle.id, 2)
        XCTAssertEqual(toggle.title, "2Embed")
        XCTAssertEqual(toggle.extras.map(\.id), [4])
    }

    func testARowWithAFieldIsNoToggleRow() {
        let row = CS3UiNode(id: 1, kind: .row, children: [
            CS3UiNode(id: 2, kind: .checkbox),
            CS3UiNode(id: 3, kind: .text, text: "Words"),
            CS3UiNode(id: 4, kind: .field)
        ])
        XCTAssertNil(row.toggleRow)
    }

    func testATappableCardIsATile() throws {
        let card = CS3UiNode(id: 1, kind: .column, tappable: true, children: [
            CS3UiNode(id: 2, kind: .image),
            CS3UiNode(id: 3, kind: .text, text: "Providers"),
            CS3UiNode(id: 4, kind: .text, text: "Turn sources on or off")
        ])
        let tile = try XCTUnwrap(card.tappableTile)
        XCTAssertEqual(tile.title, "Providers")
        XCTAssertEqual(tile.subtitle, "Turn sources on or off")
    }

    func testATilesEmojiLeadsItsTitleAndItsArrowGoes() throws {
        let card = CS3UiNode(id: 1, kind: .row, tappable: true, children: [
            CS3UiNode(id: 2, kind: .text, text: "📊"),
            CS3UiNode(id: 3, kind: .column, children: [
                CS3UiNode(id: 4, kind: .text, text: "Provider Insights"),
                CS3UiNode(id: 5, kind: .text, text: "Which providers deliver links")
            ]),
            CS3UiNode(id: 6, kind: .text, text: "›")
        ])
        let tile = try XCTUnwrap(card.tappableTile)
        XCTAssertEqual(tile.title, "📊 Provider Insights")
        XCTAssertEqual(tile.subtitle, "Which providers deliver links")
        XCTAssertEqual(CS3UiNode.arrowSymbol("‹"), "chevron.left")
        XCTAssertNil(CS3UiNode.arrowSymbol("Save"))
    }

    func testALabelledPictureIsAnIconButton() {
        let group = CS3UiNode(id: 1, kind: .row, tappable: true, children: [
            CS3UiNode(id: 2, kind: .image, label: "Save and Reload")
        ])
        XCTAssertEqual(group.tappableImage, "Save and Reload")
        XCTAssertEqual(CS3UiNode.symbol(for: "Save and Reload"), "square.and.arrow.down")
        XCTAssertNil(CS3UiNode.symbol(for: "Feedback"))
    }

    func testTheTextBeforeAFieldLabelsIt() {
        let items = CS3UiNode.column([
            CS3UiNode(id: 1, kind: .text, text: "API key"),
            CS3UiNode(id: 2, kind: .field),
            CS3UiNode(id: 3, kind: .text, text: "A note")
        ])
        XCTAssertEqual(items.map(\.node.id), [2, 3])
        XCTAssertEqual(items.first?.label, "API key")
        XCTAssertNil(items.last?.label)
    }

    func testAnUnconvertedMethodIsNamedByItsClass() {
        XCTAssertEqual(
            CS3Plugins.describeStubbed("com.phisher98.StreamPlayExtractor.invokeVidsrc (too big to convert (16412 statements))"),
            "StreamPlayExtractor.invokeVidsrc (16412 statements)"
        )
        XCTAssertEqual(CS3Plugins.describeStubbed("Foo.bar (out of memory)"), "Foo.bar (out of memory)")
        XCTAssertEqual(CS3Plugins.describeStubbed("a.b.C.d"), "C.d")
    }
}
