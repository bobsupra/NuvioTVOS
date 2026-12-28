import CoreGraphics
import Foundation

/// Gets a subtitle track's ASS header ready for libass, and remembers it: the player asks four times
/// a second, and reading through a header with many styles or fonts takes tens of milliseconds.
struct ASSHeaderResolver {
    private struct Entry {
        let header: String
        let sourceSize: CGSize
        let resolved: String
    }

    /// The primary and the secondary subtitles'.
    private var entries: [Entry] = []

    mutating func resolved(_ header: String, sourceSize: CGSize) -> String {
        if let known = entries.first(where: { $0.sourceSize == sourceSize && $0.header == header }) { return known.resolved }
        let resolved = Self.resolve(header, sourceSize: sourceSize)
        entries = [Entry(header: header, sourceSize: sourceSize, resolved: resolved)] + entries.prefix(1)
        return resolved
    }

    /// CodecPrivate occasionally omits PlayRes, which leaves libass on its
    /// legacy 384×288 canvas and scales authored font sizes too large at 1080p.
    static func resolve(_ header: String, sourceSize: CGSize) -> String {
        let cleanHeader = header.replacingOccurrences(of: "\0", with: "")
        let lines = cleanHeader.split(whereSeparator: \.isNewline)
        func declaredPlayRes(_ key: String) -> Double? {
            for line in lines {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.lowercased().hasPrefix(key.lowercased() + ":"),
                      let value = Double(trimmed.dropFirst(key.count + 1).trimmingCharacters(in: .whitespacesAndNewlines)),
                      value.isFinite, value > 0 else { continue }
                return value
            }
            return nil
        }
        let declaredX = declaredPlayRes("PlayResX")
        let declaredY = declaredPlayRes("PlayResY")
        let sourceAspect = sourceSize.width / sourceSize.height
        let playResX = Int((declaredX ?? declaredY.map { $0 * sourceAspect } ?? sourceSize.width).rounded())
        let playResY = Int((declaredY ?? declaredX.map { $0 / sourceAspect } ?? sourceSize.height).rounded())
        let needsPlayResX = declaredX == nil
        let needsPlayResY = declaredY == nil
        guard needsPlayResX || needsPlayResY else { return cleanHeader }

        var additions = ""
        if needsPlayResX { additions += "\nPlayResX: \(playResX)" }
        if needsPlayResY { additions += "\nPlayResY: \(playResY)" }
        if let marker = cleanHeader.range(of: "[Script Info]", options: .caseInsensitive) {
            var result = cleanHeader
            result.insert(contentsOf: additions, at: marker.upperBound)
            return result
        }
        return "[Script Info]\nScriptType: v4.00+\nPlayResX: \(playResX)\nPlayResY: \(playResY)\n\n\(cleanHeader)"
    }
}
