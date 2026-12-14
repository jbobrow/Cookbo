import XCTest

// PhotoRecipeAssembler and RecipeTextImporter are compiled directly into this target.

/// The assembler keeps the page's words for what the on-device model sorted.
/// These pages are made up; photos of real cookbook pages stay out of the
/// repository.
final class PhotoRecipeAssemblerTests: XCTestCase {

    private func lines(_ texts: [String]) -> [RecognizedLine] {
        texts.map { RecognizedLine(text: $0) }
    }

    private func assemble(_ lines: [RecognizedLine], _ draft: PhotoRecipeDraft) -> PhotoRecipe {
        PhotoRecipeAssembler.recipe(from: [(lines, draft)])
    }

    private let page = [
        "SOUPS",
        "Tomato Soup",
        "Serves 4",
        "Prep time: 10 minutes",
        "Cook time: 30 minutes",
        "I tbsp olive oil",
        "1 onion, finely",
        "chopped",
        "2 cups crushed",
        "tomatoes",
        "Sea salt",
        "A bright soup for a cold night, ready in",
        "under an hour.",
        "1. Warm the oil in a large pot and cook the onion until soft,",
        "about 8 minutes.",
        "2. Add the tomatoes and simmer for 20 minutes. Season to taste.",
        "42",
    ]

    func testKeepsThePagesWords() {
        let draft = PhotoRecipeDraft(
            title: "Tomato Soup",
            servings: "Serves 4",
            prepTime: "10 minutes",
            cookTime: "30 minutes",
            ingredientGroups: [.init(name: "", ingredients: [
                "1 tbsp olive oil", "1 onion, finely chopped", "2 cups crushed tomatoes", "Sea salt",
            ])],
            // The model added a word, dropped one and kept the numbers
            steps: [
                "1. Warm the oil in a large pot and then cook the onion until soft, about 8 minutes.",
                "2. Add tomatoes and simmer for 20 minutes. Season to taste.",
            ],
            notes: ["A bright soup for a cold night, ready in under an hour."]
        )
        let result = assemble(lines(page), draft)
        let recipe = result.recipe
        XCTAssertEqual(recipe.title, "Tomato Soup")
        XCTAssertEqual(recipe.prepDuration, 10 * 60)
        XCTAssertEqual(recipe.cookDuration, 30 * 60)
        XCTAssertEqual(recipe.ingredients, ["1 tbsp olive oil", "1 onion, finely chopped", "2 cups crushed tomatoes", "Sea salt"])
        XCTAssertEqual(recipe.directions, [
            "Warm the oil in a large pot and cook the onion until soft, about 8 minutes.",
            "Add the tomatoes and simmer for 20 minutes. Season to taste.",
        ])
        XCTAssertEqual(recipe.notes, "Serves 4\n\nA bright soup for a cold night, ready in under an hour.")
        XCTAssertTrue(result.toCheck.isEmpty)
    }

    func testAStepTheModelStartedLateKeepsItsFirstWords() {
        let page = lines([
            "Lemonade",
            "1 cup lemon juice",
            "For the syrup, warm the sugar and water until clear. Cool.",
            "Stir in the juice and serve over ice.",
        ])
        let draft = PhotoRecipeDraft(
            title: "Lemonade",
            ingredientGroups: [.init(name: "", ingredients: ["1 cup lemon juice"])],
            steps: ["Warm the sugar and water until clear. Cool.", "Stir in the juice and serve over ice."]
        )
        XCTAssertEqual(assemble(page, draft).recipe.directions.first, "For the syrup, warm the sugar and water until clear. Cool.")
    }

    func testTimesOnlyWhenThePageLabelsThem() {
        let page = lines([
            "Pasta",
            "8 oz spaghetti",
            "Boil the spaghetti until tender, about 9 minutes.",
        ])
        let draft = PhotoRecipeDraft(
            title: "Pasta", cookTime: "about 9 minutes",
            ingredientGroups: [.init(name: "", ingredients: ["8 oz spaghetti"])],
            steps: ["Boil the spaghetti until tender, about 9 minutes."]
        )
        XCTAssertEqual(assemble(page, draft).recipe.cookDuration, 0)
    }

