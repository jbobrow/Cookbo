import Foundation

/// A line of text read off a photo, with the other readings the text
/// recognizer offered for it.
nonisolated struct RecognizedLine: Equatable, Sendable {
    var text: String
    var alternatives: [String] = []
    /// The text's height as a share of the photo's, to tell the title apart.
    var height: Double = 0
    /// Read unclearly even after a second look, so what it says may be wrong.
    var isUnsure = false
}

/// What the on-device model wrote for one photographed page. Its wording is
/// never used as it stands: the assembler finds each part on the page and
/// keeps the page's words.
struct PhotoRecipeDraft: Equatable {
    struct Group: Equatable {
        var name: String
        var ingredients: [String]
    }

    var title = ""
    var servings = ""
    var prepTime = ""
    var cookTime = ""
    var ingredientGroups: [Group] = []
    var steps: [String] = []
    var notes: [String] = []
}

/// A recipe read from photos, and the ingredients and steps to check against
/// them: where the text recognizer wasn't sure of a fraction, where a line
/// couldn't be found on the page, or where an ingredient the model left out
/// was picked up from the page.
struct PhotoRecipe {
    var recipe: RecipeTextImporter.ParsedRecipe
    var toCheck: Set<String>
}

/// Puts a recipe together from the model's drafts and the text on the pages.
/// The model decides what is an ingredient, a step or a note; the words come
/// from the page, so nothing is reworded or made up along the way.
enum PhotoRecipeAssembler {

    // MARK: - Pages and drafts

    static func recipe(from pages: [(lines: [RecognizedLine], draft: PhotoRecipeDraft)]) -> PhotoRecipe {
        var title = ""
        var prep: TimeInterval = 0
        var cook: TimeInterval = 0
        var groups: [RecipeTextImporter.IngredientGroup] = []
        var steps: [String] = []
        var notes: [String] = []
        var toCheck = Set<String>()

        for (lines, draft) in pages {
            var page = Page(lines: lines)
            if title.isEmpty { title = cleanTitle(draft.title) }
            // Only a time the page labels as such, not one from inside a step
            if prep == 0 { prep = page.labeledTime(draft.prepTime, labels: ["prep"]) }
            if cook == 0 { cook = page.labeledTime(draft.cookTime, labels: ["cook", "bak"]) }
            if !draft.servings.isEmpty, page.contains(draft.servings) { notes.append(draft.servings) }

            // Ingredients first, so a step can't take their words
            var placed: [(position: Int, name: String, text: String, lines: ClosedRange<Int>?)] = []
            var pageNotes: [Found] = []
            for group in draft.ingredientGroups {
                // Substitutions, variations and tips the model filed as ingredients are notes
                if isNotesHeading(group.name) {
                    let found = group.ingredients.compactMap { page.find($0, kind: .note) }
                    if let first = found.first {
                        let text = ([group.name] + found.map(\.text)).joined(separator: "\n")
                        pageNotes.append(Found(text: text, toCheck: false, position: first.position))
                    }
                    continue
                }
                // A group name the model made up, such as "Main", isn't kept
                let name = page.hasLine(group.name) ? group.name : ""
                for ingredient in group.ingredients {
                    if let found = page.find(ingredient, kind: .ingredient) {
                        placed.append((found.position, name, found.text, found.lines))
                        if found.toCheck { toCheck.insert(found.text) }
                    } else if ingredient.split(whereSeparator: \.isWhitespace).count >= 8,
                              let found = page.find(ingredient, kind: .note) {
                        // A sentence of the introduction or a note, not an ingredient
                        pageNotes.append(found)
                    }
                }
            }
            var pageSteps: [Found] = []
            for step in draft.steps {
                guard let found = page.find(step, kind: .step), !isHeading(found.text) else { continue }
                pageSteps.append(found)
                if found.toCheck { toCheck.insert(found.text) }
            }
            for note in draft.notes {
                guard let found = page.find(note, kind: .note), !isHeading(found.text) else { continue }
                pageNotes.append(found)
            }
            // An ingredient the model left out: a line that starts with an
            // amount and nothing else took, under the heading above it
            for leftover in page.leftoverIngredients() {
                placed.append((leftover.position, leftover.group, leftover.text, nil))
                if leftover.toCheck { toCheck.insert(leftover.text) }
            }

            // Groups in the order the page shows them
            var linesAbove: ClosedRange<Int>?
            for item in placed.sorted(by: { $0.position < $1.position }) {
                // "or shredded" on the line under "1 carrot, peeled into thin
                // strips" carries it on, though the model listed it apart
                if let group = groups.last, group.name == item.name, let previous = group.ingredients.last,
                   let above = linesAbove, let here = item.lines, here.lowerBound == above.upperBound + 1,
                   continuesIngredient(item.text, after: previous) {
                    let joined = previous + " " + item.text
                    groups[groups.count - 1].ingredients[group.ingredients.count - 1] = joined
                    let wasUnsure = toCheck.remove(previous) != nil
                    if toCheck.remove(item.text) != nil || wasUnsure { toCheck.insert(joined) }
                    linesAbove = above.lowerBound...here.upperBound
                    continue
                }
                if let last = groups.last, last.name == item.name {
                    groups[groups.count - 1].ingredients.append(item.text)
                } else {
                    groups.append(.init(name: item.name, ingredients: [item.text]))
                }
                linesAbove = item.lines
            }
            // Steps and notes in the order the page shows them, too
            steps += pageSteps.sorted { $0.position < $1.position }.map(\.text)
            notes += pageNotes.sorted { $0.position < $1.position }.map(\.text)
        }

        let recipe = RecipeTextImporter.ParsedRecipe(
            title: title.isEmpty ? "Untitled Recipe" : title,
            ingredientGroups: groups,
            directions: steps,
            sourceURL: "",
            imageURL: nil,
            prepDuration: prep,
            cookDuration: cook,
            notes: notes.joined(separator: "\n\n")
        )
        return PhotoRecipe(recipe: recipe, toCheck: toCheck)
    }

