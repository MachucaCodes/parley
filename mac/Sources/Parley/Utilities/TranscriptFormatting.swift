import Foundation
import NaturalLanguage

/// Whisper hands back voice-note transcripts as one unbroken wall of prose.
/// Break them into readable paragraphs at sentence boundaries so a two-minute
/// voice note doesn't render as a single 1,500-character blob.
enum TranscriptFormatting {
    /// Rough target size of one paragraph. A paragraph closes at the first
    /// sentence boundary after this many characters.
    private static let paragraphTargetChars = 280

    /// Hard ceiling: anything longer gets broken at clause boundaries even
    /// without sentence punctuation. Spoken Spanish transcripts routinely
    /// arrive as one 1,500-character comma-spliced run-on sentence, which
    /// sentence tokenization alone can't touch.
    private static let paragraphMaxChars = 420

    /// Bubbles ask for this on every redraw, and splitting needs a fresh
    /// sentence tokenizer each time; remember answers by their input text.
    /// NSCache is thread-safe.
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSArray> = {
        let cache = NSCache<NSString, NSArray>()
        cache.countLimit = 2_000
        return cache
    }()

    static func paragraphs(_ text: String) -> [String] {
        let key = text as NSString
        if let hit = cache.object(forKey: key) as? [String] { return hit }
        let result = computeParagraphs(text)
        cache.setObject(result as NSArray, forKey: key)
        return result
    }

    private static func computeParagraphs(_ text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // If the source already has line breaks, trust them.
        let base: [String]
        if trimmed.contains("\n") {
            base = trimmed
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        } else {
            base = sentenceParagraphs(trimmed)
        }
        return base.flatMap(splitRunOn)
    }

    /// Group sentences into ~target-sized paragraphs. NLTokenizer understands
    /// abbreviations ("Dr. Kim", "9:00 AM.") that a naive split-on-period
    /// would mangle.
    private static func sentenceParagraphs(_ trimmed: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = trimmed
        var sentences: [String] = []
        tokenizer.enumerateTokens(in: trimmed.startIndex..<trimmed.endIndex) { range, _ in
            let sentence = String(trimmed[range]).trimmingCharacters(in: .whitespaces)
            if !sentence.isEmpty { sentences.append(sentence) }
            return true
        }
        guard sentences.count > 1 else { return [trimmed] }

        var paragraphs: [String] = []
        var current: [String] = []
        var currentLength = 0
        for sentence in sentences {
            current.append(sentence)
            currentLength += sentence.count
            if currentLength >= paragraphTargetChars {
                paragraphs.append(current.joined(separator: " "))
                current = []
                currentLength = 0
            }
        }
        if !current.isEmpty {
            paragraphs.append(current.joined(separator: " "))
        }
        return paragraphs
    }

    /// Break an over-long paragraph that has no usable sentence boundaries at
    /// clause boundaries (", "), falling back to plain word wrapping. Chunks
    /// aim for the target size; trailing commas are dropped so a paragraph
    /// never ends with one.
    private static func splitRunOn(_ paragraph: String) -> [String] {
        guard paragraph.count > paragraphMaxChars else { return [paragraph] }

        let clauses = paragraph.components(separatedBy: ", ")
        guard clauses.count > 1 else { return wordWrap(paragraph) }

        var out: [String] = []
        var current: [String] = []
        var length = 0
        for clause in clauses {
            current.append(clause)
            length += clause.count + 2
            if length >= paragraphTargetChars {
                out.append(current.joined(separator: ", "))
                current = []
                length = 0
            }
        }
        if !current.isEmpty {
            out.append(current.joined(separator: ", "))
        }
        // A "clause" can itself be enormous when commas are sparse.
        let wrapped = out.flatMap { $0.count > paragraphMaxChars ? wordWrap($0) : [$0] }

        // Fold lone stubs into the preceding chunk — a 20-character
        // "paragraph" reads like a rendering glitch, not a break.
        var merged: [String] = []
        for chunk in wrapped {
            if chunk.count < 80, !merged.isEmpty {
                merged[merged.count - 1] += " " + chunk
            } else {
                merged.append(chunk)
            }
        }
        return merged
    }

    /// Last resort: split at word boundaries near the target size.
    private static func wordWrap(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        for word in text.split(separator: " ") {
            if current.isEmpty {
                current = String(word)
            } else if current.count + word.count + 1 > paragraphTargetChars {
                out.append(current)
                current = String(word)
            } else {
                current += " " + word
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }
}
