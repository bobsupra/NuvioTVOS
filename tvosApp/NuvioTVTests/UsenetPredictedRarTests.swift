import XCTest
@testable import NuvioTV

/// A big single-file RAR set read from three volumes: the middle ones worked out from the second,
/// with RAR 5's volume number one byte wider from volume 129, and checked when they arrive.
final class UsenetPredictedRarTests: XCTestCase {
    private let fileName = "Movie.2024.2160p.mkv"

    private func entry(packed: Int64, offset: Int64, unpacked: Int64 = -1, from: Bool, next: Bool) -> UsenetRarEntry {
        UsenetRarEntry(name: fileName, packedSize: packed, unpackedSize: unpacked, dataOffset: offset,
                       isStored: true, isEncrypted: false, isDirectory: false,
                       continuesFromPrevious: from, continuesInNext: next)
    }

    private func volume(_ format: UsenetRarVolume.Format, number: Int?, _ entries: [UsenetRarEntry]) -> UsenetRarVolume {
        UsenetRarVolume(format: format, volumeNumber: number, isFirstVolume: number == 0, entries: entries)
    }

    /// A set of `count` volumes of 100 MB: the first holds `firstPacked` bytes of the file, each
    /// middle one 100 MB less its headers, the last the rest.
    private func set(_ format: UsenetRarVolume.Format, count: Int, lastPacked: Int64 = 1_000) -> (UsenetRarVolume, UsenetRarVolume, UsenetRarVolume, total: Int64) {
        let middle: Int64 = 99_999_900
        let firstPacked: Int64 = 99_999_800
        var total = firstPacked + lastPacked
        for position in 1..<(count - 1) {
            let grown = format == .rar5 ? Int64(UsenetReleaseResolver.vintWidth(position) - 1) : 0
            total += middle - grown
        }
        let first = volume(format, number: format == .rar5 ? 0 : nil,
                           [entry(packed: firstPacked, offset: 200, unpacked: total, from: false, next: true)])
        let second = volume(format, number: format == .rar5 ? 1 : nil, [entry(packed: middle, offset: 100, from: true, next: true)])
        let last = volume(format, number: format == .rar5 ? count - 1 : nil, [entry(packed: lastPacked, offset: 100 + (format == .rar5 ? 1 : 0), from: true, next: false)])
        return (first, second, last, total)
    }

    func testARar5SetIsWorkedOutWithTheWiderNumberFromVolume129() throws {
        let (first, second, last, _) = set(.rar5, count: 200)
        let volumes = try XCTUnwrap(UsenetReleaseResolver.predictRarVolumes(first: first, second: second, last: last, count: 200, name: fileName))
        XCTAssertEqual(volumes.count, 200)
        XCTAssertEqual(volumes[127].entries[0].dataOffset, 100)
        XCTAssertEqual(volumes[127].entries[0].packedSize, 99_999_900)
        XCTAssertEqual(volumes[128].entries[0].dataOffset, 101)
        XCTAssertEqual(volumes[128].entries[0].packedSize, 99_999_899)
        XCTAssertEqual(volumes[128].volumeNumber, 128)
        XCTAssertEqual(volumes[199], last)
    }

    func testARar4SetKeepsItsHeadersTheSameSize() throws {
        let (first, second, last, _) = set(.rar4, count: 10)
        let volumes = try XCTUnwrap(UsenetReleaseResolver.predictRarVolumes(first: first, second: second, last: last, count: 10, name: fileName))
        XCTAssertEqual(Set(volumes[1..<9].map { $0.entries[0].dataOffset }), [100])
    }

    func testASetWhosePartsDontAddUpIsReadWhole() {
        let (first, second, last, _) = set(.rar5, count: 20)
        XCTAssertNil(UsenetReleaseResolver.predictRarVolumes(first: first, second: second, last: last, count: 21, name: fileName))
        var shorter = last
        shorter.entries[0].packedSize -= 1
        XCTAssertNil(UsenetReleaseResolver.predictRarVolumes(first: first, second: second, last: shorter, count: 20, name: fileName))
    }

    func testOnlyASingleFileSetInOrderIsWorkedOut() {
        let (first, second, last, _) = set(.rar5, count: 20)
        var twoFiles = second
        twoFiles.entries.append(entry(packed: 10, offset: 5, from: false, next: false))
        XCTAssertNil(UsenetReleaseResolver.predictRarVolumes(first: first, second: twoFiles, last: last, count: 20, name: fileName))
        var outOfOrder = last
        outOfOrder.volumeNumber = 7
        XCTAssertNil(UsenetReleaseResolver.predictRarVolumes(first: first, second: second, last: outOfOrder, count: 20, name: fileName))
        XCTAssertNil(UsenetReleaseResolver.predictRarVolumes(first: first, second: second, last: last, count: 20, name: "Other.mkv"))
    }

    func testAnArrivingVolumeIsCheckedAgainstWhatWasWorkedOut() throws {
        let (first, second, last, _) = set(.rar5, count: 200)
        let volumes = try XCTUnwrap(UsenetReleaseResolver.predictRarVolumes(first: first, second: second, last: last, count: 200, name: fileName))
        XCTAssertTrue(UsenetReleaseResolver.sameLayout(volumes[150], volumes[150]))
        var moved = volumes[150]
        moved.entries[0].dataOffset += 1
        XCTAssertFalse(UsenetReleaseResolver.sameLayout(moved, volumes[150]))
        XCTAssertFalse(UsenetReleaseResolver.sameLayout(nil, volumes[150]))
    }

    func testRar5NumbersTakeOneByteMoreEverySevenBits() {
        XCTAssertEqual(UsenetReleaseResolver.vintWidth(1), 1)
        XCTAssertEqual(UsenetReleaseResolver.vintWidth(127), 1)
        XCTAssertEqual(UsenetReleaseResolver.vintWidth(128), 2)
        XCTAssertEqual(UsenetReleaseResolver.vintWidth(16_383), 2)
        XCTAssertEqual(UsenetReleaseResolver.vintWidth(16_384), 3)
    }

    func testAPlaceholderHasTheSecondVolumesSizesAndNoBytes() {
        var header = UsenetYEncHeader()
        header.size = 100_000_000
        let template = UsenetYEncSegment(data: Data(count: 768_000), header: header, declaredPartSize: 768_000,
                                         declaredCRC: nil, computedCRC: 0, crcMatches: true, fileOffset: 0)
        let placeholder = UsenetReleaseResolver.placeholderHead(like: template)
        XCTAssertTrue(placeholder.data.isEmpty)
        XCTAssertEqual(placeholder.header.size, 100_000_000)
        XCTAssertEqual(placeholder.declaredPartSize, 768_000)
    }
}
