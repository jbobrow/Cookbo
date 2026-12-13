import Foundation

/// A `cookbook://import` link: a web page for Cookbo to fetch, or the
/// recipe's text itself. Either one opens the import preview; a link never
/// saves a recipe on its own.
///
/// - `cookbook://import?url=<page>` comes from the browser extension.
/// - `cookbook://import?text=<recipe>` comes from an assistant's reply or
///   cookbo.app/add.
enum ImportLink: Equatable {
    case page(String)
    case text(String)

    /// Nil for any other link, for an empty one, and for text longer than
    /// one recipe. With both `url` and `text`, the page wins.
    static func parse(_ url: URL) -> ImportLink? {
        guard url.scheme?.lowercased() == "cookbook",
              url.host?.lowercased() == "import",
              // Query items are percent-decoded; a "+" stays a plus sign
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return nil }

        func value(_ name: String) -> String? {
            guard let value = items.first(where: { $0.name == name })?.value,
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return value
        }

        if let page = value("url") {
            return .page(page)
        }
        if let text = value("text"), text.count <= RecipeTextImporter.maxLength {
            return .text(text)
        }
        return nil
    }
}
