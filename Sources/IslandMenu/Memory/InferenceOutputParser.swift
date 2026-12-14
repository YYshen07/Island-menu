import Foundation

/// Resilient parser for local LLM JSON card outputs, tolerating common quantized-model formatting quirks.
enum InferenceOutputParser {
    static func stripThinking(_ text: String) -> String {
        var out = text.replacingOccurrences(
            of: #"(?is)<think>[\s\S]*?</think>"#,
            with: "",
            options: .regularExpression
        )
        // Some chat templates prefill `<think>` so the completion only emits a closing `</think>`.
        if let range = out.range(of: "</think>", options: [.caseInsensitive, .backwards]) {
            out = String(out[range.upperBound...])
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parseCards(
        rawText: String,
        finishReason: String?,
        validIndices: Set<Int>,
        allowedMergeIds: Set<String>
    ) throws -> [ParsedCardDraft] {
        if finishReason == "length" {
            throw LocalInferenceError.outputTruncated
        }
        for candidate in candidateJSONStrings(from: rawText) {
            guard let jsonValue = parseJSONValue(candidate) else { continue }
            let drafts = extractDrafts(
                from: jsonValue,
                validIndices: validIndices,
                allowedMergeIds: allowedMergeIds
            )
            if !drafts.isEmpty { return drafts }
        }
        throw LocalInferenceError.invalidOutput
    }

    /// Merges multiple drafts from different image chunks that target the same `merge_with_id`.
    static func coalesceMergedDrafts(_ drafts: [ParsedCardDraft]) -> [ParsedCardDraft] {
        var result: [ParsedCardDraft] = []
        var mergeIndexById: [String: Int] = [:]
        for draft in drafts {
            if let mid = draft.mergeWithId, let existingIdx = mergeIndexById[mid] {
                let prev = result[existingIdx]
                let combinedIndices = Array(NSOrderedSet(array: prev.sourceIndices + draft.sourceIndices)) as? [Int]
                    ?? (prev.sourceIndices + draft.sourceIndices)
                let combinedSummary = prev.summary == draft.summary ? prev.summary : "\(prev.summary)\n\(draft.summary)"
                result[existingIdx] = ParsedCardDraft(
                    mergeWithId: mid,
                    sourceIndices: combinedIndices,
                    title: draft.title.isEmpty ? prev.title : draft.title,
                    summary: combinedSummary,
                    schedules: prev.schedules + draft.schedules,
                    hasSensitive: prev.hasSensitive || draft.hasSensitive
                )
            } else {
                if let mid = draft.mergeWithId { mergeIndexById[mid] = result.count }
                result.append(draft)
            }
        }
        return result
    }

    // MARK: - Candidate Extraction & JSON Repair

    private static func candidateJSONStrings(from rawText: String) -> [String] {
        let cleaned = stripThinking(rawText)
        guard !cleaned.isEmpty else { return [] }
        var candidates: [String] = []
        var seen: Set<String> = []

        func appendUnique(_ s: String) {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                candidates.append(trimmed)
            }
        }

        // 1. Prefer fenced ```json ... ``` blocks first.
        if let regex = try? NSRegularExpression(pattern: #"(?is)```(?:json)?\s*([\s\S]*?)```"#) {
            let ns = cleaned as NSString
            for match in regex.matches(in: cleaned, range: NSRange(location: 0, length: ns.length)) {
                if match.numberOfRanges > 1 {
                    appendUnique(ns.substring(with: match.range(at: 1)))
                }
            }
        }

        // 2. Scan all balanced top-level `{...}` and `[...]` slices in the unfenced text.
        let unfenced = cleaned
            .replacingOccurrences(of: #"(?i)```(?:json)?\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        appendUnique(unfenced)
        for slice in scanBalancedContainers(unfenced) {
            appendUnique(slice)
        }
        return candidates
    }

    private static func scanBalancedContainers(_ text: String) -> [String] {
        let chars = Array(text.unicodeScalars)
        var results: [String] = []
        var idx = 0
        while idx < chars.count {
            let ch = chars[idx]
            if ch == "{" || ch == "[" {
                if let end = findBalancedEnd(chars, from: idx, open: ch, close: ch == "{" ? "}" : "]") {
                    results.append(String(String.UnicodeScalarView(chars[idx...end])))
                    idx = end + 1
                    continue
                }
            }
            idx += 1
        }
        return results
    }

    private static func findBalancedEnd(
        _ chars: [UnicodeScalar],
        from start: Int,
        open: UnicodeScalar,
        close: UnicodeScalar
    ) -> Int? {
        var depth = 0
        var inString = false
        var escaped = false
        for idx in start..<chars.count {
            let ch = chars[idx]
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
            } else {
                if ch == "\"" { inString = true }
                else if ch == open { depth += 1 }
                else if ch == close {
                    depth -= 1
                    if depth == 0 { return idx }
                }
            }
        }
        return nil
    }

    private static func parseJSONValue(_ raw: String) -> Any? {
        if let data = raw.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) {
            return obj
        }
        let repaired = repairCommonJSONIssues(raw)
        if repaired != raw,
           let data = repaired.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) {
            return obj
        }
        return nil
    }

    /// Escapes raw newlines/tabs inside JSON strings and strips trailing commas before `}` or `]`.
    private static func repairCommonJSONIssues(_ raw: String) -> String {
        let chars = Array(raw.unicodeScalars)
        var out: [UnicodeScalar] = []
        out.reserveCapacity(chars.count + 16)
        var inString = false
        var escaped = false
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if inString {
                if escaped {
                    out.append(ch); escaped = false
                } else if ch == "\\" {
                    out.append(ch); escaped = true
                } else if ch == "\"" {
                    out.append(ch); inString = false
                } else if ch == "\n" {
                    out.append("\\"); out.append("n")
                } else if ch == "\r" {
                    out.append("\\"); out.append("r")
                } else if ch == "\t" {
                    out.append("\\"); out.append("t")
                } else {
                    out.append(ch)
                }
            } else {
                if ch == "\"" {
                    out.append(ch); inString = true
                } else if ch == ",", isTrailingComma(chars, after: i) {
                    // Drop trailing comma before `}` or `]`.
                } else {
                    out.append(ch)
                }
            }
            i += 1
        }
        return String(String.UnicodeScalarView(out))
    }

    private static func isTrailingComma(_ chars: [UnicodeScalar], after commaIndex: Int) -> Bool {
        var j = commaIndex + 1
        while j < chars.count {
            let c = chars[j]
            if c == " " || c == "\t" || c == "\n" || c == "\r" {
                j += 1
                continue
            }
            return c == "}" || c == "]"
        }
        return false
    }

    // MARK: - Card Mapping

    private static func extractDrafts(
        from jsonValue: Any,
        validIndices: Set<Int>,
        allowedMergeIds: Set<String>
    ) -> [ParsedCardDraft] {
        if let dict = jsonValue as? [String: Any] {
            if let list = dict["cards"] as? [[String: Any]] {
                return list.compactMap {
                    parseSingleCard($0, validIndices: validIndices, allowedMergeIds: allowedMergeIds, isSingleCard: list.count == 1)
                }
            }
            if let singleCard = dict["cards"] as? [String: Any],
               let parsed = parseSingleCard(singleCard, validIndices: validIndices, allowedMergeIds: allowedMergeIds, isSingleCard: true) {
                return [parsed]
            }
            if let single = parseSingleCard(dict, validIndices: validIndices, allowedMergeIds: allowedMergeIds, isSingleCard: true) {
                return [single]
            }
            return []
        }
        if let list = jsonValue as? [[String: Any]] {
            return list.compactMap {
                parseSingleCard($0, validIndices: validIndices, allowedMergeIds: allowedMergeIds, isSingleCard: list.count == 1)
            }
        }
        return []
    }

    private static func parseSingleCard(
        _ dict: [String: Any],
        validIndices: Set<Int>,
        allowedMergeIds: Set<String>,
        isSingleCard: Bool
    ) -> ParsedCardDraft? {
        let summary = parseSummary(dict)
        guard !summary.isEmpty else { return nil }
        let rawMerge = ((dict["merge_with_id"] ?? dict["mergeWithId"]) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let validMerge = rawMerge.flatMap { allowedMergeIds.contains($0) ? $0 : nil }
        let indices = parseSourceIndices(dict, validIndices: validIndices, isSingleCard: isSingleCard)
        guard !indices.isEmpty else { return nil }
        let title = (dict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let schedules = parseSchedules(dict["schedules"] as? [[String: Any]] ?? [])
        let sensitive = parseBool(dict["has_sensitive"] ?? dict["hasSensitive"])
        return ParsedCardDraft(
            mergeWithId: validMerge,
            sourceIndices: indices,
            title: title,
            summary: summary,
            schedules: schedules,
            hasSensitive: sensitive
        )
    }

    private static func parseSummary(_ dict: [String: Any]) -> String {
        let raw = dict["summary"] ?? dict["content"] ?? dict["points"]
        if let s = raw as? String {
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let arr = raw as? [Any] {
            let lines = arr.compactMap { elem -> String? in
                guard let s = (elem as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
                if s.hasPrefix("-") || s.hasPrefix("*") || s.hasPrefix("•") { return s }
                return "- \(s)"
            }
            return lines.joined(separator: "\n")
        }
        return ""
    }

    private static func parseSourceIndices(_ dict: [String: Any], validIndices: Set<Int>, isSingleCard: Bool) -> [Int] {
        let rawField = dict["source_indices"] ?? dict["sourceIndices"]
        var parsed: [Int] = []
        if let arr = rawField as? [Any] {
            parsed = arr.compactMap(parseIntValue)
        } else if let single = rawField.flatMap(parseIntValue) {
            parsed = [single]
        }
        var filtered = parsed.filter { validIndices.contains($0) }
        if filtered.isEmpty, !parsed.isEmpty {
            let shifted = parsed.map { $0 + 1 }.filter { validIndices.contains($0) }
            if !shifted.isEmpty { filtered = shifted }
        }
        if filtered.isEmpty, (validIndices.count == 1 || isSingleCard) {
            filtered = validIndices.sorted()
        }
        return Array(NSOrderedSet(array: filtered)) as? [Int] ?? filtered
    }

    private static func parseIntValue(_ value: Any) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String {
            let digits = s.trimmingCharacters(in: CharacterSet.decimalDigits.inverted)
            return Int(digits)
        }
        return nil
    }

    private static func parseBool(_ value: Any?) -> Bool {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        if let s = value as? String { return s.lowercased() == "true" }
        return false
    }

    private static func parseSchedules(_ rawSchedules: [[String: Any]]) -> [ParsedScheduleDraft] {
        rawSchedules.map { sc in
            ParsedScheduleDraft(
                title: sc["title"] as? String,
                timeText: (sc["timeText"] ?? sc["time_text"]) as? String,
                startIso: (sc["startIso"] ?? sc["start_iso"]) as? String,
                endIso: (sc["endIso"] ?? sc["end_iso"]) as? String,
                allDay: (sc["allDay"] ?? sc["all_day"]).map { parseBool($0) },
                location: sc["location"] as? String,
                notes: sc["notes"] as? String
            )
        }
    }
}