    /// The ingredients and steps of a recipe read some other way, such as a
    /// page that names its ingredients inside its steps, that sit on lines
    /// where the recognizer wasn't sure of a fraction.
    static func toCheck(in recipe: RecipeTextImporter.ParsedRecipe, lines: [RecognizedLine]) -> Set<String> {
        let page = Page(lines: lines)
        let items = recipe.ingredients + recipe.directions
        return Set(items.filter { page.hasUnsureFraction(in: $0) || page.hasUnreadLine(in: $0) || hasOddAmount($0) })
    }

    private static let smallWords: Set<String> = ["a", "an", "and", "as", "at", "by", "for", "from", "in", "of", "on", "or", "the", "to", "with"]

    /// "* Lentil Walnut Loaf" → "Lentil Walnut Loaf"; "HARISSA-ROASTED CARROT AND WHITE
    /// BEAN DIP" → "Harissa-Roasted Carrot and White Bean Dip".
    static func cleanTitle(_ title: String) -> String {
        var title = String(title.drop { !$0.isLetter && !$0.isNumber })
            .replacingOccurrences(of: #"\s*/\s*|\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if title.contains(where: \.isLetter), !title.contains(where: \.isLowercase) {
            let words = title.lowercased().split(separator: " ").enumerated().map { index, word -> String in
                if index > 0, smallWords.contains(String(word)) { return String(word) }
                return word.split(separator: "-", omittingEmptySubsequences: false)
                    .map { $0.prefix(1).uppercased() + $0.dropFirst() }
                    .joined(separator: "-")
            }
            title = words.joined(separator: " ")
        }
        return title
    }

