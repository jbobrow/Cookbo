import Foundation

/// Reads a recipe written as text: an AI assistant's reply, a note, a
/// Markdown file, or one of Cookbo's own exported `.md` files.
///
/// Markdown gets its own pass first: headings name the sections, lists hold
/// the ingredients and steps, and `###` names an ingredient group. Text with
/// no recognised section heading goes to the caption parser, as a PDF's text
/// does. Nothing here reaches the network, and the result never carries an
/// image: a recipe from outside the app must not make Cookbo fetch anything.
enum RecipeTextImporter {

    typealias ParsedRecipe = RecipeParserCore.ParsedRecipe
    typealias IngredientGroup = RecipeParserCore.ParsedIngredientGroup

    /// The longest text one import reads.
    static let maxLength = 100_000

    /// What to ask an AI assistant so it writes a recipe in the format this
    /// reads. The app's Copy Prompt button, cookbo.app/assistants and
    /// cookbo.app/llms.txt all give these words; a test keeps them the same.
    static let assistantPrompt = "Write this recipe as Markdown for Cookbo. Use a # title, then ## Ingredients as a bulleted list and ## Directions as a numbered list. Add Prep: and Cook: lines if times are given, and ## Notes for anything else. Copy amounts exactly as written. Reply with only the recipe."

    enum ImportError: LocalizedError, Equatable {
        case empty
        case tooLong
        case noRecipe

        var errorDescription: String? {
            switch self {
            case .empty:
                return "There's no text to read."
            case .tooLong:
                return "This is too long to be one recipe."
            case .noRecipe:
                return "Couldn't find ingredients or steps in this text."
            }
        }
    }

    // MARK: - Entry point

    static func importRecipe(fromText text: String, fallbackTitle: String = "") throws -> ParsedRecipe {
        let text = normalized(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ImportError.empty }
        guard text.count <= maxLength else { throw ImportError.tooLong }

        // A chat reply that fences the recipe in a code block: read only the block.
        let lines = text.components(separatedBy: "\n")
        let parts = fencedBlocks(in: lines).lazy
            .map { read(withoutChat($0)) }
            .first(where: \.hasRecipe)
            ?? read(withoutChat(lines.filter { !isFence($0) }))

        guard parts.hasRecipe else { throw ImportError.noRecipe }

        let fallbackTitle = fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = parts.title.isEmpty ? (fallbackTitle.isEmpty ? "Untitled Recipe" : fallbackTitle) : parts.title
        return ParsedRecipe(
            title: title,
            ingredientGroups: parts.ingredientGroups,
            directions: parts.directions,
            sourceURL: parts.sourceURL,
            imageURL: nil,
            prepDuration: parts.prepDuration,
            cookDuration: parts.cookDuration,
            notes: parts.notesText
        )
    }

    // MARK: - What a read finds

    private struct Parts {
        var title = ""
        var ingredientGroups: [IngredientGroup] = []
        var directions: [String] = []
        /// Blocks of notes in reading order, joined by a blank line.
        var notes: [String] = []
        var sourceURL = ""
        var prepDuration: TimeInterval = 0
        var cookDuration: TimeInterval = 0

        var hasRecipe: Bool { !ingredientGroups.isEmpty || !directions.isEmpty }

        var notesText: String {
            notes.joined(separator: "\n\n")
                .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        mutating func addNote(_ text: String) {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { notes.append(text) }
        }

        /// A `Prep:`, `Cook:` or `Source:` line.
        mutating func apply(_ meta: Meta) {
            switch meta {
            case .prep(let seconds): prepDuration = seconds
            case .cook(let seconds): cookDuration = seconds
            case .source(let value):
                if let url = RecipeTextImporter.webAddress(in: value) {
                    sourceURL = url
                } else {
                    addNote("Source: \(RecipeTextImporter.plain(value))")
                }
            }
        }
    }

    private struct FrontMatter {
        var title = ""
        var sourceURL = ""
        var prepDuration: TimeInterval = 0
        var cookDuration: TimeInterval = 0
    }

