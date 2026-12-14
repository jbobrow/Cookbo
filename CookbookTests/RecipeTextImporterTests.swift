import XCTest

// RecipeTextImporter and RecipeParserCore are compiled directly into this target,
// so no module import is needed.

final class RecipeTextImporterTests: XCTestCase {

    typealias ParsedRecipe = RecipeTextImporter.ParsedRecipe

    private func read(_ text: String, fallbackTitle: String = "") throws -> ParsedRecipe {
        try RecipeTextImporter.importRecipe(fromText: text, fallbackTitle: fallbackTitle)
    }

    private func assertThrows(_ expected: RecipeTextImporter.ImportError, _ text: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try read(text), file: file, line: line) { error in
            XCTAssertEqual(error as? RecipeTextImporter.ImportError, expected, file: file, line: line)
        }
    }

    /// The example from the format an assistant is asked to write.
    private let example = """
    # Lemon Ricotta Pancakes

    Prep: 10 minutes
    Cook: 15 minutes
    Source: https://example.com/lemon-ricotta-pancakes

    ## Ingredients

    ### Batter
    - 1 cup ricotta
    - 2 large eggs, separated
    - 3/4 cup flour

    ### To serve
    - Maple syrup

    ## Directions

    1. Whisk the ricotta, egg yolks and flour until smooth.
    2. Beat the egg whites to soft peaks and fold them in.
    3. Cook on a buttered griddle, about 3 minutes a side.

    ## Notes

    Serves 4. The batter keeps overnight in the fridge.
    """

    // MARK: - The format

    func testFormatExample_fieldByField() throws {
        let recipe = try read(example)
        XCTAssertEqual(recipe.title, "Lemon Ricotta Pancakes")
        XCTAssertEqual(recipe.prepDuration, 600)
        XCTAssertEqual(recipe.cookDuration, 900)
        XCTAssertEqual(recipe.sourceURL, "https://example.com/lemon-ricotta-pancakes")
        XCTAssertEqual(recipe.ingredientGroups.map(\.name), ["Batter", "To serve"])
        XCTAssertEqual(recipe.ingredientGroups[0].ingredients, ["1 cup ricotta", "2 large eggs, separated", "3/4 cup flour"])
        XCTAssertEqual(recipe.ingredientGroups[1].ingredients, ["Maple syrup"])
        XCTAssertEqual(recipe.directions, [
            "Whisk the ricotta, egg yolks and flour until smooth.",
            "Beat the egg whites to soft peaks and fold them in.",
            "Cook on a buttered griddle, about 3 minutes a side.",
        ])
        XCTAssertEqual(recipe.notes, "Serves 4. The batter keeps overnight in the fridge.")
        XCTAssertNil(recipe.imageURL)
    }

    func testGroupHeadingIsNotReadAsAHashtagOrIngredient() throws {
        let recipe = try read(example)
        XCTAssertFalse(recipe.ingredients.contains { $0.contains("Batter") || $0.contains("#") })
    }

    // MARK: - Chat replies

    func testChatReply_fencedBlock_readsOnlyTheRecipe() throws {
        let reply = """
        Here's the recipe from your photo, formatted for Cookbo:

        ```markdown
        \(example)
        ```

        Let me know if you'd like me to scale it up for a crowd!
        """
        let recipe = try read(reply)
        XCTAssertEqual(recipe.title, "Lemon Ricotta Pancakes")
        XCTAssertEqual(recipe.ingredients.count, 4)
        XCTAssertEqual(recipe.directions.count, 3)
        XCTAssertEqual(recipe.notes, "Serves 4. The batter keeps overnight in the fridge.")
    }

    func testChatReply_unfenced_dropsLeadInAndSignOff() throws {
        let reply = """
        Sure! Here's the recipe:

        \(example)

        ---

        Enjoy, and let me know how they turn out!
        """
        let recipe = try read(reply)
        XCTAssertEqual(recipe.title, "Lemon Ricotta Pancakes")
        XCTAssertEqual(recipe.notes, "Serves 4. The batter keeps overnight in the fridge.")
    }

    func testChatReply_boldTitleAfterLeadIn() throws {
        let reply = """
        Of course! I've transcribed the page below.

        **Brown Butter Cookies**

        Ingredients:
        - 1 cup butter
        - 2 cups flour

        Directions:
        1. Brown the butter.
        2. Mix in the flour and bake.
        """
        let recipe = try read(reply)
        XCTAssertEqual(recipe.title, "Brown Butter Cookies")
        XCTAssertEqual(recipe.ingredients, ["1 cup butter", "2 cups flour"])
        XCTAssertEqual(recipe.directions, ["Brown the butter.", "Mix in the flour and bake."])
        XCTAssertEqual(recipe.notes, "")
    }

    // MARK: - Bullets, numbering and headings

    func testIngredientBulletStyles() throws {
        for bullet in ["-", "*", "•", "+", "- [ ]", "- [x]", "* [X]", "1.", "1)"] {
            let recipe = try read("""
            # Toast
            ## Ingredients
            \(bullet) 1 slice bread
            \(bullet) Butter
            ## Directions
            1. Toast the bread and butter it.
            """)
            XCTAssertEqual(recipe.ingredients, ["1 slice bread", "Butter"], "bullet \(bullet)")
        }
    }

    func testDirectionNumberingStyles() throws {
        let styles: [(String, String)] = [
            ("1.", "2."), ("1)", "2)"), ("Step 1:", "Step 2:"), ("**Step 1:**", "**Step 2:**"),
            ("**Step 1.**", "**Step 2.**"), ("- **Step 1:**", "- **Step 2:**"), ("-", "-"), ("*", "*"),
            ("- [ ]", "- [x]"), ("- [ ] **Step 1:**", "- [x] **Step 2:**"), ("1. **Step 1:**", "2. **Step 2:**"),
        ]
        for (first, second) in styles {
            let recipe = try read("""
            # Toast
            ## Ingredients
            - Bread
            ## Directions
            \(first) Toast the bread.
            \(second) Butter it while it's hot.
            """)
            XCTAssertEqual(recipe.directions, ["Toast the bread.", "Butter it while it's hot."], "style \(first)")
        }
    }

    func testDirectionsAsParagraphs() throws {
        let recipe = try read("""
        # Toast
        ## Method
        Toast the bread.

        Butter it while it's hot.
        ## Ingredients
        - Bread
        """)
        XCTAssertEqual(recipe.directions, ["Toast the bread.", "Butter it while it's hot."])
    }

    func testStepMarkerOnItsOwnLine() throws {
        let recipe = try read("""
        # Toast
        ## Ingredients
        - Bread
        ## Directions
        **Step 1**
        Toast the bread.

        **Step 2**
        Butter it.
        """)
        XCTAssertEqual(recipe.directions, ["Toast the bread.", "Butter it."])
    }

    func testWrappedLineJoinsTheStepAbove() throws {
        let recipe = try read("""
        # Pancakes
        ## Ingredients
        - 1 cup ricotta
        ## Directions
        1. Whisk the ricotta, egg yolks and flour
           until smooth.
        2. Beat the egg whites
        to soft peaks.
        """)
        XCTAssertEqual(recipe.directions, [
            "Whisk the ricotta, egg yolks and flour until smooth.",
            "Beat the egg whites to soft peaks.",
        ])
    }

    func testIngredientHeadingForms() throws {
        for heading in ["## Ingredients", "# INGREDIENTS", "### ingredients", "**Ingredients**", "**Ingredients:**",
                        "Ingredients:", "## 🥣 Ingredients", "## Ingredient"] {
            let recipe = try read("""
            Toast
            \(heading)
            - Bread
            ## Directions
            1. Toast it.
            """)
            XCTAssertEqual(recipe.ingredients, ["Bread"], "heading \(heading)")
            XCTAssertEqual(recipe.directions, ["Toast it."], "heading \(heading)")
            XCTAssertEqual(recipe.title, "Toast", "heading \(heading)")
        }
    }

    func testDirectionHeadingAliases() throws {
        for alias in ["Directions", "Instructions", "Method", "Steps", "Preparation", "**Method**", "Steps:"] {
            let heading = alias.hasPrefix("*") || alias.hasSuffix(":") ? alias : "## \(alias)"
            let recipe = try read("""
            # Toast
            ## Ingredients
            - Bread
            \(heading)
            1. Toast it.
            2. Butter it.
            """)
            XCTAssertEqual(recipe.directions, ["Toast it.", "Butter it."], "alias \(alias)")
            XCTAssertEqual(recipe.ingredients, ["Bread"], "alias \(alias)")
        }
    }

    func testNoteHeadingAliases() throws {
        for alias in ["Notes", "About", "Tips", "Description", "Note"] {
            let recipe = try read("""
            # Toast
            ## Ingredients
            - Bread
            ## Directions
            1. Toast it.
            ## \(alias)
            Sourdough is best.
            """)
            XCTAssertEqual(recipe.notes, "Sourdough is best.", "alias \(alias)")
            XCTAssertEqual(recipe.directions, ["Toast it."], "alias \(alias)")
        }
    }

    func testYieldInIngredientsHeadingGoesToNotes() throws {
        let recipe = try read("""
        # Toast
        ## Ingredients (serves 2)
        - Bread
        ## Directions
        1. Toast it.
        """)
        XCTAssertEqual(recipe.notes, "Serves 2")
        XCTAssertEqual(recipe.ingredients, ["Bread"])
    }

    // MARK: - Ingredient groups

    func testGroupsFromSubheadings() throws {
        let recipe = try read(example)
        XCTAssertEqual(recipe.ingredientGroups.map(\.name), ["Batter", "To serve"])
    }

    func testGroupsFromBoldLines() throws {
        let recipe = try read("""
        # Hand Pies
        ## Ingredients
        **Dough**
        - 2 cups flour
        - 1 stick butter
        **For the filling:**
        - 1 cup cheddar
        ## Directions
        1. Make the dough.
        2. Fill and bake.
        """)
        XCTAssertEqual(recipe.ingredientGroups.map(\.name), ["Dough", "For the filling"])
        XCTAssertEqual(recipe.ingredientGroups.map(\.ingredients), [["2 cups flour", "1 stick butter"], ["1 cup cheddar"]])
    }

    func testGroupsFromColonLines() throws {
        let recipe = try read("""
        # Hand Pies
        ## Ingredients
        Dough:
        - 2 cups flour
        Filling:
        - 1 cup cheddar
        ## Directions
        1. Fill and bake.
        """)
        XCTAssertEqual(recipe.ingredientGroups.map(\.name), ["Dough", "Filling"])
        XCTAssertEqual(recipe.ingredientGroups.map(\.ingredients), [["2 cups flour"], ["1 cup cheddar"]])
    }

    func testUngroupedIngredientsHaveOneUnnamedGroup() throws {
        let recipe = try read("""
        # Toast
        ## Ingredients
        - Bread
        - Butter
        ## Directions
        1. Toast it.
        """)
        XCTAssertEqual(recipe.ingredientGroups.count, 1)
        XCTAssertEqual(recipe.ingredientGroups[0].name, "")
    }

    // MARK: - Times

    private func times(_ preamble: String) throws -> (prep: TimeInterval, cook: TimeInterval) {
        let recipe = try read("""
        # Toast
        \(preamble)
        ## Ingredients
        - Bread
        ## Directions
        1. Toast it.
        """)
        return (recipe.prepDuration, recipe.cookDuration)
    }

    func testTimes() throws {
        XCTAssertEqual(try times("Prep: 10 min").prep, 600)
        XCTAssertEqual(try times("Prep time: 1 hr 15 min").prep, 4500)
        XCTAssertEqual(try times("Cook: PT15M").cook, 900)
        XCTAssertEqual(try times("Cook time: PT1H30M").cook, 5400)
        XCTAssertEqual(try times("Cooking time: 45 minutes").cook, 2700)
        XCTAssertEqual(try times("Prep: 1h15m").prep, 4500)
        XCTAssertEqual(try times("Prep: 1.5 hours").prep, 5400)
        XCTAssertEqual(try times("- **Cook:** 20 mins").cook, 1200)
    }

    func testPrepAndCookOnOneLine() throws {
        let recipe = try read("""
        # Toast
        Serves 2 · **Prep:** 5 min · **Cook:** 3 min
        ## Ingredients
        - Bread
        ## Directions
        1. Toast it.
        """)
        XCTAssertEqual(recipe.prepDuration, 300)
        XCTAssertEqual(recipe.cookDuration, 180)
        XCTAssertEqual(recipe.notes, "Serves 2")
    }

    func testTimesFromFrontMatter() throws {
        let recipe = try read("""
        ---
        title: Toast
        prepDuration: PT20M
        cookDuration: 1 hour
        ---

        ## Ingredients
        - Bread
        ## Directions
        1. Toast it.
        """)
        XCTAssertEqual(recipe.title, "Toast")
        XCTAssertEqual(recipe.prepDuration, 1200)
        XCTAssertEqual(recipe.cookDuration, 3600)
    }

    func testDurationReader() {
        XCTAssertEqual(RecipeTextImporter.duration("10 minutes"), 600)
        XCTAssertEqual(RecipeTextImporter.duration("1 hr 15 min"), 4500)
        XCTAssertEqual(RecipeTextImporter.duration("2 hours"), 7200)
        XCTAssertEqual(RecipeTextImporter.duration("PT15M"), 900)
        XCTAssertEqual(RecipeTextImporter.duration("25"), 1500)
        XCTAssertEqual(RecipeTextImporter.duration("10–15 minutes"), 900)
        XCTAssertEqual(RecipeTextImporter.duration("a while"), 0)
        XCTAssertEqual(RecipeTextImporter.duration("100 ml"), 0)
    }

    // MARK: - A file Cookbo wrote

    private func cookboFile() throws -> String {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("worker/test/fixtures/caramelized-tomato-and-shallot-soup-d7dc25.md")
        return try String(contentsOf: fixture, encoding: .utf8)
    }

    func testCookboFile() throws {
        let recipe = try read(try cookboFile())
        XCTAssertEqual(recipe.title, "Caramelized Tomato and Shallot Soup")
        XCTAssertEqual(recipe.sourceURL, "https://cooking.nytimes.com/recipes/1025808-caramelized-tomato-and-shallot-soup")
        XCTAssertEqual(recipe.prepDuration, 15 * 60)
        XCTAssertEqual(recipe.cookDuration, 70 * 60)
        XCTAssertNil(recipe.imageURL)

        XCTAssertEqual(recipe.ingredientGroups.count, 1)
        XCTAssertEqual(recipe.ingredients.count, 9)
        XCTAssertEqual(recipe.ingredients.first, "1/4 cup extra-virgin olive oil, plus more for serving")
        XCTAssertEqual(recipe.ingredients.last, "1/4 cup heavy cream (optional)")

        XCTAssertEqual(recipe.directions.count, 7)
        XCTAssertTrue(recipe.directions[0].hasPrefix("Warm the olive oil in a Dutch oven"), recipe.directions[0])
        XCTAssertFalse(recipe.directions.contains { $0.contains("Step") || $0.contains("**") || $0.contains("[ ]") })

        XCTAssertTrue(recipe.notes.hasPrefix("Give the tomatoes and shallots the time they ask for"))
        XCTAssertTrue(recipe.notes.contains("\n\nRecipe and photograph adapted from NYT Cooking"))
    }

    func testCookboFile_checkboxStateIsIgnored() throws {
        let file = try cookboFile()
        let checked = file.replacingOccurrences(of: "- [ ]", with: "- [x]")
        XCTAssertNotEqual(file, checked)
        let a = try read(file)
        let b = try read(checked)
        XCTAssertEqual(a.ingredients, b.ingredients)
        XCTAssertEqual(a.directions, b.directions)
    }

    func testFrontMatterIgnoresCookboOwnKeys() throws {
        let recipe = try read("""
        ---
        title: "Toast \\"Deluxe\\""
        id: D7DC2528-2A81-4451-A3E8-7CD29057863D
        imageName: D7DC2528-2A81-4451-A3E8-7CD29057863D.jpg
        dateCreated: 2026-09-28
        datesCooked:
          - 2026-10-01
        rating: 5
        categoryID: 11111111-2222-3333-4444-555555555555
        thisWeek: true
        ---

        ## Ingredients
        - Bread
        ## Directions
        - [ ] **Step 1:** Toast it.
        """)
        XCTAssertEqual(recipe.title, "Toast \"Deluxe\"")
        XCTAssertNil(recipe.imageURL)
        XCTAssertEqual(recipe.notes, "")
        XCTAssertEqual(recipe.directions, ["Toast it."])
    }

    // MARK: - Notes and source

    func testUnknownSectionIsKeptInNotesUnderItsHeading() throws {
        let recipe = try read("""
        # Toast
        ## Ingredients
        - Bread
        ## Directions
        1. Toast it.
        ## Nutrition
        Calories: 250
        Protein: 8 g
        ## Notes
        Sourdough is best.
        """)
        XCTAssertEqual(recipe.notes, "Nutrition\nCalories: 250\nProtein: 8 g\n\nSourdough is best.")
        XCTAssertEqual(recipe.directions, ["Toast it."])
    }

    func testSourceWithWebAddressFillsSourceURL() throws {
        let recipe = try read("""
        # Toast
        Source: [Toast Weekly](https://example.com/toast)
        ## Ingredients
        - Bread
        ## Directions
        1. Toast it.
        """)
        XCTAssertEqual(recipe.sourceURL, "https://example.com/toast")
        XCTAssertEqual(recipe.notes, "")
    }

    func testSourceWithBookTitleGoesToNotes() throws {
        let recipe = try read("""
        # Toast
        Source: Ottolenghi Simple, p. 42
        ## Ingredients
        - Bread
        ## Directions
        1. Toast it.
        """)
        XCTAssertEqual(recipe.sourceURL, "")
        XCTAssertEqual(recipe.notes, "Source: Ottolenghi Simple, p. 42")
    }

    func testDescriptionBeforeTheFirstSectionGoesToNotes() throws {
        let recipe = try read("""
        # Toast
        A quick breakfast for busy mornings.
        ## Ingredients
        - Bread
        ## Directions
        1. Toast it.
        """)
        XCTAssertEqual(recipe.notes, "A quick breakfast for busy mornings.")
    }

    // MARK: - Titles

    func testTitleFromFirstLineWithoutHeading() throws {
        let recipe = try read("""
        Lemon Bars

        Ingredients:
        - 1 cup sugar
        Directions:
        1. Bake.
        """)
        XCTAssertEqual(recipe.title, "Lemon Bars")
    }

    func testFallbackTitle() throws {
        let text = """
        ## Ingredients
        - Bread
        ## Directions
        1. Toast it.
        """
        XCTAssertEqual(try read(text, fallbackTitle: "  Toast  ").title, "Toast")
        XCTAssertEqual(try read(text).title, "Untitled Recipe")
    }

    // MARK: - Loose text

    private func assertMatchesCaptionParser(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let recipe = try read(text)
        let parsed = RecipeParserCore.parseInstagramCaption(text)
        XCTAssertEqual(recipe.title, parsed.title, file: file, line: line)
        XCTAssertEqual(recipe.ingredientGroups.map(\.name), parsed.ingredientGroups.map(\.name), file: file, line: line)
        XCTAssertEqual(recipe.ingredientGroups.map(\.ingredients), parsed.ingredientGroups.map(\.ingredients), file: file, line: line)
        XCTAssertEqual(recipe.directions, parsed.directions, file: file, line: line)
        XCTAssertEqual(recipe.notes, parsed.notes, file: file, line: line)
        XCTAssertEqual(recipe.prepDuration, parsed.prepDuration, file: file, line: line)
        XCTAssertEqual(recipe.cookDuration, parsed.cookDuration, file: file, line: line)
        XCTAssertEqual(recipe.sourceURL, "", file: file, line: line)
    }

    func testLooseText_matchesCaptionParser() throws {
        try assertMatchesCaptionParser("""
        Garlic Butter Noodles
        A ten-minute dinner.
        Ingredients
        8 oz spaghetti
        3 tbsp butter
        4 cloves garlic, minced
        Directions
        1. Boil the spaghetti until al dente.
        2. Melt the butter and cook the garlic for a minute.
        3. Toss the noodles in the garlic butter.
        """)
    }

    func testLooseCaption_matchesCaptionParser() throws {
        try assertMatchesCaptionParser("""
        Chipotle chicken burrito bowls ⏲ 10 minute prep + 25 minute cook
        Chicken▪️1 lb chicken thighs▪️1 tbsp chipotle paste
        Bowls▪️2 cups rice▪️1 can black beans
        1️⃣ Marinate the chicken.
        2️⃣ Grill until charred.
        3️⃣ Build the bowls.
        """)
    }

    func testLooseText_stripsMarkdownMarks() throws {
        // A title heading and bare headings over a bulleted, checkbox list.
        let recipe = try read("""
        # Garlic **Butter** Noodles
        Ingredients
        - [ ] 8 oz spaghetti
        - [x] 3 tbsp butter
        Directions
        1. Boil the spaghetti.
        2. Toss it in the butter.
        """)
        XCTAssertEqual(recipe.title, "Garlic Butter Noodles")
        XCTAssertEqual(recipe.ingredients, ["8 oz spaghetti", "3 tbsp butter"])
        XCTAssertEqual(recipe.directions, ["Boil the spaghetti.", "Toss it in the butter."])
    }

    // MARK: - The prompt for assistants

    private func siteFile(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs").appendingPathComponent(path)
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testAssistantPromptMatchesTheSite() throws {
        let prompt = RecipeTextImporter.assistantPrompt
        let page = try siteFile("assistants.html")
        let shown = try XCTUnwrap(page.range(of: #"(?<=id="prompt">)[^<]*"#, options: .regularExpression)
            .map { String(page[$0]) })
        XCTAssertEqual(shown, prompt, "docs/assistants.html shows a different prompt")
        XCTAssertTrue(try siteFile("llms.txt").contains(prompt), "docs/llms.txt gives a different prompt")
    }

    func testThePromptsExampleImports() throws {
        // The example both pages show is the format example these tests use
        let page = try siteFile("assistants.html")
        let block = try XCTUnwrap(page.range(of: #"(?<=<pre class="recipe-text">)[^<]*"#, options: .regularExpression)
            .map { String(page[$0]) })
        let recipe = try read(block)
        let expected = try read(example)
        XCTAssertEqual(recipe.title, expected.title)
        XCTAssertEqual(recipe.ingredientGroups.map(\.ingredients), expected.ingredientGroups.map(\.ingredients))
        XCTAssertEqual(recipe.directions, expected.directions)
        XCTAssertEqual(recipe.notes, expected.notes)
    }

    // MARK: - Errors

    func testEmptyText() {
        assertThrows(.empty, "")
        assertThrows(.empty, "  \n\n\t ")
    }

    func testTooLong() {
        assertThrows(.tooLong, String(repeating: "a", count: RecipeTextImporter.maxLength + 1))
        // At the limit the text is read, and this one holds no recipe.
        assertThrows(.noRecipe, String(repeating: "a", count: RecipeTextImporter.maxLength))
    }

    func testNoRecipe() {
        assertThrows(.noRecipe, "Thanks for lunch yesterday! See you Thursday.")
        assertThrows(.noRecipe, """
        # Meeting notes
        ## Agenda
        - Budget
        - Hiring
        """)
    }

    func testErrorMessages() {
        XCTAssertEqual(RecipeTextImporter.ImportError.empty.localizedDescription, "There's no text to read.")
        XCTAssertEqual(RecipeTextImporter.ImportError.tooLong.localizedDescription, "This is too long to be one recipe.")
        XCTAssertEqual(RecipeTextImporter.ImportError.noRecipe.localizedDescription,
                       "Couldn't find ingredients or steps in this text.")
    }

    func testWindowsLineEndings() throws {
        let recipe = try read(example.replacingOccurrences(of: "\n", with: "\r\n"))
        XCTAssertEqual(recipe.title, "Lemon Ricotta Pancakes")
        XCTAssertEqual(recipe.directions.count, 3)
    }

    // MARK: - Replies copied from assistants, with no prompt

    /// A reply saved from an assistant's own Copy button, with no Cookbo prompt.
    private func reply(_ name: String) throws -> ParsedRecipe {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/AssistantReplies/\(name).txt")
        return try read(try String(contentsOf: url, encoding: .utf8))
    }

    func testChatGPTReply() throws {
        // Bare headings, unbulleted group names, a short title over each step's
        // paragraph, link captions between steps, serving ideas and tips after.
        let recipe = try reply("chatgpt-chicken-tikka-masala")
        XCTAssertEqual(recipe.title, "Homemade Chicken Tikka Masala")
        XCTAssertEqual(recipe.ingredientGroups.map(\.name),
                       ["For the chicken marinade", "For the tikka masala sauce", "For garnish"])
        XCTAssertEqual(recipe.ingredientGroups.map(\.ingredients.count), [11, 15, 3])
        XCTAssertEqual(recipe.directions.count, 6)
        XCTAssertEqual(recipe.directions.first, "Marinate the chicken: Mix yogurt, lemon juice, garlic, ginger, "
                       + "and all marinade spices. Add chicken and coat well. Cover and refrigerate for at least "
                       + "30 minutes (overnight is even better).")
        XCTAssertTrue(recipe.directions[5].hasPrefix("Combine and serve: "))
        XCTAssertFalse(recipe.directions.contains { $0.contains("RecipeTin") })
        XCTAssertTrue(recipe.notes.hasPrefix("This is a rich, creamy"))
        XCTAssertTrue(recipe.notes.contains("What to serve with it"))
        XCTAssertTrue(recipe.notes.contains("- Use chicken thighs:"))
        XCTAssertTrue(recipe.notes.hasSuffix("adding a splash of cream or water if needed."))
    }

    func testGeminiReply() throws {
        // Ingredients in a table grouped by a category column, and no title.
        let recipe = try reply("gemini-banana-bread")
        XCTAssertEqual(recipe.title, "Untitled Recipe")
        XCTAssertEqual(recipe.ingredientGroups.map(\.name), ["Wet", "Dry", "Mix-ins"])
        XCTAssertEqual(recipe.ingredientGroups.map(\.ingredients.count), [6, 4, 1])
        XCTAssertEqual(recipe.ingredients.first, "3 large (~1 ½ cups) Overripe bananas (mashed)")
        XCTAssertEqual(recipe.directions.count, 5)
        XCTAssertTrue(recipe.directions[0].hasPrefix("Prep oven and pan: 10 minutes. Preheat your oven"))
        XCTAssertTrue(recipe.notes.hasPrefix("A classic, ultra-moist loaf"))
        XCTAssertTrue(recipe.notes.hasSuffix("so you don't overbake the loaf."))
    }

    func testClaudeRecipeCard() throws {
        // Capitalised bare headings and • bullets.
        let recipe = try reply("claude-shakshuka")
        XCTAssertEqual(recipe.title, "Shakshuka")
        XCTAssertEqual(recipe.ingredients.count, 13)
        XCTAssertEqual(recipe.ingredients.first, "2 tablespoons olive oil")
        XCTAssertEqual(recipe.directions.count, 6)
        XCTAssertTrue(recipe.directions[0].hasPrefix("Soften the vegetables: Heat 2 tablespoons"))
        XCTAssertTrue(recipe.notes.hasPrefix("Eggs gently poached"))
        XCTAssertTrue(recipe.notes.hasSuffix("reheated before adding the eggs."))
    }

    func testBareHeadingsNeedABulletedList() throws {
        // With bullets, "Ingredients" on its own line is a heading…
        let bulleted = try read("""
        Toast

        Ingredients
        - Bread

        Instructions
        1. Toast it.
        """)
        XCTAssertEqual(bulleted.ingredients, ["Bread"])
        XCTAssertEqual(bulleted.directions, ["Toast it."])

        // …and an ingredient that happens to be named like one is not.
        let notAHeading = try read("""
        ## Ingredients
        - Notes of vanilla
        ## Steps
        1. Stir.
        """)
        XCTAssertEqual(notAHeading.ingredients, ["Notes of vanilla"])
    }

    func testTableWithoutAHeader() throws {
        let recipe = try read("""
        # Toast
        ## Ingredients
        | 2 slices | Bread |
        | 1 tbsp | Butter |
        ## Directions
        1. Toast and butter.
        """)
        XCTAssertEqual(recipe.ingredients, ["2 slices, Bread", "1 tbsp, Butter"])
    }

    func testTableWithExtraColumns() throws {
        let recipe = try read("""
        # Toast
        ## Ingredients
        | Ingredient | Amount | Notes |
        |:--|--:|---|
        | Bread | 2 slices | sourdough |
        | Butter | 1 tbsp | |
        ## Directions
        1. Toast and butter.
        """)
        XCTAssertEqual(recipe.ingredients, ["2 slices Bread, sourdough", "1 tbsp Butter"])
        XCTAssertEqual(recipe.ingredientGroups.map(\.name), [""])
    }

    func testLinesBetweenNumberedSteps() throws {
        let recipe = try read("""
        # Toast
        ## Ingredients
        - Bread
        ## Directions
        Bread Basics - Some Site

        1. Toast the bread

        Until golden.

        Butter Guide | Another Site

        2. Butter it.

        Serve right away.

        Goes well with
        - Jam
        """)
        XCTAssertEqual(recipe.directions, ["Toast the bread: Until golden.", "Butter it."])
        XCTAssertEqual(recipe.notes, "Serve right away.\n\nGoes well with\n- Jam")
    }

    func testUnnumberedLinesAreSeparateSteps() throws {
        // Lines that each end a sentence are steps of their own; a line that
        // stops mid-sentence was wrapped and joins the next.
        let recipe = try read("""
        # Toast
        ## Ingredients
        - Bread
        ## Method
        Toast the bread.
        Butter it while
        it's hot.
        """)
        XCTAssertEqual(recipe.directions, ["Toast the bread.", "Butter it while it's hot."])
    }

    func testASentenceIsNotATitle() throws {
        let recipe = try read("""
        A quick loaf that needs no mixer.

        ## Ingredients
        - Flour
        ## Steps
        1. Bake.
        """, fallbackTitle: "Quick Bread")
        XCTAssertEqual(recipe.title, "Quick Bread")
        XCTAssertEqual(recipe.notes, "A quick loaf that needs no mixer.")
    }

    // MARK: - Replies to "Write it for Cookbo: cookbo.app/llms.txt"

    func testChatGPTReplyToTheShortPrompt() throws {
        let recipe = try reply("chatgpt-with-llms-txt")
        XCTAssertEqual(recipe.title, "Chicken Tikka Masala")
        XCTAssertEqual(recipe.prepDuration, 25 * 60)
        XCTAssertEqual(recipe.cookDuration, 35 * 60)
        XCTAssertEqual(recipe.ingredientGroups.map(\.name),
                       ["For the chicken marinade", "For the masala sauce", "For serving"])
        XCTAssertEqual(recipe.ingredientGroups.map(\.ingredients.count), [12, 17, 3])
        XCTAssertEqual(recipe.directions.count, 9)
        XCTAssertTrue(recipe.notes.hasPrefix("- Servings: 4–6."))
    }

    func testGeminiReplyToTheShortPrompt() throws {
        // The recipe in a fenced block, with a walkthrough after it.
        let recipe = try reply("gemini-with-llms-txt")
        XCTAssertEqual(recipe.title, "Classic Brown Sugar Banana Bread")
        XCTAssertEqual(recipe.prepDuration, 15 * 60)
        XCTAssertEqual(recipe.cookDuration, 55 * 60)
        XCTAssertEqual(recipe.ingredients.count, 11)
        XCTAssertEqual(recipe.directions.count, 8)
        XCTAssertFalse(recipe.notes.contains("Walkthrough"))
    }

    func testTwoTimesOnOneLineWithoutASeparator() throws {
        let recipe = try read("""
        # Toast
        Prep: 2 minutes Cook: 3 minutes
        ## Ingredients
        - Bread
        ## Directions
        1. Toast it.
        """)
        XCTAssertEqual(recipe.prepDuration, 2 * 60)
        XCTAssertEqual(recipe.cookDuration, 3 * 60)
    }

    // MARK: - A cookbook page photographed, written up by ChatGPT

    // A made-up page, laid out as ChatGPT wrote up a real one: its Writing
    // block copies with no bullets or numbers; the whole message copies with
    // both, under a "Writing" label. Real pages stay out of the repository.
    private let writtenUp = """
    Lentil Walnut Loaf

    A hearty centerpiece for a holiday table.

    Preparation time: 25 minutes
    Baking time: 40–50 minutes
    Oven temperature: 375°F
    Serves: 6
    Makes: 1 loaf pan
    Season: All year

    Ingredients
    ¾ cup celery, chopped
    2 cloves garlic, sliced
    1 cup walnuts
    1½ cups cooked lentils
    ½ cup rolled oats
    2 tablespoons soy sauce
    1 tablespoon tomato paste
    1 teaspoon dried oregano
    ½ teaspoon salt
    Instructions
    Preheat oven: Preheat oven to 375°F.
    Prepare the base: Place the celery and garlic in a blender. Blend until fine.
    Add walnuts: Add the walnuts and blend until well mixed and crumbly.
    Combine ingredients: Turn the mixture into a mixing bowl and stir in the lentils, oats, soy sauce, tomato paste, oregano, and salt.
    Prepare the pan: Press the mixture into an oiled 8" × 4" loaf pan.
    First bake: Bake at 375°F for 25 minutes.
    Finish baking: Uncover and bake another 15–25 minutes, until firm.
    Serve: Let rest briefly before slicing.
    Serving Suggestions

    Serve with mushroom gravy or cranberry relish.

    Top slices with chopped chives before serving.
    """

    private func assertLentilLoaf(_ recipe: ParsedRecipe, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(recipe.title, "Lentil Walnut Loaf", file: file, line: line)
        XCTAssertEqual(recipe.prepDuration, 25 * 60, file: file, line: line)
        XCTAssertEqual(recipe.cookDuration, 50 * 60, file: file, line: line)
        XCTAssertEqual(recipe.ingredients.count, 9, file: file, line: line)
        XCTAssertEqual(recipe.ingredients.first, "¾ cup celery, chopped", file: file, line: line)
        XCTAssertEqual(recipe.directions.count, 8, file: file, line: line)
        XCTAssertEqual(recipe.directions.last, "Serve: Let rest briefly before slicing.", file: file, line: line)
        XCTAssertTrue(recipe.notes.contains("Serving Suggestions"), file: file, line: line)
        XCTAssertTrue(recipe.notes.contains("Top slices with chopped chives"), file: file, line: line)
    }

    func testPhotoReply_copiedFromTheWritingBlock() throws {
        // No bullets or numbers: the caption parser reads it, and the serving
        // suggestions it took for steps go to Notes.
        assertLentilLoaf(try read(writtenUp))
    }

    func testPhotoReply_copiedWholeMessage() throws {
        // ChatGPT's "Writing" label over the block isn't the title.
        assertLentilLoaf(try read("""
        Absolutely! Here's the recipe typed up and formatted for easy saving or printing.

        Writing

        Lentil Walnut Loaf

        A hearty centerpiece for a holiday table.

        Preparation time: 25 minutes
        Baking time: 40–50 minutes
        Oven temperature: 375°F
        Serves: 6
        Makes: 1 loaf pan
        Season: All year

        Ingredients

        - ¾ cup celery, chopped
        - 2 cloves garlic, sliced
        - 1 cup walnuts
        - 1½ cups cooked lentils
        - ½ cup rolled oats
        - 2 tablespoons soy sauce
        - 1 tablespoon tomato paste
        - 1 teaspoon dried oregano
        - ½ teaspoon salt

        Instructions

        1. Preheat oven: Preheat oven to 375°F.
        2. Prepare the base: Place the celery and garlic in a blender. Blend until fine.
        3. Add walnuts: Add the walnuts and blend until well mixed and crumbly.
        4. Combine ingredients: Turn the mixture into a mixing bowl and stir in the lentils, oats, soy sauce, tomato paste, oregano, and salt.
        5. Prepare the pan: Press the mixture into an oiled 8" × 4" loaf pan.
        6. First bake: Bake at 375°F for 25 minutes.
        7. Finish baking: Uncover and bake another 15–25 minutes, until firm.
        8. Serve: Let rest briefly before slicing.

        Serving Suggestions

        Serve with mushroom gravy or cranberry relish.

        Top slices with chopped chives before serving.
        """))
    }

    func testBakingTimeIsTheCookTime() throws {
        let recipe = try read("""
        # Loaf
        Preparation time: 35 minutes Baking time: 50–60 minutes Preheat oven to 350°
        ## Ingredients
        - Flour
        ## Directions
        1. Bake.
        """)
        XCTAssertEqual(recipe.prepDuration, 35 * 60)
        XCTAssertEqual(recipe.cookDuration, 60 * 60)
        XCTAssertEqual(recipe.notes, "Preheat oven to 350°")
    }

    func testServingIdeasInLooseTextGoToNotes() throws {
        let recipe = try read("""
        Toast
        Ingredients
        2 slices bread
        Directions
        Toast the bread.
        Butter it.
        Serving ideas
        Serve with jam.
        """)
        XCTAssertEqual(recipe.directions, ["Toast the bread.", "Butter it."])
        XCTAssertTrue(recipe.notes.hasSuffix("Serving ideas\nServe with jam."))
    }

    func testATimeLabelInsideAStepStaysInTheStep() throws {
        let recipe = try read("""
        Loaf
        Ingredients
        1 cup flour
        Instructions
        Prepare the pan: Oil a loaf pan.
        First bake: Cover with foil and bake for 30 minutes.
        """)
        XCTAssertEqual(recipe.cookDuration, 0)
        XCTAssertEqual(recipe.directions.last, "First bake: Cover with foil and bake for 30 minutes.")
    }

    func testTimeWithHoursAndMinutesStaysWhole() throws {
        let recipe = try read("""
        # Stew
        Cook: 1 hr 15 min, Prep: 20 min
        ## Ingredients
        - Beef
        ## Directions
        1. Stew it.
        """)
        XCTAssertEqual(recipe.cookDuration, 75 * 60)
        XCTAssertEqual(recipe.prepDuration, 20 * 60)
    }

    // MARK: - Pages that name their ingredients inside the steps

    func testLiveTextOfACookbookPage() throws {
        // A made-up page read as Live Text read a real one: a schedule slip in
        // the background above the title, the title's ornament read as "*", a
        // misread "3/¾", side-by-side details read in turns, wrapped lines,
        // and the page number and chapter at the foot.
        let recipe = try read("""
        NOOIT
        Meditation- Ter
        12:30
        Lunch
        * Lentil Walnut Loaf
        A hearty centerpiece for a holiday table.
        Preparation time: 25 minutes
        Serves: 6
        Baking time: 40-50 minutes
        Makes: 1 loaf pan
        Preheat oven to 375°
        All Year
        Place in a blender:
        3/¾ cup celery, chopped
        2 cloves garlic, sliced
        Blend until fine. Add:
        1 cup walnuts
        Blend until well mixed and crumbly. Turn the mixture
        into a mixing bowl. Stir in until evenly moistened:
        1½ cups cooked lentils
        ½ cup rolled oats
        2 tablespoons soy sauce
        1 tablespoon tomato paste
        1 teaspoon dried oregano
        ½ teaspoon salt
        Press into an oiled 8" × 4" loaf pan. Bake at 375° for 25 minutes,
        then uncover and bake 15-25 minutes more until firm.
        Serving ideas: Serve with mushroom gravy or
        cranberry relish. Top with chopped chives.
        64
        Mains
        """)
        XCTAssertEqual(recipe.title, "Lentil Walnut Loaf")
        XCTAssertEqual(recipe.prepDuration, 25 * 60)
        XCTAssertEqual(recipe.cookDuration, 50 * 60)
        XCTAssertEqual(recipe.ingredients.count, 9)
        XCTAssertEqual(recipe.ingredients[1], "2 cloves garlic, sliced")
        XCTAssertEqual(recipe.ingredients.last, "½ teaspoon salt")
        XCTAssertEqual(recipe.directions.count, 5)
        XCTAssertEqual(recipe.directions[0], "Preheat oven to 375°")
        XCTAssertEqual(recipe.directions[1], "Place in a blender: 3/¾ cup celery, chopped; 2 cloves garlic, sliced.")
        XCTAssertEqual(recipe.directions[2], "Blend until fine. Add: 1 cup walnuts.")
        XCTAssertTrue(recipe.directions[3].hasPrefix("Blend until well mixed and crumbly. Turn the mixture into a mixing bowl."))
        XCTAssertTrue(recipe.directions[4].hasSuffix("then uncover and bake 15-25 minutes more until firm."))
        XCTAssertTrue(recipe.notes.hasPrefix("A hearty centerpiece for a holiday table."))
        XCTAssertTrue(recipe.notes.hasSuffix("Serve with mushroom gravy or cranberry relish. Top with chopped chives."))
        XCTAssertFalse(recipe.notes.contains("Lunch"))
        XCTAssertFalse(recipe.notes.contains("Mains"))
    }

    func testTranscribedPageWithIngredientsRunTogether() throws {
        // ChatGPT's copy of a word-for-word transcription joins the lines of each list.
        let recipe = try read("""
        Lentil Walnut Loaf

        A hearty centerpiece for a holiday table.

        Preparation time: 25 minutes Baking time: 40–50 minutes Preheat oven to 375°

        Serves: 6 Makes: 1 loaf pan All Year

        Place in a blender:

        ¾ cup celery, chopped 2 cloves garlic, sliced

        Blend until fine. Add:

        1 cup walnuts

        Blend until well mixed and crumbly. Turn the mixture into a mixing bowl. Stir in until evenly moistened:

        1½ cups cooked lentils ½ cup rolled oats 2 tablespoons soy sauce 1 tablespoon tomato paste 1 teaspoon dried oregano ½ teaspoon salt

        Press into an oiled 8" x 4" loaf pan. Bake at 375° for 25 minutes, then uncover and bake 15–25 minutes more until firm.

        Serving ideas: Serve with mushroom gravy or cranberry relish. Top with chopped chives.
        """)
        XCTAssertEqual(recipe.title, "Lentil Walnut Loaf")
        XCTAssertEqual(recipe.cookDuration, 50 * 60)
        XCTAssertEqual(recipe.ingredients.count, 9)
        XCTAssertEqual(Array(recipe.ingredients.prefix(2)), ["¾ cup celery, chopped", "2 cloves garlic, sliced"])
        XCTAssertEqual(recipe.ingredients[4], "½ cup rolled oats")
        XCTAssertEqual(recipe.directions.count, 5)
    }

    func testWovenPage_ingredientWithoutAnAmountAndAFooter() throws {
        let recipe = try read("""
        Buttered Noodles
        Bring to a boil in a large pot:
        4 quarts water
        1 tablespoon salt
        Add and cook until tender:
        1 pound egg noodles
        Drain and toss with:
        3 tablespoons butter
        Black pepper to taste
        Serve at once.
        12 Pasta
        """)
        XCTAssertEqual(recipe.title, "Buttered Noodles")
        XCTAssertEqual(recipe.ingredients, ["4 quarts water", "1 tablespoon salt", "1 pound egg noodles",
                                            "3 tablespoons butter", "Black pepper to taste"])
        XCTAssertEqual(recipe.directions, [
            "Bring to a boil in a large pot: 4 quarts water; 1 tablespoon salt.",
            "Add and cook until tender: 1 pound egg noodles.",
            "Drain and toss with: 3 tablespoons butter; Black pepper to taste.",
            "Serve at once.",
        ])
    }

    func testWovenPage_amountsInBracketsStayWithTheirIngredient() throws {
        let recipe = try read("""
        Flatbread
        Whisk in a bowl:
        2 cups flour (about 250 g) 1 teaspoon salt
        Stir in to make a dough:
        3/4 cup warm water
        Knead, rest and roll out.
        """)
        XCTAssertEqual(recipe.ingredients, ["2 cups flour (about 250 g)", "1 teaspoon salt", "3/4 cup warm water"])
    }

    func testGroupLabelsAreNotAWovenPage() throws {
        // "For the dough:" names a group, so the caption parser reads this as before.
        let text = """
        Hand Pies
        For the dough:
        2 cups flour
        1 stick butter
        For the filling:
        1 cup apples
        Roll, fill and bake.
        """
        let recipe = try read(text)
        XCTAssertEqual(recipe.directions, RecipeParserCore.parseInstagramCaption(text).directions)
        XCTAssertFalse(recipe.directions.contains { $0.hasPrefix("For the dough") })
    }

    func testWovenPage_amountsAPhotoMisreads() {
        // "1" set in some typefaces reads as "I", and "¾" can lose its numerals
        let recipe = RecipeTextImporter.wovenRecipe(fromText: """
        Honey Butter
        Place in a bowl:
        / cup butter, softened
        I tablespoon honey
        Mash until smooth. Add:
        I cup chopped walnuts
        Spread on warm toast.
        """)
        XCTAssertEqual(recipe?.ingredients, ["/ cup butter, softened", "I tablespoon honey", "I cup chopped walnuts"])
        XCTAssertEqual(recipe?.directions.count, 3)
    }

    func testWovenPage_anInstructionTheCameraGarbledDoesntSwallowTheIngredients() {
        // The line over the second list came out as nonsense with no colon
        let recipe = RecipeTextImporter.wovenRecipe(fromText: """
        Loaf
        Place in a blender:
        3/4 cup celery
        2 cloves garlic
        Blend until fine. Add:
        1 cup walnuts
        Put a tie Well. mined mix top we fine, fur mixture
        1 cup cooked lentils
        1/2 cup oats
        1 teaspoon salt
        Pour into a loaf pan and bake at 350° for
        30 minutes. Cool before slicing.
        """)
        XCTAssertEqual(recipe?.ingredients, [
            "3/4 cup celery", "2 cloves garlic", "1 cup walnuts",
            "1 cup cooked lentils", "1/2 cup oats", "1 teaspoon salt",
        ])
        XCTAssertEqual(recipe?.directions.last, "Pour into a loaf pan and bake at 350° for 30 minutes. Cool before slicing.")
    }
}