    func testGroupNamesMustBeHeadingsOnThePage() {
        let page = lines([
            "Fried Tofu",
            "1 block tofu",
            "Sauce",
            "2 tbsp soy sauce",
            "Fry the tofu. Pour over the sauce.",
        ])
        let draft = PhotoRecipeDraft(
            title: "Fried Tofu",
            // "Tofu" appears on the page, but not as a heading; the page's groups come in its order
            ingredientGroups: [
                .init(name: "Sauce", ingredients: ["2 tbsp soy sauce"]),
                .init(name: "Tofu", ingredients: ["1 block tofu"]),
            ],
            steps: ["Fry the tofu. Pour over the sauce."]
        )
        let recipe = assemble(page, draft).recipe
        XCTAssertEqual(recipe.ingredientGroups.map(\.name), ["", "Sauce"])
        XCTAssertEqual(recipe.ingredientGroups.map(\.ingredients), [["1 block tofu"], ["2 tbsp soy sauce"]])
    }

    func testAnIngredientTheModelLeftOutIsPickedUpAndMarked() {
        let page = lines([
            "Fried Tofu",
            "SERVES 2",
            "1 block tofu",
            "Sauce",
            "2 tbsp soy sauce",
            "1 tsp potato",
            "starch",
            "Fry the tofu. Pour over the sauce.",
        ])
        let draft = PhotoRecipeDraft(
            title: "Fried Tofu",
            ingredientGroups: [.init(name: "", ingredients: ["1 block tofu"])],
            steps: ["Fry the tofu. Pour over the sauce."]
        )
        let result = assemble(page, draft)
        XCTAssertEqual(result.recipe.ingredientGroups.map(\.name), ["", "Sauce"])
        XCTAssertEqual(result.recipe.ingredientGroups.last?.ingredients, ["2 tbsp soy sauce", "1 tsp potato starch"])
        XCTAssertEqual(result.toCheck, ["2 tbsp soy sauce", "1 tsp potato starch"])
    }

    func testAnUnsureFractionIsMarked() {
        // The recognizer's second reading disagrees about the fraction
        let page = [
            RecognizedLine(text: "Dip"),
            RecognizedLine(text: "1¼ cups white beans", alternatives: ["1¾ cups white beans"]),
            RecognizedLine(text: "¼ cup mint", alternatives: ["¼ cup mint."]),
            RecognizedLine(text: "Blend until smooth."),
        ]
        let draft = PhotoRecipeDraft(
            title: "Dip",
            ingredientGroups: [.init(name: "", ingredients: ["1¼ cups white beans", "¼ cup mint"])],
            steps: ["Blend until smooth."]
        )
        XCTAssertEqual(assemble(page, draft).toCheck, ["1¼ cups white beans"])
    }

    func testWhatIsntOnThePageIsKeptAndMarked() {
        let page = lines(["Toast", "2 slices bread", "Toast the bread."])
        let draft = PhotoRecipeDraft(
            title: "Toast",
            ingredientGroups: [.init(name: "", ingredients: ["2 slices bread", "1 tbsp butter"])],
            steps: ["Toast the bread."]
        )
        let result = assemble(page, draft)
        XCTAssertEqual(result.recipe.ingredients, ["2 slices bread", "1 tbsp butter"])
        XCTAssertEqual(result.toCheck, ["1 tbsp butter"])
    }

    func testAWordBrokenAcrossLinesIsJoined() {
        let page = lines([
            "Beans",
            "1 can no-",
            "salt beans, drained",
            "Warm the beans with a spoon-",
            "ful of oil.",
        ])
        let draft = PhotoRecipeDraft(
            title: "Beans",
            ingredientGroups: [.init(name: "", ingredients: ["1 can no-salt beans, drained"])],
            steps: ["Warm the beans with a spoonful of oil."]
        )
        let recipe = assemble(page, draft).recipe
        XCTAssertEqual(recipe.ingredients, ["1 can no-salt beans, drained"])
        XCTAssertEqual(recipe.directions, ["Warm the beans with a spoonful of oil."])
    }

    func testHeadingsAreNotStepsOrNotes() {
        let page = lines(["Toast", "2 slices bread", "Toast the bread.", "BREAKFAST"])
        let draft = PhotoRecipeDraft(
            title: "Toast",
            ingredientGroups: [.init(name: "", ingredients: ["2 slices bread"])],
            steps: ["Toast the bread.", "BREAKFAST"],
            notes: ["BREAKFAST"]
        )
        let recipe = assemble(page, draft).recipe
        XCTAssertEqual(recipe.directions, ["Toast the bread."])
        XCTAssertEqual(recipe.notes, "")
    }