    /// Front matter, then the Markdown pass or the loose-text fallback.
    /// Front matter fills in only what the text itself leaves out.
    private static func read(_ lines: [String]) -> Parts {
        var lines = lines
        var front = FrontMatter()
        if let (frontMatter, body) = splitFrontMatter(lines) {
            front = frontMatter
            lines = body
        }

        var parts = lines.contains(where: { sectionHeading($0) != nil })
            ? readMarkdown(lines, frontTitle: front.title)
            : readLoose(lines)

        if parts.title.isEmpty { parts.title = front.title }
        if parts.sourceURL.isEmpty { parts.sourceURL = front.sourceURL }
        if parts.prepDuration == 0 { parts.prepDuration = front.prepDuration }
        if parts.cookDuration == 0 { parts.cookDuration = front.cookDuration }
        return parts
    }

    // MARK: - Chat wrapping

    /// Lines that read as the assistant talking rather than the recipe:
    /// "Here's the recipe:", "Sure!", "Let me know if you'd like…".
    private static let chatLine = regex(
        #"^(?:(?:sure|of course|certainly|absolutely|okay|ok|great|got it|no problem|happy to help)\s*[!,.:]"#
        + #"|(?:here(?:'s|’s| is| are)|below is|i(?:'ve|’ve| have)? (?:transcribed|written|formatted|converted|put|extracted|pulled|typed)"#
        + #"|i hope|hope (?:you|this|that|it)|let me know|enjoy|happy (?:cooking|baking)|feel free|would you like"#
        + #"|do you want|want me to|if you(?:'d|’d| would)? like|bon app[eé]tit)\b)"#
    )

    private static func isChat(_ line: String) -> Bool {
        matches(chatLine, plain(line))
    }

    /// Drops chat before the first heading and after the last section.
    private static func withoutChat(_ lines: [String]) -> [String] {
        var lines = lines

        // After the end: chat, rules and blank lines, from the bottom up.
        while let last = lines.last, isBlank(last) || isRule(last) || isChat(last) {
            lines.removeLast()
        }

        // Before the first heading: every chat line. With no heading, only
        // the chat that opens the text.
        if let firstHeading = lines.firstIndex(where: { atxHeading($0) != nil || sectionHeading($0) != nil }) {
            let head = lines[..<firstHeading].filter { !isChat($0) }
            lines = Array(head) + lines[firstHeading...]
        } else {
            while let first = lines.first, isBlank(first) || isChat(first) {
                lines.removeFirst()
            }
        }

        while let first = lines.first, isBlank(first) { lines.removeFirst() }
        return lines
    }

