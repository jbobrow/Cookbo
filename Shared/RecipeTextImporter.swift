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

    /// A cookbook page that names its ingredients inside its steps, read as
    /// one, or nil. For text from a PDF, which otherwise goes to the caption
    /// parser; the title is empty when the page shows none.
    static func wovenRecipe(fromText text: String) -> ParsedRecipe? {
        let lines = normalized(text).components(separatedBy: "\n")
        guard !lines.contains(where: { sectionHeading($0) != nil }),
              let parts = readWoven(lines), parts.hasRecipe else { return nil }
        return ParsedRecipe(
            title: parts.title,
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

        let bare = allowsBareHeadings(lines)
        var parts = lines.contains(where: { sectionHeading($0, bare: bare) != nil })
            ? readMarkdown(lines, frontTitle: front.title, bare: bare)
            : readWoven(lines) ?? readLoose(lines)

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

    /// The label ChatGPT puts over a block of writing, copied with the reply.
    private static let blockLabel = regex(#"^(?:writing|document)$"#)

    private static func isChat(_ line: String) -> Bool {
        matches(chatLine, plain(line)) || matches(blockLabel, plain(line))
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
    /// with the level of a `#` heading. With `bare`, a line that is only a
    /// section's name counts too: "Ingredients", "INSTRUCTIONS".
    private static func sectionHeading(_ line: String, bare: Bool = false) -> (section: Section, level: Int?, name: String)? {
        if let heading = atxHeading(line) {
            return section(named: heading.text).map { ($0, heading.level, heading.text) }
        }
        if let name = boldHeading(line) ?? colonHeading(line) {
            return section(named: name).map { ($0, nil, name) }
        }
        if bare, !strippingListMarker(line).isListItem {
            let name = plain(line)
            if name.count <= 40 { return section(named: name).map { ($0, nil, name) } }
        }
        return nil
    }

    private static let bullet = regex(#"^\s*[-*+•▪–]\s+\S"#)

    /// Bare headings are trusted only in text that lists with bullets, as an
    /// assistant's copied reply does. Plain text without them goes to the
    /// caption parser, which reads its bare headings itself.
    private static func allowsBareHeadings(_ lines: [String]) -> Bool {
        lines.contains { matches(bullet, $0) }
    }

    /// A short line that names something rather than says it: no closing
    /// full stop, question mark or comma.
    private static func isTitleLike(_ text: String, maxWords: Int, allowingExclamation: Bool = false) -> Bool {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard let last = text.last else { return false }
        if ".?,;".contains(last) || (last == "!" && !allowingExclamation) { return false }
        return text.split(whereSeparator: \.isWhitespace).count <= maxWords
    }

    private static let servingHeading = regex(#"^serving\s+(?:suggestions?|ideas?)$"#)

    /// A line that is only a heading for notes: "Notes", "Tips", "Serving Ideas".
    private static func isNotesHeading(_ line: String) -> Bool {
        let name = plain(line).trimmingCharacters(in: CharacterSet(charactersIn: ": "))
        return section(named: name) == .notes || matches(servingHeading, name)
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

    /// A time label: prep, or cook and bake, which both fill the cook time.
    private static let timeLabel = #"(?:prep(?:aration)?|cook(?:ing)?|bak(?:e|ing))(?:\s+time)?\s*:"#
    private static let timeLine = regex(#"^("# + timeLabel + #")\s*(.+)$"#)
    private static let sourceLine = regex(#"^source\s*:\s*(.+)$"#)

    /// `Prep: 10 minutes`, `**Cook time:** 1 hr`, `- Source: https://…`, and
    /// any text after a time: "Bake: 1 hour Cool before slicing" leaves
    /// "Cool before slicing".
    private static func meta(_ line: String) -> (meta: Meta, rest: String)? {
        let item = strippingListMarker(line).text
        if let groups = capture(timeLine, plain(item)) {
            let (time, rest) = splittingDuration(groups[2])
            let seconds = duration(time)
            guard seconds > 0 else { return nil }
            return (groups[1].lowercased().hasPrefix("prep") ? .prep(seconds) : .cook(seconds), rest)
        }
        // A source keeps its link, so `[Site](https://…)` still gives the address.
        let unbolded = item.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
        if let value = capture(sourceLine, unbolded)?[1].trimmingCharacters(in: .whitespaces), !value.isEmpty {
            return (.source(value), "")
        }
        return nil
    }

    /// Between pieces of a meta line: ` | `, ` · ` or `; `.
    private static let metaSeparator = regex(#"\s+[|·•]\s+|;\s+"#)
    /// The space before a second time on a line that opens with one, as in
    /// "Prep: 25 minutes Cook: 35 minutes". Not in a step such as
    /// "First bake: Cover with foil".
    private static let secondTime = regex(#"\s+(?="# + timeLabel + #")"#)

    /// The times and source on a line, and what's left of it once they're
    /// taken: "Serves 4 · Prep: 10 min · Cook: 15 min" leaves "Serves 4".
    private static func takingMeta(from line: String) -> (metas: [Meta], rest: String) {
        var separated = replacing(metaSeparator, in: line, with: "\u{1F}")
        if matches(timeLine, plain(strippingListMarker(line).text)) {
            separated = replacing(secondTime, in: separated, with: "\u{1F}")
        }
        var metas: [Meta] = []
        var rest: [String] = []
        for piece in separated.components(separatedBy: "\u{1F}") {
            if let (meta, leftover) = meta(piece) {
                metas.append(meta)
                if !leftover.isEmpty { rest.append(leftover) }
            } else {
                rest.append(piece)
            }
        }
        return (metas, metas.isEmpty ? line : rest.joined(separator: " · "))
    }

    private static let durationGap = regex(#"^[\s,]*(?:and|&|\+)?[\s,]*$"#)

    /// A time value split after its last duration: "50–60 minutes Preheat
    /// oven" → ("50–60 minutes", "Preheat oven"). "1 hr 15 min" stays whole.
    private static func splittingDuration(_ value: String) -> (time: String, rest: String) {
        let text = value as NSString
        var end = 0
        for match in durationPart.matches(in: value, range: NSRange(location: 0, length: text.length)) {
            if end > 0 {
                let gap = text.substring(with: NSRange(location: end, length: match.range.location - end))
                guard matches(durationGap, gap) else { break }
            }
            end = match.range.location + match.range.length
        }
        guard end > 0 else { return (value, "") }
        return (text.substring(to: end), text.substring(from: end).trimmingCharacters(in: .whitespaces))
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

    private static func readMarkdown(_ lines: [String], frontTitle: String, bare: Bool) -> Parts {
        let lines = lines.map { isRule($0) ? "" : $0 }
        var parts = Parts()
        var mode = Mode.preamble
        /// The `#` level of the heading that opened the current section;
        /// a deeper heading names a group inside it.
        var sectionLevel: Int?

        var preamble: [String] = []
        var groupName = ""
        var groupItems: [String] = []
        var table: TableColumns?
        var step: String?
        var stepLabel: String?
        /// The current step opened with a marker: `1.`, `- ` or `**Step 1**`.
        var stepHadMarker = false
        /// This section's steps are numbered.
        var sawNumberedStep = false
        var noteLines: [String] = []

        func heading(_ line: String) -> (section: Section, level: Int?, name: String)? {
            sectionHeading(line, bare: bare)
        }

        func nextLine(after index: Int) -> String? {
            lines[(index + 1)...].first { !isBlank($0) }
        }

        /// Whether a numbered step comes later in the same section.
        var numberedStepAhead = [Bool](repeating: false, count: lines.count)
        var ahead = false
        for index in lines.indices.reversed() {
            numberedStepAhead[index] = ahead
            if heading(lines[index]) != nil || (atxHeading(lines[index])?.level ?? 99) <= 2 {
                ahead = false
            } else if isNumberedStep(lines[index]) {
                ahead = true
            }
        }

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

        /// The title, if no heading gave one and the first line reads as a
        /// name rather than a sentence, then the rest as a description.
        func flushPreamble() {
            var lines = preamble
            preamble = []
            if parts.title.isEmpty, frontTitle.isEmpty, let first = lines.first,
               isTitleLike(first, maxWords: 12, allowingExclamation: true) {
                parts.title = first
                lines.removeFirst()
            }
            parts.addNote(lines.joined(separator: "\n"))
        }

        func enter(_ newMode: Mode, level: Int?) {
            switch mode {
            case .preamble: flushPreamble()
            case .known(.ingredients): flushGroup(); table = nil
            case .known(.directions): flushStep(); stepLabel = nil; sawNumberedStep = false
            case .known(.notes), .other: flushNotes()
            }
            mode = newMode
            sectionLevel = level
        }

        for (index, line) in lines.enumerated() {
            if let heading = heading(line) {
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
                guard !isBlank(line) else { table = nil; continue }
                if let cells = tableCells(line) {
                    if cells.allSatisfy({ isTableRule($0) }) { continue }
                    if table == nil, let next = nextLine(after: index), let rule = tableCells(next), rule.allSatisfy({ isTableRule($0) }) {
                        table = TableColumns(header: cells)
                        continue
                    }
                    let row = (table ?? TableColumns(header: [])).read(cells)
                    if let group = row.group, group != groupName {
                        flushGroup()
                        groupName = group
                    }
                    if let text = row.ingredient.nonEmpty { groupItems.append(text) }
                    continue
                }
                table = nil
                let item = strippingListMarker(line)
                if !item.isListItem, let name = boldHeading(line) ?? colonHeading(line) {
                    flushGroup()
                    groupName = name
                } else if !item.isListItem, line.hasPrefix("  "), !groupItems.isEmpty {
                    // An indented line under an item continues it.
                    groupItems[groupItems.count - 1] += " " + plain(item.text)
                } else if !item.isListItem, isTitleLike(plain(line), maxWords: 8),
                          let next = nextLine(after: index), matches(bullet, next) {
                    // "For the marinade" over a bulleted list names a group.
                    flushGroup()
                    groupName = plain(line)
                } else if let text = plain(item.text).nonEmpty {
                    groupItems.append(text)
                }

            case .known(.directions):
                if isBlank(line) {
                    // A blank line ends a step, unless it follows a bare "**Step 1**".
                    guard let current = step, !current.isEmpty else { continue }
                    if stepHadMarker, stepLabel == nil, isTitleLike(plain(current), maxWords: 10),
                       let next = nextLine(after: index), !strippingStepMarker(next).isStep,
                       heading(next) == nil, atxHeading(next) == nil, boldHeading(next) == nil {
                        // "1. Marinate the chicken", a blank line, then what to do:
                        // the short line names the step.
                        stepLabel = plain(current).trimmingCharacters(in: CharacterSet(charactersIn: ": "))
                        step = ""
                    } else {
                        flushStep()
                    }
                    continue
                }
                if isNumberedStep(line) { sawNumberedStep = true }
                let item = strippingStepMarker(line)
                if item.isStep {
                    flushStep()
                    step = item.text
                    stepHadMarker = true
                } else if let label = boldHeading(line) {
                    flushStep()
                    stepLabel = label
                } else if let current = step, current.isEmpty || stepHadMarker || !endsSentence(current) {
                    // A wrapped line, or the body under a marked step, joins the step above.
                    step = current.isEmpty ? item.text : current + " " + item.text
                } else if step == nil, line.hasPrefix("  "), let last = parts.directions.indices.last {
                    parts.directions[last] += " " + plain(item.text)
                } else if sawNumberedStep, !numberedStepAhead[index] {
                    // After the last numbered step: serving ideas, tips, a sign-off.
                    enter(.known(.notes), level: sectionLevel)
                    noteLines.append(line.trimmingCharacters(in: .whitespaces))
                } else if isTitleLike(plain(item.text), maxWords: 15),
                          let next = nextLine(after: index), isNumberedStep(next) {
                    // A line between numbered steps that names no step: a
                    // link's caption copied with the reply.
                    flushStep()
                } else {
                    flushStep()
                    step = item.text
                    stepHadMarker = false
                }

            case .known(.notes), .other:
                noteLines.append(line.trimmingCharacters(in: .whitespaces))
            }
        }
        enter(.preamble, level: nil)
        return parts
    }

    private static func endsSentence(_ text: String) -> Bool {
        guard let last = plain(text).last else { return false }
        return ".!?)".contains(last)
    }

    // MARK: - Tables

    /// `| 2 | Eggs |` → ["2", "Eggs"].
    private static func tableCells(_ line: String) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("|"), trimmed.count > 1 else { return nil }
        var cells = trimmed.dropFirst().components(separatedBy: "|")
        if trimmed.hasSuffix("|") { cells.removeLast() }
        return cells.map { plain($0) }
    }

    private static func isTableRule(_ cell: String) -> Bool {
        !cell.isEmpty && cell.allSatisfy { "-:".contains($0) }
    }

    /// Which columns of an ingredients table hold what, read from its header.
    private struct TableColumns {
        var amount: Int?
        var ingredient: Int?
        var group: Int?

        init(header: [String]) {
            for (column, name) in header.enumerated() {
                let name = name.lowercased()
                if amount == nil, ["amount", "quantity", "qty", "measure", "how much"].contains(where: name.contains) {
                    amount = column
                } else if ingredient == nil, ["ingredient", "item", "what"].contains(where: name.contains) {
                    ingredient = column
                } else if group == nil, ["category", "group", "component", "section", "part", "for"].contains(where: { name == $0 || name.hasPrefix($0 + " ") }) {
                    group = column
                }
            }
        }

        /// The amount, then the ingredient, then any other column; the group
        /// column names a group instead.
        func read(_ cells: [String]) -> (ingredient: String, group: String?) {
            func cell(_ column: Int?) -> String? {
                column.flatMap { cells.indices.contains($0) ? cells[$0].nonEmpty : nil }
            }
            let others = cells.indices
                .filter { $0 != amount && $0 != ingredient && $0 != group }
                .compactMap { cell($0) }
            let main = [cell(amount), cell(ingredient)].compactMap { $0 }.joined(separator: " ")
            let text = ([main.nonEmpty].compactMap { $0 } + others).joined(separator: ", ")
            return (text, cell(group))
        }
    }

    // MARK: - List markers

    private static let listMarker = regex(#"^\s*(?:[-*+•·▪–]|\d{1,3}[.)])\s+"#)
    private static let checkbox = regex(#"^\[[ xX]\]\s*"#)
    private static let boldStep = regex(#"^(?:\*\*|__)\s*(?:step\s*)?\d+\s*[:.)\-–—]?\s*(?:\*\*|__)\s*[:.\-–—]?\s*"#)
    private static let plainStep = regex(#"^step\s*\d+\s*(?:[:.)\-–—]\s*|$)"#)
    private static let numberedStep = regex(#"^\s*(?:\*\*|__)?\s*(?:step\s*\d+\b|\d{1,3}[.)](?=\s))"#)

    /// `1.`, `2)`, `Step 3:` or `**Step 4**`, not a bullet.
    private static func isNumberedStep(_ line: String) -> Bool {
        matches(numberedStep, line)
    }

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

    // MARK: - Woven text

    /// An amount opening a line: "2 cups", "1½ tbsp", "¾ cup", "3/4 cup", "2-3 cloves",
    /// and as a photo's text can read them, "I cup" for "1 cup" and "/ cup" for "¾ cup".
    private static let leadingAmount = regex(
        #"^\s*(?:[-*•▪]\s*)?(?:\d+(?:[.,/]\d+)?(?:\s*[-–]\s*\d+)?\s*[¼½¾⅓⅔⅛⅜⅝⅞]?|[\d/]*[¼½¾⅓⅔⅛⅜⅝⅞]|(?:[Il]|/)(?=\s+(?:cups?|tbsps?|tsps?|tablespoons?|teaspoons?|large|medium|small|cloves?|cans?|pounds?|lbs?|ounces?|oz|pinch|sticks?|slices?|heads?|bunch|handful)\b))\s*(?=[a-z("])"#
    )
    /// An amount and a unit: where a second ingredient starts on a line that runs two together.
    private static let amountWithUnit = regex(
        #"(?:\d+(?:[./]\d+)?\s*[¼½¾⅓⅔⅛]?|[¼½¾⅓⅔⅛])\s*(?:cups?|tablespoons?|teaspoons?|tbsps?|tsps?|cloves?|large|medium|small|oz|ounces?|lbs?|pounds?|grams?|g|kg|ml|liters?|cans?|pinch(?:es)?|dash(?:es)?|sticks?|slices?|bunch(?:es)?)\b"#
    )
    /// A verb that makes "…:" an instruction rather than a group name such as "For the sauce:".
    private static let instructionVerb = regex(
        #"\b(?:add|combine|mix|stir|whisk|place|put|blend|pulse|toss|saut[eé]|cook|heat|bring|beat|fold|pour|season|sprinkle|top|process|pur[eé]e|melt|simmer|boil|layer|spread|knead|soak|marinate|roast|bake|fry|grind|chop|mash|serve|garnish)\b"#
    )
    private static let pageNumber = regex(#"^\d{1,4}$"#)
    private static let pageFooter = regex(#"^(?:\d{1,4}\s+[\p{L}&' ]{1,30}|[\p{L}&' ]{1,30}\s+\d{1,4})$"#)
    /// "30 minutes", "1-2 hours", "350°": a time or temperature opening a line.
    private static let timeAmount = regex(#"^\s*\d+(?:\s*[-–]\s*\d+)?\s*(?:minutes?|mins?|hours?|hrs?|seconds?|secs?|°|degrees)"#)
    private static let noteLabel = regex(#"^([^:]{1,30}):\s"#)
    private static let noteLabelInside = regex(#"(?<=[.!?])\s+(?=(?-i:Serving\s+(?:[Ii]deas?|[Ss]uggestions?)|Notes?|Tips?|Variations?)\s*:\s)"#)

    private static func isIngredientLine(_ line: String) -> Bool {
        matches(leadingAmount, line)
    }

    /// Ends a clause, so the next line doesn't continue it.
    private static func endsClause(_ text: String) -> Bool {
        guard let last = text.last else { return true }
        return ".!?:;".contains(last)
    }

    /// "¾ cup onion, cut into crescents 3 cloves garlic, peeled" → two
    /// ingredients. Not inside brackets or after a word such as "about".
    private static func splittingRunTogether(_ line: String) -> [String] {
        let text = line as NSString
        let found = amountWithUnit.matches(in: line, range: NSRange(location: 0, length: text.length))
        guard found.count >= 2 else { return [line] }
        var pieces: [String] = []
        var start = 0
        for match in found where match.range.location > start {
            let before = text.substring(with: NSRange(location: start, length: match.range.location - start))
            let opened = before.filter { $0 == "(" }.count - before.filter { $0 == ")" }.count
            let lastWord = before.split(whereSeparator: \.isWhitespace).last?.lowercased() ?? ""
            guard opened <= 0, before.last?.isWhitespace == true,
                  !["about", "approx", "approximately", "plus", "or", "and", "to", "of", "x", "×"].contains(lastWord)
            else { continue }
            pieces.append(before.trimmingCharacters(in: .whitespaces))
            start = match.range.location
        }
        pieces.append(text.substring(from: start).trimmingCharacters(in: .whitespaces))
        return pieces.filter { !$0.isEmpty }
    }

    /// A cookbook page that names its ingredients inside its steps, as Live
    /// Text or a word-for-word copy gives it: "Place in food processor:", the
    /// ingredients, "Pulse until chopped. Add:", more ingredients. Each
    /// instruction becomes a step that lists the ingredients it names, and
    /// every ingredient goes in one list. Nil when the text isn't laid out so.
    private static func readWoven(_ lines: [String]) -> Parts? {
        // A line continues the one above it when it starts in lower case, or
        // when the one above is a sentence stopped mid-way and the line opens
        // with a time: "…bake at 350° for" over "30 minutes." Never an
        // ingredient: under a line the camera garbled, each would join the next.
        var joined: [String] = []
        for raw in lines where !isRule(raw) {
            let line = plain(raw)
            guard !line.isEmpty else { continue }
            if let last = joined.last, !endsClause(last),
               line.first?.isLowercase == true
                || (matches(timeAmount, line) && !isIngredientLine(last)
                    && last.split(whereSeparator: \.isWhitespace).count >= 8 && !last.contains(": ")) {
                joined[joined.count - 1] = last + " " + line
            } else {
                joined.append(line)
            }
        }
        // "…golden on top. Serving ideas: …" run onto one line starts the notes on their own.
        let units = joined
            .flatMap { replacing(noteLabelInside, in: $0, with: "\u{1F}").components(separatedBy: "\u{1F}") }
            .flatMap { isIngredientLine($0) ? splittingRunTogether($0) : [$0] }

        // Lines ending in ":" with ingredients under them; most must say what to do.
        let leadIns = units.indices.filter { index in
            units[index].hasSuffix(":") && !isIngredientLine(units[index])
                && units.indices.contains(index + 1) && isIngredientLine(units[index + 1])
        }
        let instructions = leadIns.filter { matches(instructionVerb, units[$0]) }
        guard leadIns.count >= 2, instructions.count * 2 > leadIns.count,
              units.filter({ isIngredientLine($0) }).count >= 3
        else { return nil }

        var parts = Parts()
        var steps: [String] = []

        // Before the first instruction: the title, a description, times and yield.
        // The title is the name-like line just above the first line that isn't
        // one, so whatever else the photo caught above it is left out.
        let preamble = Array(units[..<leadIns[0]])
        let firstDetail = preamble.firstIndex { endsSentence($0) || $0.contains(": ") } ?? preamble.count
        let titleIndex = (0..<firstDetail).last { isTitleLike(preamble[$0], maxWords: 8, allowingExclamation: true) && !isIngredientLine(preamble[$0]) }
        if let titleIndex {
            parts.title = String(preamble[titleIndex].drop { !$0.isLetter && !$0.isNumber })
        }
        for unit in preamble[((titleIndex ?? -1) + 1)...] {
            let (metas, rest) = takingMeta(from: unit)
            metas.forEach { parts.apply($0) }
            if isBlank(rest) { continue }
            if rest.lowercased().hasPrefix("preheat") { steps.append(rest) } else { parts.addNote(rest) }
        }

        // A page number and chapter at the foot of the page.
        var body = Array(units[leadIns[0]...])
        if let last = body.last, matches(pageFooter, last),
           last.first(where: \.isLetter)?.isUppercase == true,
           body.count < 2 || !isIngredientLine(body[body.count - 2]) {
            // "72 Vegetables" after the last step, not "2 Eggs" after another ingredient.
            body.removeLast()
        } else if let number = body.indices.suffix(2).last(where: { matches(pageNumber, body[$0]) }) {
            let chapter = body.indices.suffix(2).filter { $0 != number && isTitleLike(body[$0], maxWords: 3) }
            for index in ([number] + chapter).sorted(by: >) { body.remove(at: index) }
        }

        var ingredients: [String] = []
        var leadIn: String?
        var named: [String] = []
        var notes: [String] = []

        func flushLeadIn() {
            guard let text = leadIn else { return }
            steps.append(named.isEmpty ? text : text + " " + named.joined(separator: "; ") + ".")
            leadIn = nil
            named = []
        }

        /// The last step was the line just above, so a line it wraps onto can carry it on.
        var stepIsOpen = false
        for unit in body {
            if !notes.isEmpty {
                // Notes run to the end; a line that stops mid-sentence continues.
                if endsClause(notes[notes.count - 1]) { notes.append(unit) } else { notes[notes.count - 1] += " " + unit }
                continue
            }
            if leadIn != nil, isIngredientLine(unit)
                || (!endsClause(unit) && unit.split(whereSeparator: \.isWhitespace).count <= 6 && !matches(instructionVerb, unit)) {
                // An ingredient, or one without an amount: "Salt and pepper to taste".
                ingredients.append(unit)
                named.append(unit)
                continue
            }
            flushLeadIn()
            if isIngredientLine(unit) {
                ingredients.append(unit)
                stepIsOpen = false
            } else if isNotesHeading(unit) || capture(noteLabel, unit).map({ isNotesHeading($0[1]) }) == true {
                notes.append(unit)
            } else if unit.hasSuffix(":") {
                leadIn = unit
                stepIsOpen = false
            } else if stepIsOpen, let last = steps.last, !endsClause(last) {
                steps[steps.count - 1] += " " + unit
            } else {
                steps.append(unit)
                stepIsOpen = true
            }
        }
        flushLeadIn()

        parts.ingredientGroups = [IngredientGroup(name: "", ingredients: ingredients)]
        parts.directions = steps
        notes.forEach { parts.addNote($0) }
        return parts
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
        // A notes heading the caption parser kept as a step, such as "Serving
        // Suggestions": it and the steps after it are notes.
        if let start = parts.directions.firstIndex(where: { isNotesHeading($0) }) {
            parts.addNote(parts.directions[start...].joined(separator: "\n"))
            parts.directions.removeSubrange(start...)
        }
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
