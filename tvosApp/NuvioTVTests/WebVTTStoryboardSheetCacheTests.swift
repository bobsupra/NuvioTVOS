import UIKit
import XCTest
@testable import NuvioTV

/// The sheets are files, removed before the final look: a thumbnail that still comes back was kept in memory.
final class WebVTTStoryboardSheetCacheTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("storyboard-sheets-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testTheEleventhSheetEvictsTheOneStoredFirst() async throws {
        for trial in 1...50 {
            let sheets = try makeSheets(11, trial: trial)
            let provider = makeProvider(sheets)
            for index in sheets.indices {
                let thumbnail = await provider.thumbnail(at: Double(index))
                XCTAssertNotNil(thumbnail, "trial \(trial), sheet \(index)")
            }

            let kept = try await keptSheets(sheets, in: provider)
            XCTAssertEqual(kept, Array(1...10), "trial \(trial)")
        }
    }

    func testTenSheetsAreAllKeptWhenOneIsAskedForTwiceAtOnce() async throws {
        let sheets = try makeSheets(10, trial: 0)
        let provider = makeProvider(sheets)
        async let first = provider.thumbnail(at: 0)
        async let second = provider.thumbnail(at: 0)
        let both = await [first, second]
        XCTAssertEqual(both.compactMap { $0 }.count, 2)
        for index in sheets.indices {
            _ = await provider.thumbnail(at: Double(index))
        }

        let kept = try await keptSheets(sheets, in: provider)
        XCTAssertEqual(kept, Array(0...9))
    }

    private func makeSheets(_ count: Int, trial: Int) throws -> [URL] {
        let png = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { $0.fill(CGRect(x: 0, y: 0, width: 2, height: 2)) }
        return try (0..<count).map { index in
            let url = directory.appendingPathComponent("\(trial)-\(index).png")
            try png.write(to: url)
            return url
        }
    }

    /// One cue of one second per sheet: second `n` shows sheet `n`.
    private func makeProvider(_ sheets: [URL]) -> WebVTTStoryboardProvider {
        WebVTTStoryboardProvider(cues: sheets.enumerated().map { index, url in
            .init(startSeconds: Double(index), endSeconds: Double(index + 1), imageURL: url,
                  rect: CGRect(x: 0, y: 0, width: 1, height: 1))
        })
    }

    private func keptSheets(_ sheets: [URL], in provider: WebVTTStoryboardProvider) async throws -> [Int] {
        for url in sheets {
            try FileManager.default.removeItem(at: url)
        }
        var kept: [Int] = []
        for index in sheets.indices where await provider.thumbnail(at: Double(index)) != nil {
            kept.append(index)
        }
        return kept
    }
}
