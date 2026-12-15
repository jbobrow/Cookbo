import XCTest

// RecipeParserCore is compiled directly into this target (same as the app and share extension),
// so no module import is needed.

final class RecipeParserTests: XCTestCase {

    /// Half Baked Harvest's Cider Braised Pot Roast, as its JSON-LD publishes
    /// it: the oven method numbered inline in one step, and the Crockpot
    /// method in a section of its own.
    static let potRoastHTML = #"""
        <html><head><script type="application/ld+json">
        {"@context":"https://schema.org","@graph":[{"@type":"Recipe",
        "name":"Cider Braised Pot Roast with Parmesan Sweet Potatoes",
        "description":"Cider Braised Pot Roast with tender beef, apple cider, caramelized onions, and crispy Parmesan sweet potatoes. A cozy fall dinner!",
        "prepTime":"PT30M","cookTime":"PT210M",
        "recipeIngredient":["1 (4 pound)  beef chuck roast","3  yellow onions, thinly sliced"],
        "recipeInstructions":[
          {"@type":"HowToStep","text":"1. Preheat the oven to 325° F. Season the roast with salt and pepper, then coat with flour.2. Arrange the onions and shallots in a large Dutch oven and dot with butter. Set the roast on top. Spread with apple butter. Pour the cider and wine around the roast. Add the carrots and thyme, then arrange the sweet potatoes around and over the roast. 3. Cover and roast for 2 1\/2 to 3 hours, until the beef is fork tender. Remove the sweet potatoes to a baking sheet and increase the oven temperature to 425° F.4. Toss the potatoes with the butter, garlic powder, Parmesan, and sage. Roast for 20 minutes, until crisp.5.  At the same time, return the roast to the oven, uncovered, for 10-15 minutes, until caramelized on top. Add a splash of broth, cider, wine, or water if the pan juices are getting low.6. Spoon the onions and gravy over the roast. Finish with fresh thyme and flaky sea salt. Serve with the crispy sweet potatoes and sage, spooning the browned butter from the baking sheet over the potatoes."},
          {"@type":"HowToSection","name":"The Crockpot","itemListElement":[
            {"@type":"HowToStep","text":"1. Season the roast with salt and pepper, then coat with flour. Add the onions and shallots to the Crockpot and dot with butter. Set the roast on top and spread with apple butter. Pour the cider and wine around the roast. Add the carrots, thyme, and sweet potatoes. 2. Cover and cook on LOW for 6-8 hours or HIGH for 3-4 hours, until the beef is fork tender.3. Remove the sweet potatoes to a baking sheet. Toss with the butter, garlic powder, Parmesan, and sage. Roast at 425° F for 20 minutes, until golden and crisp.4. Spoon the onions and gravy over the roast. Finish with fresh thyme and sea salt. Serve with the crispy sweet potatoes and sage alongside."}
          ]}
        ]}]}
        </script></head><body></body></html>
        """#

    // worker/test/parse.test.js checks the same lines
    func testDecimalAmountsAreTidied() {
        for (published, expected) in [
            ("0.33333334326744 cup butter", "⅓ cup butter"),
            ("0.66666668653488 cup milk", "⅔ cup milk"),
            ("0.5 teaspoon salt", "½ teaspoon salt"),
            (".25 teaspoon celery seed", "¼ teaspoon celery seed"),
            ("1.75 cups chicken broth", "1¾ cups chicken broth"),
            ("0.33 cup sugar", "⅓ cup sugar"),
            ("0.125 teaspoon nutmeg", "⅛ teaspoon nutmeg"),
            ("1.9999999 cups flour", "2 cups flour"),
            ("2.0 eggs", "2 eggs"),
            ("0.5 to 0.75 cup water", "½ to ¾ cup water"),
            ("1 cup plus 0.33333334326744 cup sugar", "1 cup plus ⅓ cup sugar"),
            ("0.41666666 cup cream", "0.417 cup cream"),
            ("0.2 teaspoon saffron", "0.2 teaspoon saffron"),
            ("1.5 kg potatoes", "1.5 kg potatoes"),
            ("0.5-0.75 l stock", "0.5-0.75 l stock"),
            ("236.5882365 ml milk", "237 ml milk"),
            ("1.500 g flour", "1.500 g flour"),
            ("2.5% milk", "2.5% milk"),
            ("1 (14.5 ounce) can tomatoes", "1 (14.5 ounce) can tomatoes"),
            ("2 (9 inch) unbaked pie crusts", "2 (9 inch) unbaked pie crusts"),
            ("1/2 cup flour", "1/2 cup flour"),
        ] {
            XCTAssertEqual(RecipeParserCore.tidyingDecimals(published), expected)
        }
    }

    func testAPagesDecimalAmountsComeInAsFractions() {
        let html = #"""
            <script type="application/ld+json">{"@type":"Recipe","name":"Pie",
            "recipeIngredient":["0.33333334326744 cup butter","1.75 cups chicken broth"],
            "recipeInstructions":"Bake."}</script>
            """#
        let recipe = RecipeParserCore.parseRecipe(html: html, sourceURL: "https://example.com/pie")
        XCTAssertEqual(recipe?.ingredients, ["⅓ cup butter", "1¾ cups chicken broth"])
    }

    func testInlineNumberedStepsAreSplit() {
        let recipe = RecipeParserCore.parseRecipe(html: Self.potRoastHTML, sourceURL: "https://www.halfbakedharvest.com/x/")
        XCTAssertEqual(recipe?.directions.count, 6)
        XCTAssertEqual(recipe?.directions.first, "Preheat the oven to 325° F. Season the roast with salt and pepper, then coat with flour.")
        XCTAssertEqual(recipe?.directions[2].hasPrefix("Cover and roast for 2 1/2 to 3 hours"), true, "the 2 in \"2 1/2\" isn't a step")
        XCTAssertEqual(recipe?.directions[4].hasPrefix("At the same time, return the roast"), true)
    }

    func testAnotherMethodGoesInTheNotes() {
        let recipe = RecipeParserCore.parseRecipe(html: Self.potRoastHTML, sourceURL: "https://www.halfbakedharvest.com/x/")
        XCTAssertFalse(recipe?.directions.contains { $0.contains("Crockpot") } ?? true, "the Crockpot method isn't more steps")
        let notes = recipe?.notes ?? ""
        XCTAssertTrue(notes.hasPrefix("Cider Braised Pot Roast with tender beef"), "the description comes first")
        XCTAssertTrue(notes.contains("\n\nThe Crockpot\n1. Season the roast"))
        XCTAssertTrue(notes.contains("\n2. Cover and cook on LOW for 6-8 hours"))
        XCTAssertTrue(notes.hasSuffix("4. Spoon the onions and gravy over the roast. Finish with fresh thyme and sea salt. Serve with the crispy sweet potatoes and sage alongside."))
    }

    func testSplitNumberedSteps_onlyWhenTheyCountUpFromTheStart() {
        let split = RecipeParserCore.splitNumberedSteps
        XCTAssertEqual(split(["1. Mix the dough. 2. Let it rise."]), ["Mix the dough.", "Let it rise."])
        XCTAssertEqual(split(["Mix the dough. 2. Let it rise."]), ["Mix the dough. 2. Let it rise."], "doesn't start at 1")
        XCTAssertEqual(split(["1. Mix the dough with 1.5 cups flour."]), ["1. Mix the dough with 1.5 cups flour."], "one number is one step")
        XCTAssertEqual(split(["1. Mix. 3. Bake for 20 minutes. 2. Cool."]), ["Mix. 3. Bake for 20 minutes.", "Cool."], "numbers out of order stay in the text")
        XCTAssertEqual(split(["Simmer 10 minutes.", "Serve."]), ["Simmer 10 minutes.", "Serve."])
    }

    func testIsOtherMethod() {
        XCTAssertTrue(RecipeParserCore.isOtherMethod("The Crockpot"))
        XCTAssertTrue(RecipeParserCore.isOtherMethod("Instant Pot"))
        XCTAssertTrue(RecipeParserCore.isOtherMethod("Slow Cooker Directions"))
        XCTAssertTrue(RecipeParserCore.isOtherMethod("Stovetop Method"))
        XCTAssertFalse(RecipeParserCore.isOtherMethod("For the sauce"))
        XCTAssertFalse(RecipeParserCore.isOtherMethod("Oven"))
    }

    func testAMethodNamedFirstIsTheRecipe() {
        let html = #"""
            <script type="application/ld+json">{"@type":"Recipe","name":"Chili","recipeInstructions":[
              {"@type":"HowToSection","name":"Slow Cooker","itemListElement":[
                {"@type":"HowToStep","text":"Add everything to the slow cooker."},
                {"@type":"HowToStep","text":"Cook on low for 8 hours."}]}]}</script>
            """#
        let recipe = RecipeParserCore.parseRecipe(html: html, sourceURL: "https://example.com/chili")
        XCTAssertEqual(recipe?.directions, ["Add everything to the slow cooker.", "Cook on low for 8 hours."])
    }

    /// Barefoot Contessa's Chicken in a Pot, as its JSON-LD publishes it: every
    /// ingredient in one string, the method as hard-wrapped HTML paragraphs, and
    /// the method again in the description.
    static let chickenInAPotHTML = #"""
        <html><head><script type="application/ld+json">
        {"@context":"https://schema.org","@graph":[{"@type":"Recipe",
        "name":"Chicken in a Pot with Orzo | Recipes",
        "description":"Chicken in a Pot with Orzo from Barefoot Contessa. <p>Preheat the oven to 350 degrees.</p>\n<p>Heat the olive oil\nin a Dutch oven and sear\nthe chicken.</p>\n<p>Stir in the orzo\nand serve hot.</p>",
        "recipeIngredient":["Good olive oil\n1 (3½ to 4-pound) whole chicken\n4 cups chicken stock \n¾ cup orzo"],
        "recipeInstructions":"<p>Preheat the oven to 350 degrees.</p>\n<p>Heat the olive oil\nin a Dutch oven and sear\nthe chicken.</p>\n<p>Stir in the orzo\nand serve hot.</p>"}]}
        </script></head><body></body></html>
        """#

    func testWrappedHTMLAndOneIngredientString() {
        let recipe = RecipeParserCore.parseRecipe(html: Self.chickenInAPotHTML, sourceURL: "https://barefootcontessa.com/recipes/chicken-in-a-pot")
        XCTAssertEqual(recipe?.title, "Chicken in a Pot with Orzo")
        XCTAssertEqual(recipe?.ingredients, ["Good olive oil", "1 (3½ to 4-pound) whole chicken", "4 cups chicken stock", "¾ cup orzo"])
        XCTAssertEqual(recipe?.directions, [
            "Preheat the oven to 350 degrees.",
            "Heat the olive oil in a Dutch oven and sear the chicken.",
            "Stir in the orzo and serve hot.",
        ])
        XCTAssertEqual(recipe?.notes, "Chicken in a Pot with Orzo from Barefoot Contessa.")
    }

    func testWithoutSteps_keepsADescriptionThatOnlyMentionsAStep() {
        let steps = ["Toast the bread.", "Butter it."]
        XCTAssertEqual(RecipeParserCore.withoutSteps("Just Toast the bread. So good.", steps), "Just Toast the bread. So good.")
        XCTAssertEqual(RecipeParserCore.withoutSteps("Crisp. Toast the bread. Butter it.", steps), "Crisp.")
    }

    func testAnErrorPageIsntARecipe() {
        let url = URL(string: "https://example.com/recipe")!
        func response(_ status: Int) -> URLResponse {
            HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        }
        XCTAssertEqual(RecipeParserCore.errorStatus(of: response(404)), 404)
        XCTAssertEqual(RecipeParserCore.errorStatus(of: response(500)), 500)
        XCTAssertNil(RecipeParserCore.errorStatus(of: response(200)))
        XCTAssertNil(RecipeParserCore.errorStatus(of: URLResponse(url: url, mimeType: "text/html",
                                                                  expectedContentLength: 0, textEncodingName: nil)),
                     "not HTTP, nothing to judge")
        XCTAssertEqual(RecipeParserCore.fetchMessage(for: URLError(.cannotFindHost)), "No recipe found.")
        XCTAssertEqual(RecipeParserCore.fetchMessage(for: URLError(.notConnectedToInternet)), "You're offline. Try again when you're connected.")
    }
}
