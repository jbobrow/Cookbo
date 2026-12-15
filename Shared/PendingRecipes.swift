import Foundation

/// Recipes waiting for the app to add them: JSON files in the app group's
/// PendingRecipes folder. The share extension and the Add Recipe intent
/// write them; the app takes them when it comes to the front, or straight
/// away when `didAdd` reaches it while it's open.
enum PendingRecipes {
    typealias ParsedRecipe = RecipeParserCore.ParsedRecipe

    static let appGroupID = "group.com.jonbobrow.Cookbook"
    static let folderName = "PendingRecipes"

    /// Posted after a recipe is written, for an app that's already running.
    static let didAdd = Notification.Name("PendingRecipes.didAdd")

    /// True once a recipe has come in through the share sheet. The app stops
    /// pointing to the share sheet then, since this person knows it. iOS
    /// doesn't tell an app where it sits in the share sheet, so this stands in.
    static var hasShared: Bool {
        get { UserDefaults(suiteName: appGroupID)?.bool(forKey: hasSharedKey) ?? false }
        set { UserDefaults(suiteName: appGroupID)?.set(newValue, forKey: hasSharedKey) }
    }
    private static let hasSharedKey = "hasSharedToCookbo"

    /// The folder in the app group's container, or nil without the entitlement.
    static var folder: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent(folderName)
    }

    /// Writes a recipe for the app to add. False if it couldn't be written.
    @discardableResult
    static func save(_ recipe: ParsedRecipe, to directory: URL? = PendingRecipes.folder) -> Bool {
        guard let directory, let data = try? JSONEncoder().encode(recipe) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent("\(UUID().uuidString).json"), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Every waiting recipe, oldest first. Each file is removed as it's
    /// read, so none is added twice; one that can't be read is removed too.
    static func takeAll(from directory: URL? = PendingRecipes.folder) -> [ParsedRecipe] {
        guard let directory,
              let files = try? FileManager.default.contentsOfDirectory(
                  at: directory, includingPropertiesForKeys: [.creationDateKey]
              ) else { return [] }

        func created(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
        }

        let decoder = JSONDecoder()
        return files
            .filter { $0.pathExtension == "json" }
            .sorted { created($0) < created($1) }
            .compactMap { file in
                defer { try? FileManager.default.removeItem(at: file) }
                guard let data = try? Data(contentsOf: file) else { return nil }
                return try? decoder.decode(ParsedRecipe.self, from: data)
            }
    }
}