    func testTitles() {
        XCTAssertEqual(PhotoRecipeAssembler.cleanTitle("* Lentil Walnut Loaf"), "Lentil Walnut Loaf")
        XCTAssertEqual(PhotoRecipeAssembler.cleanTitle("HARISSA-ROASTED CARROT AND WHITE BEAN DIP"),
                       "Harissa-Roasted Carrot and White Bean Dip")
        XCTAssertEqual(PhotoRecipeAssembler.cleanTitle("FRIED TOFU / WITH DASHI"), "Fried Tofu with Dashi")
        XCTAssertEqual(PhotoRecipeAssembler.cleanTitle("Kale Tabbouleh Salad"), "Kale Tabbouleh Salad")
    }

    func testOddAmountsAreMarked() {
        XCTAssertTrue(PhotoRecipeAssembler.hasOddAmount("/¾ cup onion"))
        XCTAssertTrue(PhotoRecipeAssembler.hasOddAmount("3/¾ cup onion"))
        XCTAssertFalse(PhotoRecipeAssembler.hasOddAmount("3/4 cup onion"))
        XCTAssertFalse(PhotoRecipeAssembler.hasOddAmount("1 cup/250 ml stock"))
    }

    func testTwoPagesMakeOneRecipe() {
        let first = lines(["Bread", "3 cups flour", "1. Mix the flour and water."])
        let second = lines(["1 cup water", "2. Knead for 10 minutes."])
        let result = PhotoRecipeAssembler.recipe(from: [
            (first, PhotoRecipeDraft(title: "Bread", ingredientGroups: [.init(name: "", ingredients: ["3 cups flour"])],
                                     steps: ["Mix the flour and water."])),
            (second, PhotoRecipeDraft(ingredientGroups: [.init(name: "", ingredients: ["1 cup water"])],
                                      steps: ["Knead for 10 minutes."])),
        ])
        XCTAssertEqual(result.recipe.title, "Bread")
        XCTAssertEqual(result.recipe.ingredients, ["3 cups flour", "1 cup water"])
        XCTAssertEqual(result.recipe.directions, ["Mix the flour and water.", "Knead for 10 minutes."])
    }

    func testOneReadAsIIsFixedEvenWhenTheModelCopiesIt() {
        let page = lines([
            "Salmon",
            "I tbsp sugar",
            "I salmon fillet (1½-2 1b/680g)",
            "1. Mix the sugar with the remaining I tablespoon of oil.",
        ])
        let draft = PhotoRecipeDraft(
            title: "Salmon",
            ingredientGroups: [.init(name: "", ingredients: ["I tbsp sugar", "I salmon fillet (1½-2 1b/680g)"])],
            steps: ["Mix the sugar with the remaining I tablespoon of oil."]
        )
        let recipe = assemble(page, draft).recipe
        XCTAssertEqual(recipe.ingredients, ["1 tbsp sugar", "1 salmon fillet (1½-2 lb/680g)"])
        XCTAssertEqual(recipe.directions, ["Mix the sugar with the remaining 1 tablespoon of oil."])
    }

    func testMentionsInStepsAreNotIngredients() {
        let page = lines([
            "Salmon",
            "1½ tsp paprika",
            "½ cup/110g sour",
            "cream",
            "1. Put the limes and 1 teaspoon of the paprika into a grinder.",
            "2. Spoon the sour cream over the top.",
        ])
        let draft = PhotoRecipeDraft(
            title: "Salmon",
            // The model also listed amounts from the steps, and left the ½ off one
            ingredientGroups: [.init(name: "", ingredients: [
                "1½ tsp paprika", "cup/110g sour cream", "1 teaspoon of the paprika", "sour cream",
            ])],
            steps: ["Put the limes and 1 teaspoon of the paprika into a grinder.", "Spoon the sour cream over the top."]
        )
        let recipe = assemble(page, draft).recipe
        XCTAssertEqual(recipe.ingredients, ["1½ tsp paprika", "½ cup/110g sour cream"])
        XCTAssertEqual(recipe.directions, [
            "Put the limes and 1 teaspoon of the paprika into a grinder.",
            "Spoon the sour cream over the top.",
        ])
    }