    private static let fence = regex(#"^\s*(`{3,}|~{3,})"#)

    private static func isFence(_ line: String) -> Bool {
        matches(fence, line)
    }

    /// The bodies of fenced code blocks, in order. A block left open runs to the end.
    private static func fencedBlocks(in lines: [String]) -> [[String]] {
        var blocks: [[String]] = []
        var current: [String]?
        var marker: Character = "`"
        var markerLength = 0

        for line in lines {
            if current != nil {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.count >= markerLength, trimmed.allSatisfy({ $0 == marker }) {
                    blocks.append(current!)
                    current = nil
                } else {
                    current!.append(line)
                }
            } else if let opening = capture(fence, line)?[1] {
                marker = opening.first!
                markerLength = opening.count
                current = []
            }
        }
        if let open = current { blocks.append(open) }
        return blocks
    }

    // MARK: - Front matter

    private static let frontMatterKey = regex(#"^\s*([A-Za-z][\w-]*)\s*:\s*(.*)$"#)

    /// `---` fenced `key: value` lines at the top. Only the title, times and
    /// source are read; Cookbo's own keys (id, rating, dates, category,
    /// image) belong to the copy it came from.
    private static func splitFrontMatter(_ lines: [String]) -> (FrontMatter, [String])? {
        guard let first = lines.first, first.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.indices.dropFirst().first(where: { lines[$0].trimmingCharacters(in: .whitespaces) == "---" })
        else { return nil }

        let body = lines[1..<end]
        let isYAML: (String) -> Bool = { line in
            isBlank(line) || matches(frontMatterKey, line) || line.trimmingCharacters(in: .whitespaces).hasPrefix("- ")
        }
        guard body.contains(where: { matches(frontMatterKey, $0) }), body.allSatisfy(isYAML) else { return nil }

        var front = FrontMatter()
        for line in body {
            guard !line.hasPrefix(" "), let groups = capture(frontMatterKey, line) else { continue }
            let value = unquoted(groups[2])
            switch groups[1].lowercased() {
            case "title": front.title = value
            case "sourceurl": front.sourceURL = webAddress(in: value) ?? ""
            case "prepduration": front.prepDuration = duration(value)
            case "cookduration": front.cookDuration = duration(value)
            default: break
            }
        }
        return (front, Array(lines[(end + 1)...]))
    }

    private static func unquoted(_ value: String) -> String {
        var value = value.trimmingCharacters(in: .whitespaces)
        for quote in ["\"", "'"] where value.count >= 2 && value.hasPrefix(quote) && value.hasSuffix(quote) {
            value = String(value.dropFirst().dropLast())
            if quote == "\"" { value = value.replacingOccurrences(of: "\\\"", with: "\"") }
        }
        return value
    }

    // MARK: - Headings

    private enum Section: Equatable {
        case ingredients, directions, notes
    }

    private static let atx = regex(#"^\s{0,3}(#{1,6})\s+(.*?)(?:\s+#+)?\s*$"#)
    private static let boldOnly = regex(#"^\s*(?:\*\*|__)([^*_]+?)(?:\*\*|__)\s*:?\s*$"#)
    private static let colonOnly = regex(#"^\s*([^\s:\-*+•#\[][^:]{0,47}):\s*$"#)

    /// `## Ingredients` → (2, "Ingredients").
    private static func atxHeading(_ line: String) -> (level: Int, text: String)? {
        guard let groups = capture(atx, line) else { return nil }
        return (groups[1].count, plain(groups[2]))
    }

    /// `**Batter**` or `**For the batter:**` → "Batter", "For the batter".
    private static func boldHeading(_ line: String) -> String? {
        guard let inner = capture(boldOnly, line)?[1] else { return nil }
        return inner.trimmingCharacters(in: CharacterSet(charactersIn: ": ")).nonEmpty
    }

    /// `To serve:` → "To serve". Not a list item.
    private static func colonHeading(_ line: String) -> String? {
        capture(colonOnly, line)?[1].trimmingCharacters(in: .whitespaces).nonEmpty
    }

    /// The section a heading names, without regard to case, emoji,
    /// punctuation or a parenthetical: "Ingredients (serves 4)" → ingredients.
    private static func section(named name: String) -> Section? {
        let key = name.lowercased()
            .replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        switch key {
        case "ingredients", "ingredient":
            return .ingredients
        case "directions", "direction", "instructions", "instruction", "method", "steps", "preparation":
            return .directions
        case "notes", "note", "about", "tips", "tip", "description":
            return .notes
        default:
            return nil
        }
    }

    /// A line that opens a known section, in any of the three heading forms,
    /// with the level of a `#` heading.
    private static func sectionHeading(_ line: String) -> (section: Section, level: Int?, name: String)? {
        if let heading = atxHeading(line) {
            return section(named: heading.text).map { ($0, heading.level, heading.text) }
        }
        if let name = boldHeading(line) ?? colonHeading(line) {
            return section(named: name).map { ($0, nil, name) }
        }
        return nil
    }

    private static let headingYield = regex(#"\(\s*((?:serves|servings?|makes|yields?)\b[^)]*?)\s*\)"#)

    /// The yield a heading carries: "Ingredients (serves 4)" → "Serves 4".
    private static func yield(inHeading name: String) -> String? {
        guard let inner = capture(headingYield, name)?[1], !inner.isEmpty else { return nil }
        return inner.prefix(1).uppercased() + inner.dropFirst()
    }

    // MARK: - Times and source

    private enum Meta {
        case prep(TimeInterval)
        case cook(TimeInterval)
        case source(String)
    }

    private static let timeLine = regex(#"^(prep(?:aration)?|cook(?:ing)?)(?:\s+time)?\s*:\s*(.+)$"#)
    private static let sourceLine = regex(#"^source\s*:\s*(.+)$"#)

    /// `Prep: 10 minutes`, `**Cook time:** 1 hr`, `- Source: https://…`.
    private static func meta(_ line: String) -> Meta? {
        let item = strippingListMarker(line).text
        if let groups = capture(timeLine, plain(item)) {
            let seconds = duration(groups[2])
            guard seconds > 0 else { return nil }
            return groups[1].lowercased().hasPrefix("prep") ? .prep(seconds) : .cook(seconds)
        }
        // A source keeps its link, so `[Site](https://…)` still gives the address.
        let unbolded = item.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
        if let value = capture(sourceLine, unbolded)?[1].trimmingCharacters(in: .whitespaces), !value.isEmpty {
            return .source(value)
        }
        return nil
    }

    private static let metaSeparator = regex(#"\s+[|·•]\s+|;\s+"#)

    /// The times and source on a line, and what's left of it once they're
    /// taken: "Serves 4 · Prep: 10 min · Cook: 15 min" leaves "Serves 4".
    private static func takingMeta(from line: String) -> (metas: [Meta], rest: String) {
        let pieces = replacing(metaSeparator, in: line, with: "\u{1F}").components(separatedBy: "\u{1F}")
        guard pieces.count > 1 else {
            return meta(line).map { ([$0], "") } ?? ([], line)
        }
        var metas: [Meta] = []
        var rest: [String] = []
        for piece in pieces {
            if let meta = meta(piece) { metas.append(meta) } else { rest.append(piece) }
        }
        return (metas, metas.isEmpty ? line : rest.joined(separator: " · "))
    }

    private static let durationPart = regex(#"(\d+(?:[.,]\d+)?)\s*(hours?|hrs?|h|minutes?|mins?|m)(?![a-z])"#)

    /// "10 minutes", "1 hr 15 min", "1h15m", "PT15M" or a bare number of minutes.
    /// A range such as "10–15 minutes" reads as its upper end.
    static func duration(_ text: String) -> TimeInterval {
        let text = text.trimmingCharacters(in: .whitespaces)
        if text.uppercased().hasPrefix("PT") {
            return RecipeParserCore.parseISO8601Duration(text.uppercased())
        }
        var seconds: TimeInterval = 0
        let range = NSRange(text.startIndex..., in: text)
        for match in durationPart.matches(in: text, range: range) {
            guard let numberRange = Range(match.range(at: 1), in: text),
                  let unitRange = Range(match.range(at: 2), in: text),
                  let number = Double(text[numberRange].replacingOccurrences(of: ",", with: ".")) else { continue }
            seconds += number * (text[unitRange].lowercased().hasPrefix("h") ? 3600 : 60)
        }
        if seconds == 0, let minutes = Double(text) {
            seconds = minutes * 60
        }
        return seconds
    }

    private static let webAddressPattern = regex(#"https?://[^\s<>()\[\]"]+"#)

    /// The first web address in the text, without trailing punctuation.
    private static func webAddress(in text: String) -> String? {
        guard let found = capture(webAddressPattern, text)?[0] else { return nil }
        return found.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?'"))
    }

    // MARK: - Markdown pass

    private enum Mode: Equatable {
        case preamble
        case known(Section)
        /// A section with a heading the importer doesn't know, kept in Notes.
        case other(String)
    }

    private static func readMarkdown(_ lines: [String], frontTitle: String) -> Parts {
        var parts = Parts()
        var mode = Mode.preamble
        /// The `#` level of the heading that opened the current section;
        /// a deeper heading names a group inside it.
        var sectionLevel: Int?

        var preamble: [String] = []
        var groupName = ""
        var groupItems: [String] = []
        var step: String?
        var stepLabel: String?
        var noteLines: [String] = []

        func flushGroup() {
            if !groupItems.isEmpty {
                parts.ingredientGroups.append(IngredientGroup(name: groupName, ingredients: groupItems))
            }
            groupItems = []
            groupName = ""
        }

        func flushStep() {
            defer { step = nil }
            guard let current = step else { return }
            let text = plain(current)
            guard !text.isEmpty else { return }
            if let label = stepLabel {
                parts.directions.append("\(label): \(text)")
                stepLabel = nil
            } else {
                parts.directions.append(text)
            }
        }

        func flushNotes() {
            let body = noteLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            noteLines = []
            guard !body.isEmpty else { return }
            if case .other(let heading) = mode {
                parts.addNote("\(heading)\n\(body)")
            } else {
                parts.addNote(body)
            }
        }

        /// The title, if no heading gave one, then the rest as a description.
        func flushPreamble() {
            var lines = preamble
            preamble = []
            if parts.title.isEmpty, frontTitle.isEmpty, !lines.isEmpty {
                parts.title = lines.removeFirst()
            }
            parts.addNote(lines.joined(separator: "\n"))
        }

        func enter(_ newMode: Mode, level: Int?) {
            switch mode {
            case .preamble: flushPreamble()
            case .known(.ingredients): flushGroup()
            case .known(.directions): flushStep(); stepLabel = nil
            case .known(.notes), .other: flushNotes()
            }
            mode = newMode
            sectionLevel = level
        }

        for rawLine in lines {
            let line = isRule(rawLine) ? "" : rawLine

            if let heading = sectionHeading(line) {
                enter(.known(heading.section), level: heading.level)
                if let yield = yield(inHeading: heading.name) { parts.addNote(yield) }
                continue
            }

            if let heading = atxHeading(line) {
                let isSubheading = heading.level > (sectionLevel ?? 2)
                switch mode {
                case .preamble where parts.title.isEmpty:
                    parts.title = heading.text
                case .known(.ingredients) where isSubheading:
                    flushGroup()
                    groupName = heading.text
                case .known(.directions) where isSubheading:
                    flushStep()
                    stepLabel = heading.text
                case .known(.notes) where isSubheading, .other where isSubheading:
                    noteLines.append(heading.text)
                default:
                    enter(.other(heading.text), level: heading.level)
                }
                continue
            }

            switch mode {
            case .preamble:
                let (metas, rest) = takingMeta(from: line)
                metas.forEach { parts.apply($0) }
                if !isBlank(rest) { preamble.append(plain(rest)) }

            case .known(.ingredients):
                guard !isBlank(line) else { continue }
                let item = strippingListMarker(line)
                if !item.isListItem, let name = boldHeading(line) ?? colonHeading(line) {
                    flushGroup()
                    groupName = name
                } else if !item.isListItem, line.hasPrefix("  "), !groupItems.isEmpty {
                    // An indented line under an item continues it.
                    groupItems[groupItems.count - 1] += " " + plain(item.text)
                } else if let text = plain(item.text).nonEmpty {
                    groupItems.append(text)
                }

            case .known(.directions):
                if isBlank(line) {
                    // A blank line ends a step, unless it follows a bare "**Step 1**".
                    if let current = step, !current.isEmpty { flushStep() }
                    continue
                }
                let item = strippingStepMarker(line)
                if item.isStep {
                    flushStep()
                    step = item.text
                } else if let label = boldHeading(line) {
                    flushStep()
                    stepLabel = label
                } else if let current = step {
                    // A wrapped line joins the step above it.
                    step = current.isEmpty ? item.text : current + " " + item.text
                } else if line.hasPrefix("  "), let last = parts.directions.indices.last {
                    parts.directions[last] += " " + plain(item.text)
                } else {
                    step = item.text
                }

            case .known(.notes), .other:
                noteLines.append(line.trimmingCharacters(in: .whitespaces))
            }
        }
        enter(.preamble, level: nil)
        return parts
    }

    // MARK: - List markers

    private static let listMarker = regex(#"^\s*(?:[-*+•·▪–]|\d{1,3}[.)])\s+"#)
    private static let checkbox = regex(#"^\[[ xX]\]\s*"#)
    private static let boldStep = regex(#"^(?:\*\*|__)\s*(?:step\s*)?\d+\s*[:.)\-–—]?\s*(?:\*\*|__)\s*[:.\-–—]?\s*"#)
    private static let plainStep = regex(#"^step\s*\d+\s*(?:[:.)\-–—]\s*|$)"#)

    /// `- [ ] 1 cup flour` → "1 cup flour". Bullets, checkboxes and `1.` / `1)`.
    private static func strippingListMarker(_ line: String) -> (text: String, isListItem: Bool) {
        var text = line.trimmingCharacters(in: .whitespaces)
        var isListItem = false
        for pattern in [listMarker, checkbox] {
            if let stripped = removingPrefix(pattern, from: text) {
                text = stripped
                isListItem = true
            }
        }
        return (text, isListItem)
    }

    /// `- [ ] **Step 1:** Whisk` → "Whisk". Also `1.`, `1)`, `Step 1:` and bullets.
    private static func strippingStepMarker(_ line: String) -> (text: String, isStep: Bool) {
        var (text, isStep) = strippingListMarker(line)
        for pattern in [boldStep, plainStep] {
            if let stripped = removingPrefix(pattern, from: text) {
                text = stripped
                isStep = true
            }
        }
        return (text.trimmingCharacters(in: .whitespaces), isStep)
    }

    // MARK: - Loose text

    private static let headingMarks = regex(#"^\s{0,3}#{1,6}\s+"#)
    private static let checkboxAfterBullet = regex(#"^(\s*(?:[-*+•]\s+)?)\[[ xX]\]\s*"#)

    /// Text with no recognised heading: drop the Markdown marks and let the
    /// caption parser sort it, as a PDF's text is sorted.
    private static func readLoose(_ lines: [String]) -> Parts {
        var parts = Parts()
        var text: [String] = []
        for line in lines {
            let (metas, rest) = takingMeta(from: line)
            metas.forEach { parts.apply($0) }
            if !metas.isEmpty && isBlank(rest) { continue }
            var line = replacing(headingMarks, in: rest, with: "")
            line = replacing(checkboxAfterBullet, in: line, with: "$1")
            text.append(isRule(line) ? "" : plain(line))
        }

        let parsed = RecipeParserCore.parseInstagramCaption(text.joined(separator: "\n"))
        parts.title = parsed.title
        parts.ingredientGroups = parsed.ingredientGroups
        parts.directions = parsed.directions
        parts.notes.insert(parsed.notes, at: 0)
        parts.notes.removeAll { $0.isEmpty }
        if parts.prepDuration == 0 { parts.prepDuration = parsed.prepDuration }
        if parts.cookDuration == 0 { parts.cookDuration = parsed.cookDuration }
        return parts
    }

    // MARK: - Text helpers

    private static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    private static func isBlank(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static let rule = regex(#"^\s*([-*_])(?:\s*\1){2,}\s*$"#)

    /// `---`, `***` or `___` on a line of its own.
    private static func isRule(_ line: String) -> Bool {
        matches(rule, line)
    }

    private static let link = regex(#"\[([^\]]+)\]\([^)]*\)"#)
    private static let italic = regex(#"(?<![\w*])\*(?![\s*])([^*\n]+?)(?<![\s*])\*(?![\w*])"#)

    /// Inline Markdown off a line: links to their text, bold, italics and
    /// code marks dropped. A lone `*` stays: it points at a footnote.
    private static func plain(_ text: String) -> String {
        var text = replacing(link, in: text, with: "$1")
        text = text.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
        text = replacing(italic, in: text, with: "$1")
        return text.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Regular expressions

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // The patterns are fixed, so a bad one is a programming error caught by the tests.
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// The whole match, then each group; a group that took no part is "".
    private static func capture(_ regex: NSRegularExpression, _ text: String) -> [String]? {
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }

    /// The text after a match at its start, or nil when the pattern doesn't open it.
    private static func removingPrefix(_ regex: NSRegularExpression, from text: String) -> String? {
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.range.location == 0, let range = Range(match.range, in: text) else { return nil }
        return String(text[range.upperBound...])
    }

    private static func replacing(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
