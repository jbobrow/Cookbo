import XCTest

// ImportLink and RecipeTextImporter are compiled directly into this target,
// so no module import is needed.

final class ImportLinkTests: XCTestCase {

    private func parse(_ string: String) -> ImportLink? {
        guard let url = URL(string: string) else {
            XCTFail("Not a URL: \(string)")
            return nil
        }
        return ImportLink.parse(url)
    }

    func testPageLink() {
        XCTAssertEqual(parse("cookbook://import?url=https%3A%2F%2Fexample.com%2Fsoup%3Fprint%3D1"),
                       .page("https://example.com/soup?print=1"))
        // The browser extension's links keep working unencoded too
        XCTAssertEqual(parse("cookbook://import?url=https://example.com/soup"), .page("https://example.com/soup"))
    }

    func testTextLink_decodesLineBreaks() {
        XCTAssertEqual(parse("cookbook://import?text=%23%20Toast%0A%0A%23%23%20Ingredients%0A-%20Bread"),
                       .text("# Toast\n\n## Ingredients\n- Bread"))
    }

    func testTextLink_keepsPlusSigns() {
        XCTAssertEqual(parse("cookbook://import?text=Salt+pepper%20%2B%20oil"), .text("Salt+pepper + oil"))
    }

    func testTextLink_readsAsARecipe() throws {
        let text = "# Toast\n\n## Ingredients\n- Bread\n\n## Directions\n1. Toast it."
        var components = URLComponents(string: "cookbook://import")!
        components.queryItems = [URLQueryItem(name: "text", value: text)]
        guard case .text(let decoded) = ImportLink.parse(components.url!) else {
            return XCTFail("Not a text link")
        }
        let recipe = try RecipeTextImporter.importRecipe(fromText: decoded)
        XCTAssertEqual(recipe.title, "Toast")
        XCTAssertEqual(recipe.ingredients, ["Bread"])
        XCTAssertEqual(recipe.directions, ["Toast it."])
    }

    func testPageWinsOverText() {
        XCTAssertEqual(parse("cookbook://import?text=%23%20Toast&url=https%3A%2F%2Fexample.com"), .page("https://example.com"))
    }

    func testNeither() {
        XCTAssertNil(parse("cookbook://import"))
        XCTAssertNil(parse("cookbook://import?"))
        XCTAssertNil(parse("cookbook://import?url=&text=%20%0A"))
        XCTAssertNil(parse("cookbook://import?recipe=Toast"))
    }

    func testOtherLinks() {
        XCTAssertNil(parse("cookbook://cook?recipe=3F2504E0-4F89-11D3-9A0C-0305E82C3301&step=2"))
        XCTAssertNil(parse("cookbook://open?text=Toast"))
        XCTAssertNil(parse("https://import?text=Toast"))
        XCTAssertNil(parse("https://cookbo.app/add#text=Toast"))
        XCTAssertEqual(parse("COOKBOOK://IMPORT?text=Toast"), .text("Toast"))
    }

    func testTextOverTheLimit() {
        let limit = RecipeTextImporter.maxLength
        XCTAssertEqual(parse("cookbook://import?text=" + String(repeating: "a", count: limit)),
                       .text(String(repeating: "a", count: limit)))
        XCTAssertNil(parse("cookbook://import?text=" + String(repeating: "a", count: limit + 1)))
    }
}