    func testSubstitutionsTheModelListedAsIngredientsAreNotes() {
        let page = lines([
            "Noodles",
            "200 g soba noodles",
            "Boil the noodles.",
            "Substitute",
            "Soba: udon or somen noodles",
            "Note: You can eat this dish as you wish, hot or cold, with the sauce on the side.",
        ])
        let draft = PhotoRecipeDraft(
            title: "Noodles",
            ingredientGroups: [
                .init(name: "", ingredients: ["200 g soba noodles"]),
                .init(name: "Substitute", ingredients: [
                    "udon or somen noodles",
                    "You can eat this dish as you wish, hot or cold, with the sauce on the side.",
                ]),
            ],
            steps: ["Boil the noodles."]
        )
        let recipe = assemble(page, draft).recipe
        XCTAssertEqual(recipe.ingredients, ["200 g soba noodles"])
        XCTAssertEqual(recipe.ingredientGroups.map(\.name), [""])
        XCTAssertTrue(recipe.notes.contains("Substitute\nSoba: udon or somen noodles"))
        XCTAssertTrue(recipe.notes.contains("Note: You can eat this dish as you wish"))
    }

    func testAnIntroductionSentenceFiledAsAnIngredientIsANote() {
        let page = lines([
            "Toast",
            "A simple breakfast that is ready in five minutes flat, every time.",
            "2 slices bread",
            "Toast the bread.",
        ])
        let draft = PhotoRecipeDraft(
            title: "Toast",
            ingredientGroups: [.init(name: "", ingredients: [
                "2 slices bread", "that is ready in five minutes flat, every time.",
            ])],
            steps: ["Toast the bread."]
        )
        let recipe = assemble(page, draft).recipe
        XCTAssertEqual(recipe.ingredients, ["2 slices bread"])
        XCTAssertEqual(recipe.notes, "A simple breakfast that is ready in five minutes flat, every time.")
    }

    func testMisreadNumbers() {
        XCTAssertEqual(PhotoRecipeAssembler.fixingMisreadNumbers("I small garlic clove", isIngredient: true), "1 small garlic clove")
        XCTAssertEqual(PhotoRecipeAssembler.fixingMisreadNumbers("loosened with I tbsp water", isIngredient: true), "loosened with 1 tbsp water")
        XCTAssertEqual(PhotoRecipeAssembler.fixingMisreadNumbers("lime, juiced", isIngredient: true), "lime, juiced")
        XCTAssertEqual(PhotoRecipeAssembler.fixingMisreadNumbers("I never liked it, as I really disliked mussels.", isIngredient: false),
                       "I never liked it, as I really disliked mussels.")
        XCTAssertEqual(PhotoRecipeAssembler.fixingMisreadNumbers("Roast for I hour.", isIngredient: false), "Roast for 1 hour.")
    }

    func testALineTheModelRepeatsIsDropped() {
        let page = lines([
            "Salmon",
            "½ cup sour cream, loosened with",
            "I tbsp water",
            "1. Mix with ¼ cup of the oil.",
        ])
        let draft = PhotoRecipeDraft(
            title: "Salmon",
            // The water again, worded its own way, after the sour cream took it
            ingredientGroups: [.init(name: "", ingredients: [
                "½ cup sour cream, loosened with 1 tbsp water", "I tbsp of water",
            ])],
            steps: ["Mix with ¼ cup of the oil."]
        )
        let result = assemble(page, draft)
        XCTAssertEqual(result.recipe.ingredients, ["½ cup sour cream, loosened with 1 tbsp water"])
        XCTAssertTrue(result.toCheck.isEmpty)
    }

    func testWhatIsntOnThePageStillGetsItsOneFixed() {
        let page = lines(["Toast", "2 slices bread", "Toast the bread."])
        let draft = PhotoRecipeDraft(
            title: "Toast",
            ingredientGroups: [.init(name: "", ingredients: ["2 slices bread", "I tbsp honey"])],
            steps: ["Toast the bread."]
        )
        let result = assemble(page, draft)
        XCTAssertEqual(result.recipe.ingredients, ["2 slices bread", "1 tbsp honey"])
        XCTAssertEqual(result.toCheck, ["1 tbsp honey"])
    }