    /// A short line in capitals is a heading, such as a chapter name or a
    /// sidebar's title, not a step or a note.
    static func isHeading(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).count <= 4
            && text.contains(where: \.isLetter) && !text.contains(where: \.isLowercase)
    }

    // MARK: - A page's words

    enum Kind { case ingredient, step, note }

    struct Found {
        var text: String
        var toCheck: Bool
        /// Where on the page it starts, to keep the page's order.
        var position: Int
        /// The page's lines it covers, when it's on the page.
        var lines: ClosedRange<Int>? = nil
    }

    /// The words on a page in reading order, each knowing its line, and
    /// which of them an earlier part of the recipe already took.
    struct Page {
        struct Word {
            var text: String
            var key: String
            var lines: [Int]
        }

        let lines: [RecognizedLine]
        var words: [Word] = []
        var unsureLines: Set<Int> = []
        /// Lines the recognizer couldn't read clearly.
        var unreadLines: Set<Int> = []
        private var taken: [Bool] = []
        /// What took each word.
        private var takenAs: [Kind?] = []

        init(lines: [RecognizedLine]) {
            self.lines = lines
            for (index, line) in lines.enumerated() {
                let pieces = line.text.split(whereSeparator: \.isWhitespace).map(String.init)
                for (position, piece) in pieces.enumerated() {
                    // "organ-" at the end of a line and "izations" on the next are one word
                    if position == 0, let last = words.last, last.lines.last == index - 1,
                       last.text.count > 2, last.text.hasSuffix("-"),
                       last.text.dropLast().last?.isLetter == true, piece.first?.isLowercase == true {
                        words[words.count - 1].text += piece
                        words[words.count - 1].key = PhotoRecipeAssembler.key(words[words.count - 1].text)
                        words[words.count - 1].lines.append(index)
                        continue
                    }
                    words.append(Word(text: piece, key: PhotoRecipeAssembler.key(piece), lines: [index]))
                }
                if isUnsureOfFraction(line) { unsureLines.insert(index) }
                if line.isUnsure { unreadLines.insert(index) }
            }
            taken = Array(repeating: false, count: words.count)
            takenAs = Array(repeating: nil, count: words.count)
        }

        /// Whether the page shows this text, give or take punctuation and case.
        func contains(_ text: String) -> Bool {
            let wanted = PhotoRecipeAssembler.keys(text)
            guard !wanted.isEmpty, wanted.count <= words.count else { return false }
            let keys = words.map(\.key)
            return (0...(keys.count - wanted.count)).contains { start in
                zip(keys[start..<(start + wanted.count)], wanted).allSatisfy { same($0, $1) }
            }
        }

        /// Whether the text is a line of its own on the page, as a heading is.
        func hasLine(_ text: String) -> Bool {
            let wanted = PhotoRecipeAssembler.keys(text)
            return !wanted.isEmpty && lines.contains { PhotoRecipeAssembler.keys($0.text) == wanted }
        }

        /// The time, if the page shows it on a short line that names it with
        /// one of the labels, such as "Cook time: 10 minutes" or "4 MINS COOKING TIME".
        func labeledTime(_ text: String, labels: [String]) -> TimeInterval {
            let seconds = RecipeTextImporter.duration(text)
            guard seconds > 0, let match = align(PhotoRecipeAssembler.keys(text), preferringFree: false) else { return 0 }
            let lineIndexes = Set(words[match.range].flatMap(\.lines))
            let labeled = lineIndexes.contains { index in
                let line = lines[index].text.lowercased()
                return line.split(whereSeparator: \.isWhitespace).count <= 10 && labels.contains { line.contains($0) }
            }
            return labeled ? seconds : 0
        }

        func hasUnsureFraction(in text: String) -> Bool {
            guard containsFraction(text), !unsureLines.isEmpty,
                  let match = align(PhotoRecipeAssembler.keys(text), preferringFree: false) else { return false }
            return words[match.range].contains { !unsureLines.isDisjoint(with: $0.lines) }
        }

        /// Whether the text comes from a line the recognizer couldn't read clearly.
        func hasUnreadLine(in text: String) -> Bool {
            guard !unreadLines.isEmpty, let match = align(PhotoRecipeAssembler.keys(text), preferringFree: false) else { return false }
            return words[match.range].contains { !unreadLines.isDisjoint(with: $0.lines) }
        }

        /// The page's own words for a part of the recipe the model wrote,
        /// or the model's words marked to check when they aren't on the page.
        mutating func find(_ text: String, kind: Kind) -> Found? {
            // The model's words, and the form they're compared in
            let wanted = text.split(whereSeparator: \.isWhitespace).map(String.init)
                .map { (word: $0, key: PhotoRecipeAssembler.key($0)) }
                .filter { !$0.key.isEmpty }
            guard !wanted.isEmpty else { return nil }

            guard let match = align(wanted.map(\.key), preferringFree: true),
                  match.matches * 5 >= wanted.count * 3
            else {
                // Words the page shows but an earlier part already took: the
                // model said the same thing twice, as "1 tbsp of water" after
                // "sour cream, loosened with 1 tbsp water"
                if let repeated = align(wanted.map(\.key), preferringFree: false),
                   repeated.matches * 5 >= wanted.count * 3,
                   repeated.range.filter({ taken[$0] }).count * 2 > repeated.range.count {
                    return nil
                }
                // Not on the page: the model's words, marked to check
                var text = text.trimmingCharacters(in: .whitespaces)
                if kind == .step { text = withoutStepNumber(text) }
                if kind != .note { text = fixingMisreadNumbers(text, isIngredient: kind == .ingredient) }
                return Found(text: text, toCheck: true, position: words.count)
            }

            var start = match.range.lowerBound
            var end = match.range.upperBound - 1
            if kind == .ingredient {
                // An amount the model left off the start of the line, as "½" before "cup sour cream"
                while start > 0, !taken[start - 1], words[start - 1].lines.last == words[start].lines.first,
                      isAmountWord(words[start - 1].text) {
                    start -= 1
                }
                // An ingredient starts a line of its own. Words partway along a
                // line are a mention in a step, such as "1 teaspoon of the paprika"
                if start > 0, words[start - 1].lines.last == words[start].lines.first,
                   !isListMarker(words[start - 1].text) {
                    return nil
                }
            }
            // A step or note the model began or ended a few words late or early,
            // as in "Combine…" for "For the dipping sauce, combine…": the page's
            // words run to the edge of the sentence, on the same line
            if kind != .ingredient {
                while start > 0, !taken[start - 1], words[start - 1].lines.last == words[start].lines.first,
                      !endsSentence(words[start - 1].text, colonEnds: kind == .step) {
                    start -= 1
                }
                while end + 1 < words.count, !taken[end + 1], words[end + 1].lines.first == words[end].lines.last,
                      !endsSentence(words[end].text) {
                    end += 1
                }
            }
            // The same words found twice belong to the first
            let alreadyTaken = (start...end).filter { taken[$0] }.count
            if alreadyTaken * 2 > end - start + 1 { return nil }
            for index in start...end where !taken[index] {
                taken[index] = true
                takenAs[index] = kind
            }

            var pieces: [String] = []
            for index in start...end {
                var piece = words[index].text
                if let wantedIndex = match.pairs[index] {
                    let modelWord = wanted[wantedIndex].word
                    if ["i", "l"].contains(words[index].key), wanted[wantedIndex].key == "1" {
                        // The recognizer reads a "1" set in some typefaces as "I"
                        piece = "1" + piece.dropFirst()
                    } else if words[index].lines.count > 1 {
                        // A word broken across lines, as the model joined it
                        piece = modelWord
                    }
                }
                pieces.append(piece)
            }
            var result = pieces.joined(separator: " ")
            if kind == .step { result = withoutStepNumber(result) }
            let odd = hasOddAmount(result)
            if kind != .note { result = fixingMisreadNumbers(result, isIngredient: kind == .ingredient) }
            let unsure = (containsFraction(result) && (start...end).contains { !unsureLines.isDisjoint(with: words[$0].lines) })
                || (start...end).contains { !unreadLines.isDisjoint(with: words[$0].lines) }
            return Found(text: result, toCheck: unsure || odd || hasOddAmount(result), position: start,
                         lines: words[start].lines[0]...(words[end].lines.last ?? words[start].lines[0]))
        }

        /// Lines that start with an amount, such as "200 ml (7 fl oz) dashi",
        /// that nothing took: an ingredient the model left out. A line that
        /// carries on below it joins it, and a short line above names its group.
        ///
        /// Lines listed under an instruction, as "Add and mix until well
        /// combined:" over a run of ingredients, are ingredients too, though
        /// the model wrote them into that step: the step keeps them as well.
        func leftoverIngredients() -> [(position: Int, group: String, text: String, toCheck: Bool)] {
            var lineTaken = Array(repeating: false, count: lines.count)
            var takenOnlyByStep = Array(repeating: true, count: lines.count)
            var firstWord = Array(repeating: words.count, count: lines.count)
            for (index, word) in words.enumerated() {
                for line in word.lines {
                    if taken[index] {
                        lineTaken[line] = true
                        if takenAs[index] != .step { takenOnlyByStep[line] = false }
                    }
                    firstWord[line] = min(firstWord[line], index)
                }
            }
            func isFree(_ index: Int) -> Bool { lines.indices.contains(index) && !lineTaken[index] }
            func isInStep(_ index: Int) -> Bool { lines.indices.contains(index) && lineTaken[index] && takenOnlyByStep[index] }
            /// Under a line that ends in ":", past other amounts and the lines they wrap onto.
            func isListedUnderInstruction(_ index: Int) -> Bool {
                var above = index - 1
                while above >= 0 {
                    let text = lines[above].text.trimmingCharacters(in: .whitespaces)
                    if text.hasSuffix(":") { return above < index - 1 || !startsWithAmount(text) }
                    guard startsWithAmount(text) || text.first?.isLowercase == true || text.first == "(" else { return false }
                    above -= 1
                }
                return false
            }

            var found: [(position: Int, group: String, text: String, toCheck: Bool)] = []
            var index = 0
            while index < lines.count {
                let text = lines[index].text
                let listed = isInStep(index) && isListedUnderInstruction(index)
                guard isFree(index) || listed, startsWithAmount(text), !isTimeOrYield(text),
                      text.split(whereSeparator: \.isWhitespace).count <= 10 else {
                    index += 1
                    continue
                }
                var ingredient = text
                var next = index + 1
                while isFree(next) || (listed && isInStep(next)), let first = lines[next].text.first,
                      first.isLowercase || first == "(" {
                    ingredient += " " + lines[next].text
                    next += 1
                }
                // The heading over a run of them, such as "Sauce"
                var group = ""
                if !listed {
                    var above = index - 1
                    while above >= 0, isFree(above), startsWithAmount(lines[above].text) { above -= 1 }
                    if isFree(above), isGroupHeading(lines[above].text) { group = lines[above].text }
                }
                found.append((firstWord[index], group, fixingMisreadNumbers(ingredient, isIngredient: true),
                              !listed || hasOddAmount(ingredient)))
                index = next
            }
            return found
        }

        /// The best run of page words for the wanted words, allowing for a
        /// few words missing on either side. Words already taken count for less.
        /// `pairs` maps a page word to the wanted word it matched.
        private func align(_ wanted: [String], preferringFree: Bool) -> (range: Range<Int>, matches: Int, pairs: [Int: Int])? {
            let rows = wanted.count, columns = words.count
            guard rows > 0, columns > 0 else { return nil }

            // Local alignment: a match scores, a mismatch or a skipped word costs
            var score = Array(repeating: Array(repeating: 0, count: columns + 1), count: rows + 1)
            var step = Array(repeating: Array(repeating: UInt8(0), count: columns + 1), count: rows + 1)   // 1 diagonal, 2 up, 3 left
            var best = (score: 0, row: 0, column: 0)
            for row in 1...rows {
                for column in 1...columns {
                    let isSame = same(words[column - 1].key, wanted[row - 1])
                    let reward = isSame ? ((preferringFree && taken[column - 1]) ? 1 : 3) : -2
                    let diagonal = score[row - 1][column - 1] + reward
                    let up = score[row - 1][column] - 1
                    let left = score[row][column - 1] - 1
                    let value = max(0, diagonal, up, left)
                    score[row][column] = value
                    step[row][column] = value == 0 ? 0 : (value == diagonal ? 1 : (value == up ? 2 : 3))
                    if value > best.score { best = (value, row, column) }
                }
            }
            guard best.score > 0 else { return nil }

            var row = best.row, column = best.column
            var matches = 0
            var pairs: [Int: Int] = [:]
            var first = column - 1
            while row > 0, column > 0, score[row][column] > 0 {
                switch step[row][column] {
                case 1:
                    if same(words[column - 1].key, wanted[row - 1]) {
                        matches += 1
                        pairs[column - 1] = row - 1
                    }
                    first = column - 1
                    row -= 1; column -= 1
                case 2: row -= 1
                case 3: first = column - 1; column -= 1
                default: row = 0
                }
            }
            return (first..<best.column, matches, pairs)
        }
    }

    // MARK: - Two readings of a page

    /// The recognizer's lines, one per printed line, in Live Text's words.
    /// Live Text reads small type better, the way Photos does, but joins a
    /// list's items into one line where they sit close; the recognizer keeps
    /// every printed line apart. Where the two disagree about an amount, the
    /// line is marked to check.
    static func lines(_ recognized: [RecognizedLine], inWordsOf transcript: String) -> [RecognizedLine] {
        let liveWords = transcript.split(whereSeparator: \.isWhitespace).map(String.init)
        let liveKeys = liveWords.map { key($0) }
        var cursor = 0
        return recognized.map { line in
            let words = line.text.split(whereSeparator: \.isWhitespace).map(String.init)
            let wanted = words.map { key($0) }.filter { !$0.isEmpty }
            guard !wanted.isEmpty else { return line }
            // Near where the last line was found, as both read in much the same order
            let window = max(0, cursor - 40)..<min(liveKeys.count, cursor + 4 * wanted.count + 80)
            guard let span = bestSpan(of: wanted, in: liveKeys, within: window),
                  span.matches * 10 >= wanted.count * 7,
                  span.range.count * 2 >= wanted.count, span.range.count <= wanted.count * 2
            else { return line }
            // Words the two read differently at either end, as "3/¾" for "/¾", still belong to the line
            guard span.range.lowerBound >= cursor else { return line }
            let start = max(cursor, span.range.lowerBound - span.unmatchedBefore)
            let end = min(window.upperBound, span.range.upperBound + span.unmatchedAfter)
            cursor = end
            var corrected = line
            corrected.text = liveWords[start..<end].joined(separator: " ")
            if amountsDisagree(corrected.text, line.text) {
                corrected.isUnsure = true
                corrected.alternatives.append(line.text)
            }
            return corrected
        }
    }

    /// Two readings of the same word: the same, one letter apart ("o1l",
    /// "oil"), or both amounts, which the two readers may read differently.
    private static func alike(_ a: String, _ b: String) -> Bool {
        if same(a, b) { return true }
        let isAmount: (String) -> Bool = { !$0.isEmpty && $0.allSatisfy { $0.isNumber } }
        if isAmount(a) && isAmount(b) { return true }
        guard a.count >= 3, b.count >= 3, abs(a.count - b.count) <= 1 else { return false }
        return editDistance(a, b) <= 1
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var previous = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var current = [i + 1]
            for (j, y) in b.enumerated() {
                current.append(min(previous[j + 1] + 1, current[j] + 1, previous[j] + (x == y ? 0 : 1)))
            }
            previous = current
        }
        return previous[b.count]
    }

    /// "1½" in "1½ tablespoons lemon juice"; empty without one.
    static func leadingAmount(of text: String) -> String {
        guard let range = text.range(of: #"^\s*[\d¼½¾⅓⅔⅛⅜⅝⅞/.\-–\s]*[\d¼½¾⅓⅔⅛⅜⅝⅞]"#, options: .regularExpression) else { return "" }
        return text[range].filter { !$0.isWhitespace }
    }

    /// The run of words best matching the wanted words, within a window.
    /// `unmatchedBefore` and `unmatchedAfter` count the wanted words outside the match.
    private static func bestSpan(of wanted: [String], in keys: [String], within window: Range<Int>)
        -> (range: Range<Int>, matches: Int, unmatchedBefore: Int, unmatchedAfter: Int)? {
        let columns = window.count, rows = wanted.count
        guard rows > 0, columns > 0 else { return nil }
        var score = Array(repeating: Array(repeating: 0, count: columns + 1), count: rows + 1)
        var step = Array(repeating: Array(repeating: UInt8(0), count: columns + 1), count: rows + 1)
        var best = (score: 0, row: 0, column: 0)
        for row in 1...rows {
            for column in 1...columns {
                let isSame = alike(keys[window.lowerBound + column - 1], wanted[row - 1])
                let diagonal = score[row - 1][column - 1] + (isSame ? 3 : -2)
                let up = score[row - 1][column] - 1
                let left = score[row][column - 1] - 1
                let value = max(0, diagonal, up, left)
                score[row][column] = value
                step[row][column] = value == 0 ? 0 : (value == diagonal ? 1 : (value == up ? 2 : 3))
                if value > best.score { best = (value, row, column) }
            }
        }
        guard best.score > 0 else { return nil }
        var row = best.row, column = best.column, matches = 0, first = column - 1, firstRow = row - 1
        while row > 0, column > 0, score[row][column] > 0 {
            switch step[row][column] {
            case 1:
                if alike(keys[window.lowerBound + column - 1], wanted[row - 1]) { matches += 1 }
                first = column - 1
                firstRow = row - 1
                row -= 1; column -= 1
            case 2: row -= 1
            case 3: first = column - 1; column -= 1
            default: row = 0
            }
        }
        return ((window.lowerBound + first)..<(window.lowerBound + best.column), matches, firstRow, rows - best.row)
    }

    // MARK: - Text

    /// A heading over substitutions, variations or tips, which a cookbook
    /// sets like an ingredient list but which belong in the notes.
    static func isNotesHeading(_ name: String) -> Bool {
        let name = name.lowercased().trimmingCharacters(in: CharacterSet.letters.inverted)
        return name.range(of: #"^(?:substitut\w*|swaps?|variations?|veganiz\w*|make it vegan|gluten[- ]free|notes?|tips?|serving (?:suggestions?|ideas?)|storage|make ahead)$"#,
                          options: .regularExpression) != nil
    }

    private static let joiningWords: Set<String> = ["or", "and", "plus", "to", "for", "with", "into", "about", "then", "optional", "of"]

    /// Whether a line carries on the ingredient above it: it opens with a
    /// joining word or a bracket, as "or shredded" does, or the one above
    /// stops on a comma or a joining word.
    static func continuesIngredient(_ text: String, after previous: String) -> Bool {
        let first = text.split(separator: " ").first.map { $0.lowercased() } ?? ""
        if text.hasPrefix("(") || joiningWords.contains(first) { return true }
        if let last = previous.last, ",-–".contains(last) { return true }
        let lastWord = previous.split(separator: " ").last.map { $0.lowercased() } ?? ""
        return joiningWords.contains(lastWord)
    }

    /// "½", "1-2", "3/4", or an "I" the recognizer read for a "1".
    static func isAmountWord(_ word: String) -> Bool {
        word.range(of: #"^(?:[\d½¼¾⅓⅔⅛⅜⅝⅞/.\-–]+|[Il])$"#, options: .regularExpression) != nil
    }

    static func isListMarker(_ word: String) -> Bool {
        word.range(of: #"^(?:[•\-*▪◦·–]|\d{1,2}[.)])$"#, options: .regularExpression) != nil
    }

    private static let unitAfterOne = #"(?i:tbsps?|tsps?|tablespoons?|teaspoons?|cups?|lbs?|pounds?|oz|ounces?|g|kg|ml|liters?|litres?|inch(?:es)?|cm|small|medium|large|whole|cloves?|cans?|pinch(?:es)?|dash(?:es)?|sticks?|slices?|sheets?|bunch(?:es)?|handful|sprigs?|heads?|stalks?|pieces?|minutes?|mins?|hours?|hr)\b"#

    /// The recognizer reads a "1" set in some typefaces as "I" or "l", and
    /// "lb" after a number as "1b": "I tbsp sugar", "the remaining I
    /// tablespoon", "1½-2 1b" → "1 tbsp sugar", "1 tablespoon", "1½-2 lb".
    /// An ingredient never starts with the word "I", so one that does is a 1.
    static func fixingMisreadNumbers(_ text: String, isIngredient: Bool) -> String {
        var text = text
        if isIngredient {
            text = text.replacingOccurrences(of: #"^[Il](?=\s)"#, with: "1", options: .regularExpression)
        }
        text = text.replacingOccurrences(of: #"(?<![\p{L}\d])[Il](?=\s+"# + unitAfterOne + ")", with: "1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(\d[½¼¾⅓⅔]?(?:\s*[-–]\s*\d+[½¼¾⅓⅔]?)?)\s*1b(?=\b|/)"#, with: "$1 lb", options: .regularExpression)
        // A fraction that lost its slash before a cup or spoon written out in
        // the singular: "34 cup" is ¾ cup, as 34 would be "34 cups"
        for (digits, fraction) in lostSlashFractions {
            text = text.replacingOccurrences(of: #"(?<![\d/.,])"# + digits + #"(?=\s+(?i:cup|teaspoon|tablespoon)\b(?!s))"#,
                                             with: fraction, options: .regularExpression)
        }
        return text
    }

    private static let lostSlashFractions = [
        ("12", "½"), ("13", "⅓"), ("14", "¼"), ("23", "⅔"), ("34", "¾"),
        ("18", "⅛"), ("38", "⅜"), ("58", "⅝"), ("78", "⅞"),
    ]

    /// A word as it's compared: lower case, letters, digits and fractions only.
    static func key(_ word: String) -> String {
        String(String.UnicodeScalarView(word.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    static func keys(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map { key(String($0)) }.filter { !$0.isEmpty }
    }

    /// Words that are the same, or "I" read for a "1".
    static func same(_ page: String, _ model: String) -> Bool {
        page == model || (model == "1" && (page == "i" || page == "l"))
    }

    private static let fractions = Set("¼½¾⅓⅔⅛⅜⅝⅞%")

    static func containsFraction(_ text: String) -> Bool {
        text.contains { fractions.contains($0) } || text.range(of: #"\d/\d"#, options: .regularExpression) != nil
    }

    /// Whether the recognizer's other readings of a line disagree about a
    /// fraction, as when it can't tell ¼ from ¾.
    ///
    /// Also where they read the amount differently, as "1¼" and "¼".
    static func isUnsureOfFraction(_ line: RecognizedLine) -> Bool {
        func fractionsIn(_ text: String) -> String { String(text.filter { fractions.contains($0) }) }
        let read = fractionsIn(line.text)
        // A reading that leaves the amount out altogether, as "cup water", offers no other amount
        let others = line.alternatives.filter { !fractionsIn($0).isEmpty || !leadingAmount(of: $0).isEmpty }
        if others.contains(where: { fractionsIn($0) != read }) { return true }
        let amount = leadingAmount(of: line.text).replacingOccurrences(of: "/", with: "")
        guard containsFraction(amount) else { return false }
        return others.contains { amountsDisagree(line.text, $0) }
    }

    /// Whether another reading of a line gives it a different amount. One
    /// that only adds a "1" before it is the recognizer's known slip, reading
    /// a fraction's small top 1 as a digit ("11½" for "1½", "1¼" for "¼"),
    /// and doesn't count; one that takes a "1" away does, as the reading kept
    /// may be the one with the slip.
    static func amountsDisagree(_ kept: String, _ other: String) -> Bool {
        let keptAmount = leadingAmount(of: kept).replacingOccurrences(of: "/", with: "")
        let otherAmount = leadingAmount(of: other).replacingOccurrences(of: "/", with: "")
        guard !otherAmount.isEmpty, otherAmount != keptAmount else { return false }
        return otherAmount != "1" + keptAmount
    }

    /// An amount the recognizer mangled, such as "3/¾" or "/¾ cup".
    /// Also a fraction that lost its slash: "34 cup" for "3/4 cup".
    static func hasOddAmount(_ text: String) -> Bool {
        text.range(of: #"^\s*/|\d\s*/\s*[¼½¾⅓⅔⅛⅜⅝⅞]|[¼½¾⅓⅔⅛⅜⅝⅞]\s*/"#, options: .regularExpression) != nil
            || text.range(of: #"(?:^|\s)(?:12|13|14|23|34|18|38|58|78)\s+(?i:cups?|tablespoons?|teaspoons?|tbsps?|tsps?)\b"#,
                          options: .regularExpression) != nil
    }

    /// Also "I cup" read for "1 cup" and "/ cup" for "¾ cup".
    private static let leadingAmount = #"^\s*(?:\d+(?:[.,/]\d+)?(?:\s*[-–]\s*\d+)?\s*[¼½¾⅓⅔⅛⅜⅝⅞]?|[¼½¾⅓⅔⅛⅜⅝⅞]|(?:[Il]|/)(?=\s+(?i:cups?|tbsps?|tsps?|tablespoons?|teaspoons?|large|medium|small|cloves?|cans?|pounds?|lbs?|ounces?|oz|pinch|sticks?|slices?|heads?|bunch|handful)\b))\s*(?=[\p{L}(])"#

    static func startsWithAmount(_ text: String) -> Bool {
        text.range(of: leadingAmount, options: .regularExpression) != nil
    }

    /// "Sauce" or "For the dressing": short, no amount, no full stop.
    static func isGroupHeading(_ text: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard (1...4).contains(words.count), let last = text.last, !".,;!?".contains(last) else { return false }
        return !startsWithAmount(text) && !isTimeOrYield(text) && text.first?.isLetter == true
    }

    /// "20 MINS PREPARATION TIME", "Serves 4", "Makes about 2 cups".
    static func isTimeOrYield(_ text: String) -> Bool {
        text.range(of: #"\b(?:mins?|minutes?|hours?|hrs?|time)\b|^\W*(?:serves|makes|yields?)\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// A step's "Add:" ends what comes before it; a note's "Soba:" labels what follows.
    private static func endsSentence(_ word: String, colonEnds: Bool = true) -> Bool {
        let trimmed = word.trimmingCharacters(in: CharacterSet(charactersIn: ")]\"'”’"))
        guard let last = trimmed.last else { return false }
        return ".!?".contains(last) || (colonEnds && last == ":")
    }

    /// "1. Preheat the oven" or "1 Preheat the oven" → "Preheat the oven".
    static func withoutStepNumber(_ step: String) -> String {
        guard let range = step.range(of: #"^(?:[Ss]tep\s*)?\d{1,2}[.):]?\s+(?=\p{Lu})"#, options: .regularExpression)
        else { return step }
        return String(step[range.upperBound...])
    }
}
