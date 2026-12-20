import Foundation

/// Pure-Swift template engine matching Android's `DebridStreamTemplateEngine`.
/// Supports:
/// - Placeholders: `{stream.resolution}`, `{service.shortName}`
/// - Transforms: `{stream.title::title}`, `{stream.encode::upper}`, `{stream.languages::lower}`,
///   `{stream.size::bytes}`, `{stream.visualTags::join(" • ")}`, `{stream.filename::replace(".","-")}`
/// - Conditionals: `{service.cached[Instant||Uncached]}`, `{stream.resolution::exists[4K||SD]}`,
///   `{stream.size::>1000000000[Large||Small]}`, combined with `and` / `or`.
enum DebridStreamTemplateEngine {
    static func render(_ template: String, values: [String: Any?]) -> String {
        guard !template.isEmpty else { return "" }
        var out = ""
        let chars = Array(template)
        var index = 0
        while index < chars.count {
            guard chars[index] == "{" else {
                out.append(chars[index])
                index += 1
                continue
            }
            guard let end = findPlaceholderEnd(chars, from: index + 1) else {
                out.append(contentsOf: chars[index...])
                break
            }
            let expression = String(chars[(index + 1)..<end])
            out.append(renderExpression(expression, values: values))
            index = end + 1
        }
        return out
    }

    static func renderNameAndDescription(
        nameTemplate: String,
        descriptionTemplate: String,
        values: [String: Any?]
    ) -> (name: String, description: String) {
        let name = render(nameTemplate, values: values)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let description = render(descriptionTemplate, values: values)
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return (name, description)
    }

    /// Builds template field dictionary for a tvOS `NuvioStream` + optional debrid provider metadata.
    static func values(
        for stream: NuvioStream,
        providerShortName: String,
        providerName: String,
        cached: Bool?
    ) -> [String: Any?] {
        let tags = StreamQualityTags.parse(stream: stream)
        let resolution: String? = {
            if tags.resolution >= 2160 { return "4K" }
            if tags.resolution >= 1440 { return "1440p" }
            if tags.resolution >= 1080 { return "1080p" }
            if tags.resolution >= 720 { return "720p" }
            if tags.resolution > 0 { return "\(tags.resolution)p" }
            return nil
        }()
        var visualTags: [String] = []
        if tags.isDolbyVision { visualTags.append("DV") }
        if tags.isHDR { visualTags.append("HDR") }
        if tags.isFEL { visualTags.append("FEL") }
        if tags.isMEL { visualTags.append("MEL") }
        if tags.isHEVC { visualTags.append("HEVC") }
        if tags.isAV1 { visualTags.append("AV1") }
        if tags.isAVC { visualTags.append("AVC") }
        let audioTags = tags.isAtmos ? ["Atmos"] : []
        let sizeBytes = stream.videoSize
        let isUsenet = UsenetStreamSpec.isUsenetURL(stream.url)
        let streamType = isUsenet ? "Usenet" : (cached != nil ? "Debrid" : (stream.infoHash != nil ? "p2p" : "HTTP"))
        let filename = stream.filename ?? stream.description

        return [
            "stream.title": stream.filename ?? stream.name,
            "stream.name": stream.name,
            "stream.resolution": resolution,
            "stream.visualTags": visualTags,
            "stream.audioTags": audioTags,
            "stream.size": sizeBytes,
            "stream.filename": filename,
            "stream.type": streamType,
            "service.cached": cached,
            "service.shortName": providerShortName,
            "service.name": providerName,
            "addon.name": stream.addonName,
        ]
    }

    // MARK: - Expression evaluation

    private static func renderExpression(_ expression: String, values: [String: Any?]) -> String {
        if let bracket = findTopLevelChar(expression, target: "["), expression.hasSuffix("]") {
            let condition = String(expression[..<bracket])
            let innerStart = expression.index(after: bracket)
            let innerEnd = expression.index(before: expression.endIndex)
            let branches = parseBranches(String(expression[innerStart..<innerEnd]))
            let selected = evaluateCondition(condition, values: values) ? branches.0 : branches.1
            return render(selected, values: values)
        }

        let tokens = splitOps(expression)
        guard let first = tokens.first else { return "" }
        var value: Any? = values[first] ?? nil
        for op in tokens.dropFirst() {
            value = applyTransform(value, op: op)
        }
        return valueToText(value)
    }

    private static func evaluateCondition(_ expression: String, values: [String: Any?]) -> Bool {
        let tokens = splitOps(expression).filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return false }