    func testAContinuationTheModelListedApartJoinsTheIngredientAbove() {
        let page = lines([
            "Platter",
            "1 carrot, peeled into thin strips",
            "or shredded",
            "50 g (2 oz) all-purpose",
            "flour",
            "sunflower oil, for frying",
            "Arrange everything on a plate.",
        ])
        let draft = PhotoRecipeDraft(
            title: "Platter",
            ingredientGroups: [.init(name: "", ingredients: [
                "1 carrot, peeled into thin strips", "or shredded",
                "50 g (2 oz) all-purpose flour", "sunflower oil, for frying",
            ])],
            steps: ["Arrange everything on a plate."]
        )
        XCTAssertEqual(assemble(page, draft).recipe.ingredients, [
            "1 carrot, peeled into thin strips or shredded",
            "50 g (2 oz) all-purpose flour",
            "sunflower oil, for frying",
        ])
    }

    func testIngredientsListedUnderAnInstructionStayIngredients() {
        // The model wrote the ingredients into the step and left them off its list
        let page = lines([
            "Loaf",
            "Place in food processor:",
            "¾ cup onion",
            "Pulse until chopped. Add and mix until well combined:",
            "1 cup flour",
            "I tsp salt",
            "Bake for 30 minutes.",
        ])
        let draft = PhotoRecipeDraft(
            title: "Loaf",
            ingredientGroups: [.init(name: "", ingredients: ["¾ cup onion"])],
            steps: [
                "Place in food processor: ¾ cup onion",
                "Pulse until chopped. Add and mix until well combined: 1 cup flour, 1 tsp salt",
                "Bake for 30 minutes.",
            ]
        )
        let result = assemble(page, draft)
        XCTAssertEqual(result.recipe.ingredients, ["¾ cup onion", "1 cup flour", "1 tsp salt"])
        XCTAssertEqual(result.recipe.directions.count, 3)
        XCTAssertTrue(result.toCheck.isEmpty)
    }

    // MARK: - Live Text's words in the recognizer's lines

    func testLinesTakeLiveTextsWordsButKeepTheirBreaks() {
        let recognized = lines([
            "11½ tablespoons lemon juice",
            "1¼ cup canola oil",
            "fine sea salt",
            "¼ cup water",
            "Pulse until well combined. Put mixture",
        ])
        // Live Text joined the list into one line, and read the amounts and words better
        let transcript = "1½ tablespoons lemon juice ¼ cup canola oil fine sea salt 1¼ cup water\nPulse until well combined. Put mixture"
        let merged = PhotoRecipeAssembler.lines(recognized, inWordsOf: transcript)
        XCTAssertEqual(merged.map(\.text), [
            "1½ tablespoons lemon juice", "¼ cup canola oil", "fine sea salt", "1¼ cup water", "Pulse until well combined. Put mixture",
        ])
        // Where the recognizer only added a "1", Live Text is trusted; where Live
        // Text has a "1" the recognizer didn't read, the line is marked
        XCTAssertEqual(merged.map(\.isUnsure), [false, false, false, true, false])
    }

    func testAnAmountLiveTextReadsAtTheEdgeIsKept() {
        let merged = PhotoRecipeAssembler.lines(lines(["/¾ cup onion, cut", "3 cloves garlic"]),
                                                inWordsOf: "3/¾ cup onion, cut\n3 cloves garlic")
        XCTAssertEqual(merged.map(\.text), ["3/¾ cup onion, cut", "3 cloves garlic"])
        XCTAssertTrue(merged[0].isUnsure)
    }

    func testAWordBrokenAcrossLinesIsntRepeated() {
        let merged = PhotoRecipeAssembler.lines(lines(["1 can no-", "salt added white beans"]),
                                                inWordsOf: "1 can no-salt added white beans")
        XCTAssertFalse(merged.map(\.text).joined(separator: " ").contains("no-salt no-salt"))
        XCTAssertEqual(merged.count, 2)
    }

    func testLinesLiveTextDoesntShowAreKept() {
        let merged = PhotoRecipeAssembler.lines(lines(["Toast", "2 slices bread"]), inWordsOf: "Something else entirely")
        XCTAssertEqual(merged.map(\.text), ["Toast", "2 slices bread"])
    }

