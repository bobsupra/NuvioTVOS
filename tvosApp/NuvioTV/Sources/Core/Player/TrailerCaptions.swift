import Foundation

/// One line of a trailer's YouTube captions, as the fullscreen trailer draws it.
struct TrailerCaptionCue: Equatable, Sendable {
    let start: Double
    let end: Double
    let text: String
}

/// YouTube captions for the fullscreen trailer: AVPlayer can't take a sidecar WebVTT file,
/// so the trailer fetches the track and draws its lines over the video itself.
enum TrailerCaptions {
    /// The cues of a WebVTT file, in order. Styling and the word timings of auto-generated
    /// tracks (`<00:00:01.000><c> word</c>`) are dropped, and so are cues with no text.
    static func cues(fromWebVTT text: String) -> [TrailerCaptionCue] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var cues: [TrailerCaptionCue] = []
        for block in normalized.components(separatedBy: "\n\n") {
            let lines = block.components(separatedBy: "\n")
            guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }),
                  case let (start, end)? = timing(lines[timingIndex]),
                  end > start else { continue }
            let textLines = lines[(timingIndex + 1)...]
                .map { plainText($0) }
                .filter { !$0.isEmpty }
            guard !textLines.isEmpty else { continue }
            cues.append(TrailerCaptionCue(start: start, end: end, text: textLines.joined(separator: "\n")))
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// The text on screen at `time`: every cue that covers it, one under the other.
    static func text(at time: Double, in cues: [TrailerCaptionCue]) -> String? {
        let lines = cues.filter { $0.start <= time && time < $0.end }.map(\.text)
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// Fetches and parses a caption track; no cues when the request or the file fails.
    static func load(from url: URL, session: URLSession = .shared) async -> [TrailerCaptionCue] {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        guard case let (data, response)? = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode,
              let text = String(data: data, encoding: .utf8),
              text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("WEBVTT") else { return [] }
        return cues(fromWebVTT: text)
    }

    /// `00:01:02.345 --> 00:01:04.000 align:start position:0%`, as seconds.
    private static func timing(_ line: String) -> (Double, Double)? {
        let parts = line.components(separatedBy: "-->")
        guard parts.count == 2,
              let start = seconds(parts[0].trimmingCharacters(in: .whitespaces)),
              let endField = parts[1].trimmingCharacters(in: .whitespaces).split(separator: " ").first,
              let end = seconds(String(endField)) else { return nil }
        return (start, end)
    }

    /// `HH:MM:SS.mmm` or `MM:SS.mmm` (a comma is taken for the dot).
    private static func seconds(_ field: String) -> Double? {
        let units = field.replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard (2...3).contains(units.count) else { return nil }
        var total = 0.0
        for unit in units {
            guard let value = Double(unit), value >= 0 else { return nil }
            total = total * 60 + value
        }
        return total
    }

    private static let tag = try! NSRegularExpression(pattern: "<[^>]*>")
    private static let entities: [(String, String)] = [
        ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&amp;", "&")
    ]

    private static func plainText(_ line: String) -> String {
        var text = tag.stringByReplacingMatches(
            in: line, range: NSRange(line.startIndex..., in: line), withTemplate: ""
        )
        for (entity, character) in entities {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        return text.trimmingCharacters(in: .whitespaces)
    }
}
