import XCTest

// PendingRecipes, RecipeTextImporter and RecipeParserCore are compiled
// directly into this target, so no module import is needed.

final class PendingRecipesTests: XCTestCase {

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PendingRecipesTests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func recipe(_ title: String) throws -> PendingRecipes.ParsedRecipe {
        try RecipeTextImporter.importRecipe(fromText: "# \(title)\n## Ingredients\n- Bread\n## Directions\n1. Toast it.")
    }

    func testSavedRecipesComeBackOnceInOrder() throws {
        XCTAssertTrue(PendingRecipes.save(try recipe("First"), to: folder))
        XCTAssertTrue(PendingRecipes.save(try recipe("Second"), to: folder))

        let taken = PendingRecipes.takeAll(from: folder)
        XCTAssertEqual(taken.map(\.title), ["First", "Second"])
        XCTAssertEqual(taken.first?.ingredients, ["Bread"])
        XCTAssertEqual(taken.first?.directions, ["Toast it."])

        // Taken once: the files are gone
        XCTAssertTrue(PendingRecipes.takeAll(from: folder).isEmpty)
    }

    func testUnreadableFilesAreDropped() throws {
        PendingRecipes.save(try recipe("Toast"), to: folder)
        try Data("not a recipe".utf8).write(to: folder.appendingPathComponent("broken.json"))
        try Data("ignored".utf8).write(to: folder.appendingPathComponent("notes.txt"))

        XCTAssertEqual(PendingRecipes.takeAll(from: folder).map(\.title), ["Toast"])
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(left, ["notes.txt"], "the broken file is removed; files that aren't recipes are left alone")
    }

    func testNoFolder() {
        XCTAssertTrue(PendingRecipes.takeAll(from: folder).isEmpty)
        XCTAssertTrue(PendingRecipes.takeAll(from: nil).isEmpty)
        XCTAssertFalse(PendingRecipes.save(try! recipe("Toast"), to: nil))
    }

    /// What the app reads back is what the share extension wrote before this helper.
    func testReadsTheShareExtensionsFormat() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let legacy = #"{"title":"Toast","ingredients":["Bread"],"directions":["Toast it."],"sourceURL":"","prepDuration":0,"cookDuration":0,"notes":""}"#
        try Data(legacy.utf8).write(to: folder.appendingPathComponent("\(UUID().uuidString).json"))

        let taken = PendingRecipes.takeAll(from: folder)
        XCTAssertEqual(taken.map(\.title), ["Toast"])
        XCTAssertEqual(taken.first?.ingredients, ["Bread"])
    }
}