        var groups: [[Bool]] = []
        var currentGroup: [Bool] = []
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            if token == "or" {
                groups.append(currentGroup)
                currentGroup = []
                index += 1
            } else if token == "and" {
                index += 1
            } else {
                let field = token
                index += 1
                var ops: [String] = []
                while index < tokens.count,
                      tokens[index] != "and",
                      tokens[index] != "or",
                      !isFieldPath(tokens[index]) {
                    ops.append(tokens[index])
                    index += 1
                }
                let value = values[field] ?? nil
                currentGroup.append(evaluateSingleCondition(value, ops: ops))
            }
        }
        groups.append(currentGroup)
        return groups.contains { !$0.isEmpty && $0.allSatisfy { $0 } }
    }

    private static func evaluateSingleCondition(_ value: Any?, ops: [String]) -> Bool {
        guard !ops.isEmpty else { return isTruthy(value) }
        var result = false
        var hasResult = false
        for op in ops {
            if op == "exists" {
                result = exists(value)
                hasResult = true
            } else if op == "istrue" {
                result = hasResult ? result : (asBool(value) == true)
                hasResult = true
            } else if op == "isfalse" {
                result = hasResult ? !result : (asBool(value) == false)
                hasResult = true
            } else if op.hasPrefix("~=") {
                result = containsText(value, target: unquote(String(op.dropFirst(2))))
                hasResult = true
            } else if op.hasPrefix("~") {
                result = containsText(value, target: unquote(String(op.dropFirst(1))))
                hasResult = true
            } else if op.hasPrefix("=") {
                result = equalsText(value, target: unquote(String(op.dropFirst(1))))
                hasResult = true
            } else if op.hasPrefix(">="), let left = asNumber(value), let right = Double(op.dropFirst(2)) {
                result = left >= right
                hasResult = true
            } else if op.hasPrefix("<="), let left = asNumber(value), let right = Double(op.dropFirst(2)) {
                result = left <= right
                hasResult = true
            } else if op.hasPrefix(">"), let left = asNumber(value), let right = Double(op.dropFirst(1)) {
                result = left > right
                hasResult = true
            } else if op.hasPrefix("<"), let left = asNumber(value), let right = Double(op.dropFirst(1)) {
                result = left < right
                hasResult = true
            }
        }
        return result
    }

    private static func applyTransform(_ value: Any?, op: String) -> Any? {
        switch op {
        case "title":
            return valueToText(value).capitalized
        case "lower":
            return valueToText(value).lowercased()
        case "upper":
            return valueToText(value).uppercased()
        case "bytes":
            guard let bytes = asNumber(value) else { return "" }
            return formatBytes(bytes)
        default:
            if op.hasPrefix("join(") {
                let separator = parseArgs(op).first ?? ", "
                if let list = value as? [Any?] {
                    return list.map { valueToText($0) }.filter { !$0.isEmpty }.joined(separator: separator)
                }
                if let list = value as? [String] {
                    return list.filter { !$0.isEmpty }.joined(separator: separator)
                }
                return valueToText(value)
            }
            if op.hasPrefix("replace(") {
                let args = parseArgs(op)
                guard args.count >= 2 else { return valueToText(value) }
                return valueToText(value).replacingOccurrences(of: args[0], with: args[1])
            }
            return value
        }
    }

    // MARK: - Helpers

    private static func findPlaceholderEnd(_ chars: [Character], from start: Int) -> Int? {
        var quote: Character?
        var depth = 0
        var index = start
        while index < chars.count {
            let c = chars[index]
            if let q = quote {
                if c == q && (index == 0 || chars[index - 1] != "\\") {
                    quote = nil
                }
            } else {
                if c == "'" || c == "\"" {
                    quote = c
                } else if c == "{" {
                    depth += 1
                } else if c == "}" {
                    if depth == 0 { return index }
                    depth -= 1
                }
            }
            index += 1
        }
        return nil
    }

    private static func findTopLevelChar(_ text: String, target: Character) -> String.Index? {
        var quote: Character?
        var braceDepth = 0
        var index = text.startIndex
        while index < text.endIndex {
            let c = text[index]
            if let q = quote {
                if c == q { quote = nil }
            } else {
                if c == "'" || c == "\"" { quote = c }
                else if c == "{" { braceDepth += 1 }
                else if c == "}" { braceDepth = max(0, braceDepth - 1) }
                else if c == target && braceDepth == 0 { return index }
            }
            index = text.index(after: index)
        }
        return nil
    }

    private static func parseBranches(_ text: String) -> (String, String) {
        var quote: Character?
        var braceDepth = 0
        let chars = Array(text)
        var i = 0
        while i + 1 < chars.count {
            let c = chars[i]
            if let q = quote {
                if c == q { quote = nil }
            } else {
                if c == "'" || c == "\"" { quote = c }
                else if c == "{" { braceDepth += 1 }
                else if c == "}" { braceDepth = max(0, braceDepth - 1) }
                else if c == "|" && chars[i + 1] == "|" && braceDepth == 0 {
                    return (String(chars[..<i]), String(chars[(i + 2)...]))
                }
            }
            i += 1
        }
        return (text, "")
    }

    private static func splitOps(_ expression: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character?
        var parenDepth = 0
        let chars = Array(expression)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                current.append(c)
                if c == q { quote = nil }
            } else {
                if c == "'" || c == "\"" {
                    quote = c
                    current.append(c)
                } else if c == "(" {
                    parenDepth += 1
                    current.append(c)
                } else if c == ")" {
                    parenDepth = max(0, parenDepth - 1)
                    current.append(c)
                } else if c == ":" && i + 1 < chars.count && chars[i + 1] == ":" && parenDepth == 0 {
                    result.append(current.trimmingCharacters(in: .whitespaces))
                    current = ""
                    i += 1
                } else {
                    current.append(c)
                }
            }
            i += 1
        }
        if !current.isEmpty {
            result.append(current.trimmingCharacters(in: .whitespaces))
        }
        return result
    }

    private static func parseArgs(_ op: String) -> [String] {
        guard let open = op.firstIndex(of: "("), let close = op.lastIndex(of: ")"), open < close else {
            return []
        }
        let inner = String(op[op.index(after: open)..<close])
        var args: [String] = []
        var current = ""
        var quote: Character?
        var wasQuoted = false
        for c in inner {
            if let q = quote {
                if c == q { quote = nil }
                else { current.append(c) }
            } else {
                if c == "'" || c == "\"" {
                    quote = c
                    wasQuoted = true
                } else if c == "," {
                    args.append(wasQuoted ? current : current.trimmingCharacters(in: .whitespaces))
                    current = ""
                    wasQuoted = false
                } else {
                    current.append(c)
                }
            }
        }
        let last = wasQuoted ? current : current.trimmingCharacters(in: .whitespaces)
        if !last.isEmpty || !args.isEmpty {
            args.append(last)
        }
        return args
    }

    private static func unquote(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2,
              let first = trimmed.first,
              let last = trimmed.last,
              (first == "\"" && last == "\"") || (first == "'" && last == "'") else {
            return trimmed
        }
        return String(trimmed.dropFirst().dropLast())
    }

    private static func isFieldPath(_ token: String) -> Bool {
        token.contains(".") && !token.hasPrefix("'") && !token.hasPrefix("\"")
    }

    private static func exists(_ value: Any?) -> Bool {
        guard let value else { return false }
        if let text = value as? String { return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if let array = value as? [Any] { return !array.isEmpty }
        if let array = value as? [String] { return !array.isEmpty }
        return true
    }

    private static func isTruthy(_ value: Any?) -> Bool {
        if let bool = asBool(value) { return bool }
        if let number = asNumber(value) { return number != 0 }
        return exists(value)
    }

    private static func asBool(_ value: Any?) -> Bool? {
        if let bool = value as? Bool { return bool }
        if let text = value as? String {
            switch text.lowercased() {
            case "true": return true
            case "false": return false
            default: return nil
            }
        }
        return nil
    }

    private static func asNumber(_ value: Any?) -> Double? {
        if let int = value as? Int { return Double(int) }
        if let int64 = value as? Int64 { return Double(int64) }
        if let double = value as? Double { return double }
        if let text = value as? String { return Double(text) }
        return nil
    }

    private static func valueToText(_ value: Any?) -> String {
        guard let value else { return "" }
        if let string = value as? String { return string }
        if let bool = value as? Bool { return bool ? "true" : "false" }
        if let int = value as? Int { return String(int) }
        if let int64 = value as? Int64 { return String(int64) }
        if let double = value as? Double { return double.rounded() == double ? String(Int64(double)) : String(double) }
        if let array = value as? [String] { return array.joined(separator: ", ") }
        return String(describing: value)
    }

    private static func containsText(_ value: Any?, target: String) -> Bool {
        guard !target.isEmpty else { return false }
        if let array = value as? [String] {
            return array.contains { $0.localizedCaseInsensitiveContains(target) }
        }
        return valueToText(value).localizedCaseInsensitiveContains(target)
    }

    private static func equalsText(_ value: Any?, target: String) -> Bool {
        if let array = value as? [String] {
            return array.contains { $0.caseInsensitiveCompare(target) == .orderedSame }
        }
        return valueToText(value).caseInsensitiveCompare(target) == .orderedSame
    }

    private static func formatBytes(_ bytes: Double) -> String {
        let absBytes = abs(bytes)
        if absBytes >= 1_073_741_824 {
            return String(format: "%.2f GB", bytes / 1_073_741_824)
        }
        if absBytes >= 1_048_576 {
            return String(format: "%.0f MB", bytes / 1_048_576)
        }
        if absBytes >= 1_024 {
            return String(format: "%.0f KB", bytes / 1_024)
        }
        return String(format: "%.0f B", bytes)
    }
}
