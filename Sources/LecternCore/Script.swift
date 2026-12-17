import Foundation
import NaturalLanguage

/// Eine Zeile in Lectern: ein Satz plus die Überschrift, unter der er steht (z. B. wer spricht).
public struct Cue: Equatable, Sendable {
    public var text: String
    public var section: String

    public init(text: String, section: String = "") {
        self.text = text
        self.section = section
    }

    /// Wer spricht: die Überschrift bis zum ersten Komma („Anna, nach dem Vorspann“ → „Anna“).
    public var speaker: String {
        section.split(separator: ",", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    /// Die Wörter so, wie sie angezeigt werden. Der Abgleich mit der Sprache arbeitet auf denselben Indizes.
    public var words: [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }
}

/// Skriptformat (UTF-8, .txt oder .md):
/// - Jeder Satz wird eine eigene Zeile.
/// - Eine leere Zeile beginnt einen neuen Absatz; Zeilenumbrüche innerhalb eines Absatzes zählen nicht.
/// - Zeilen, die mit # anfangen, sind Überschriften (z. B. „# Anna“). Sie werden nicht vorgelesen,
///   sondern klein über den folgenden Sätzen angezeigt.
public enum ScriptParser {
    public static func parse(_ raw: String) -> [Cue] {
        var cues: [Cue] = []
        var section = ""
        var paragraph: [String] = []

        func flush() {
            let text = paragraph.joined(separator: " ")
            paragraph = []
            for sentence in sentences(in: text) {
                cues.append(Cue(text: sentence, section: section))
            }
        }

        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                flush()
                section = trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
            } else if trimmed.isEmpty {
                flush()
            } else {
                // shortcut: entfernt nur Markdown-Sternchen (fett/kursiv), andere Markdown-Zeichen bleiben stehen.
                paragraph.append(trimmed.replacingOccurrences(of: "*", with: ""))
            }
        }
        flush()
        return cues
    }

    static func sentences(in text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var result: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let sentence = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty { result.append(sentence) }
            return true
        }
        return mergeOrdinals(result)
    }

    /// NLTokenizer trennt deutsche Ordnungszahlen wie „im 17. Jahrhundert“ manchmal ab. Ein „Satz“, der nur
    /// mit einer Zahl und Punkt endet, wird deshalb wieder mit dem nächsten verbunden.
    private static func mergeOrdinals(_ parts: [String]) -> [String] {
        var merged: [String] = []
        for part in parts {
            if let last = merged.last, endsWithOrdinal(last) {
                merged[merged.count - 1] = last + " " + part
            } else {
                merged.append(part)
            }
        }
        return merged
    }

    private static func endsWithOrdinal(_ s: String) -> Bool {
        guard s.hasSuffix("."), let lastWord = s.split(separator: " ").last else { return false }
        let digits = lastWord.dropLast()
        return !digits.isEmpty && digits.allSatisfy(\.isNumber) && digits.count <= 2
    }

    /// Sprache des Skripts für die Spracherkennung, z. B. "de" oder "en".
    public static func language(of cues: [Cue]) -> String? {
        let sample = cues.prefix(40).map(\.text).joined(separator: " ")
        return NLLanguageRecognizer.dominantLanguage(for: sample)?.rawValue
    }
}