    func testALineReadUnclearlyIsMarked() {
        var garbled = RecognizedLine(text: "Put a tie Well. mined mix top we fine, fur mixture")
        garbled.isUnsure = true
        let page = [
            RecognizedLine(text: "Loaf"),
            RecognizedLine(text: "1 cup flour"),
            garbled,
            RecognizedLine(text: "Bake for 30 minutes."),
        ]
        let draft = PhotoRecipeDraft(
            title: "Loaf",
            ingredientGroups: [.init(name: "", ingredients: ["1 cup flour"])],
            steps: ["Put a tie Well. mined mix top we fine, fur mixture", "Bake for 30 minutes."]
        )
        XCTAssertEqual(assemble(page, draft).toCheck, ["Put a tie Well. mined mix top we fine, fur mixture"])

        // The same for a recipe read the other way, from a page that names its ingredients in its steps
        let read = RecipeTextImporter.ParsedRecipe(
            title: "Loaf", ingredientGroups: [.init(name: "", ingredients: ["1 cup flour"])],
            directions: ["Put a tie Well. mined mix top we fine, fur mixture", "Bake for 30 minutes."],
            sourceURL: "", imageURL: nil, prepDuration: 0, cookDuration: 0, notes: "")
        XCTAssertEqual(PhotoRecipeAssembler.toCheck(in: read, lines: page), ["Put a tie Well. mined mix top we fine, fur mixture"])
    }

    func testLiveTextsWordsDespiteAOneLetterAndAmountDifference() {
        let merged = PhotoRecipeAssembler.lines(lines(["1¼ cup canola o1l", "¼ cup water"]),
                                                inWordsOf: "¼ cup canola oil\n¼ cup water")
        XCTAssertEqual(merged.map(\.text), ["¼ cup canola oil", "¼ cup water"])
        XCTAssertEqual(merged.map(\.isUnsure), [false, false])
    }

    func testReadingsThatDisagreeOnTheAmountAreUnsure() {
        XCTAssertTrue(PhotoRecipeAssembler.isUnsureOfFraction(RecognizedLine(text: "1¼ cup water", alternatives: ["¼ cup water"])))
        XCTAssertFalse(PhotoRecipeAssembler.isUnsureOfFraction(RecognizedLine(text: "1¼ cup water", alternatives: ["cup water", "1¼cup water"])))
        XCTAssertFalse(PhotoRecipeAssembler.isUnsureOfFraction(RecognizedLine(text: "2 eggs", alternatives: ["3 eggs"])))
        // A reading that only adds the doubled "1" isn't a doubt
        XCTAssertFalse(PhotoRecipeAssembler.isUnsureOfFraction(RecognizedLine(text: "¼ cup yeast", alternatives: ["1¼ cup yeast"])))
    }

    func testAFractionThatLostItsSlashIsMarked() {
        XCTAssertTrue(PhotoRecipeAssembler.hasOddAmount("34 cup onion, cut into crescents"))
        XCTAssertTrue(PhotoRecipeAssembler.hasOddAmount("12 teaspoon salt"))
        XCTAssertFalse(PhotoRecipeAssembler.hasOddAmount("12 eggs"))
        XCTAssertFalse(PhotoRecipeAssembler.hasOddAmount("14 ounces (400 g) soba noodles"))
    }

    func testAFractionThatLostItsSlashIsRestoredAndMarked() {
        XCTAssertEqual(PhotoRecipeAssembler.fixingMisreadNumbers("34 cup onion", isIngredient: true), "¾ cup onion")
        XCTAssertEqual(PhotoRecipeAssembler.fixingMisreadNumbers("12 teaspoon salt", isIngredient: true), "½ teaspoon salt")
        XCTAssertEqual(PhotoRecipeAssembler.fixingMisreadNumbers("12 cups water", isIngredient: true), "12 cups water")
        XCTAssertEqual(PhotoRecipeAssembler.fixingMisreadNumbers("12 tbsp butter", isIngredient: true), "12 tbsp butter")

        let page = lines(["Loaf", "34 cup onion", "Bake."])
        let draft = PhotoRecipeDraft(title: "Loaf", ingredientGroups: [.init(name: "", ingredients: ["34 cup onion"])], steps: ["Bake."])
        let result = assemble(page, draft)
        XCTAssertEqual(result.recipe.ingredients, ["¾ cup onion"])
        XCTAssertEqual(result.toCheck, ["¾ cup onion"])
    }
}
