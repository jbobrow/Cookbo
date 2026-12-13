import AppIntents
import Foundation

/// Saves a recipe written as text, for Siri, Shortcuts and Spotlight. They
/// have nowhere to show a preview, so unlike Cookbo's other ways in it
/// saves straight away, into the current cookbook, as a shared recipe does.
///
/// The app can't reach its RecipeStore from here, so the recipe takes the
/// share extension's route: a file in the app group's PendingRecipes folder,
/// which the app adds when it comes to the front, or at once if it's open.
struct AddRecipeIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Recipe"
    static let description = IntentDescription(
        "Saves a recipe written as text, such as an AI assistant's reply, to Cookbo.",
        categoryName: "Recipes"
    )
    static let openAppWhenRun = false

    @Parameter(
        title: "Recipe",
        description: "The recipe as Markdown or plain text: a title, ingredients and steps.",
        inputOptions: String.IntentInputOptions(multiline: true),
        requestValueDialog: "What’s the recipe?"
    )
    var text: String

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$text) to Cookbo")
    }

    init() {}

    init(text: String) {
        self.text = text
    }

    /// On the main actor, where the app target's importer and files live.
    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let recipe: RecipeTextImporter.ParsedRecipe
        do {
            recipe = try RecipeTextImporter.importRecipe(fromText: text)
        } catch let error as RecipeTextImporter.ImportError {
            // "Couldn't find ingredients or steps in this text.", as the preview says it
            throw AddRecipeError(message: error.errorDescription ?? "Couldn’t read this recipe.")
        }

        guard PendingRecipes.save(recipe) else {
            throw AddRecipeError(message: "Couldn’t save the recipe to Cookbo.")
        }
        NotificationCenter.default.post(name: PendingRecipes.didAdd, object: nil)
        return .result(dialog: "Saved \(recipe.title) to Cookbo.")
    }
}

/// An error Siri and Shortcuts show in the importer's own words.
struct AddRecipeError: Error, CustomLocalizedStringResourceConvertible {
    let message: String

    var localizedStringResource: LocalizedStringResource {
        LocalizedStringResource(stringLiteral: message)
    }
}

/// "Add a recipe to Cookbo" in Siri, and Add Recipe in Shortcuts and Spotlight.
struct CookboShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddRecipeIntent(),
            phrases: [
                "Add a recipe to \(.applicationName)",
                "Save a recipe in \(.applicationName)",
            ],
            shortTitle: "Add Recipe",
            systemImageName: "book"
        )
    }
}
