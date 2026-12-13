import Foundation
import CoreGraphics
import ImageIO
import Vision
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Reads a recipe from photos of cookbook pages. The text recognizer reads
/// each page; Apple's on-device model sorts what it read into a recipe; the
/// assembler keeps the page's own words for every part. A page that names its
/// ingredients inside its steps is read as one without the model.
///
/// Offered only where the on-device model runs: without it, photographed
/// pages come out too jumbled to be worth saving.
enum PhotoRecipeImporter {

    enum ImportError: LocalizedError {
        case unreadable
        case noText
        case noRecipe
        case tooMuchText
        case unavailable
        case notReady
        case busy
        case declined
        case unread

        var errorDescription: String? {
            switch self {
            case .unreadable: return "This photo couldn't be opened."
            case .noText: return "Couldn't find any text in this photo."
            case .noRecipe: return "Couldn't find ingredients or steps in this photo."
            case .tooMuchText: return "This page has more text than can be read at once. Try a photo of just the recipe."
            case .unavailable: return "Reading recipes from photos needs Apple Intelligence."
            case .notReady: return "Apple Intelligence is still getting ready on this device. Try again in a few minutes."
            case .busy: return "Apple Intelligence is busy. Try again in a moment."
            case .declined: return "Apple Intelligence wouldn't read this page."
            case .unread: return "Couldn't read a recipe from this photo. Try again, or try a clearer photo of just the recipe."
            }
        }
    }

    /// Photos at most this many, read as consecutive pages of one recipe.
    static let maxPhotos = 4

    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) {
            return OnDevicePhotoReader.isAvailable
        }
        #endif
        return false
    }

    /// `reading(page)` is called as each page starts, from 0.
    static func importRecipe(from photos: [Data], reading: (Int) -> Void = { _ in }) async throws -> PhotoRecipe {
        var pages: [[RecognizedLine]] = []
        for (index, photo) in photos.enumerated() {
            reading(index)
            pages.append(try await Task.detached(priority: .userInitiated) { try recognizeText(in: photo) }.value)
        }
        let allLines = pages.flatMap { $0 }
        guard !allLines.isEmpty else { throw ImportError.noText }
        #if DEBUG
        for (index, lines) in pages.enumerated() {
            print("Add from Photo: page \(index + 1) read \(lines.count) lines:\n" + lines.map { "  | \($0.text)" }.joined(separator: "\n"))
        }
        #endif

        // A page that names its ingredients inside its steps reads well as it is
        if var woven = RecipeTextImporter.wovenRecipe(fromText: allLines.map(\.text).joined(separator: "\n")) {
            for index in woven.ingredientGroups.indices {
                woven.ingredientGroups[index].ingredients = woven.ingredientGroups[index].ingredients
                    .map { PhotoRecipeAssembler.fixingMisreadNumbers($0, isIngredient: true) }
            }
            woven.directions = woven.directions.map { PhotoRecipeAssembler.fixingMisreadNumbers($0, isIngredient: false) }
            #if DEBUG
            print("Add from Photo: read as a page that names its ingredients in its steps: \(woven.ingredients.count) ingredients")
            #endif
            return PhotoRecipe(recipe: woven, toCheck: PhotoRecipeAssembler.toCheck(in: woven, lines: allLines))
        }
        #if DEBUG
        print("Add from Photo: not a page that names its ingredients in its steps; asking the on-device model")
        #endif

        #if canImport(FoundationModels)
        guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *), OnDevicePhotoReader.isAvailable else {
            throw ImportError.unavailable
        }
        var drafted: [(lines: [RecognizedLine], draft: PhotoRecipeDraft)] = []
        for (index, lines) in pages.enumerated() where !lines.isEmpty {
            reading(index)
            let draft = try await OnDevicePhotoReader.draft(from: lines, page: index + 1, of: pages.count)
            #if DEBUG
            print("Add from Photo: page \(index + 1) draft: title \(draft.title)")
            for group in draft.ingredientGroups {
                print("  group [\(group.name)]: " + group.ingredients.joined(separator: " | "))
            }
            for step in draft.steps { print("  step: \(step)") }
            for note in draft.notes { print("  note: \(note)") }
            #endif
            drafted.append((lines, draft))
        }
        let result = PhotoRecipeAssembler.recipe(from: drafted)
        #if DEBUG
        print("Add from Photo: assembled ingredients:\n" + result.recipe.ingredients.map { "  - \($0)" }.joined(separator: "\n"))
        #endif
        guard !result.recipe.ingredients.isEmpty || !result.recipe.directions.isEmpty else { throw ImportError.noRecipe }
        return result
        #else
        throw ImportError.unavailable
        #endif
    }

    // MARK: - Text recognition

    /// The lines on a photo in reading order, with the recognizer's other
    /// readings of each. The photo is turned upright and scaled down first.
    nonisolated static func recognizeText(in data: Data) throws -> [RecognizedLine] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 3000,
              ] as CFDictionary)
        else { throw ImportError.unreadable }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: image).perform([request])

        return (request.results ?? []).compactMap { observation in
            let candidates = observation.topCandidates(3).map(\.string)
            guard let text = candidates.first, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return RecognizedLine(text: text, alternatives: Array(candidates.dropFirst()),
                                  height: Double(observation.boundingBox.height))
        }
    }
}

#if canImport(FoundationModels)

/// Asks Apple's on-device model to sort a page's lines into a recipe. Its
/// answer is only a draft: `PhotoRecipeAssembler` finds every part of it on
/// the page and keeps the page's words.
@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
enum OnDevicePhotoReader {

    static var isAvailable: Bool {
        SystemLanguageModel.default.isAvailable
    }

    static func draft(from lines: [RecognizedLine], page: Int, of pageCount: Int) async throws -> PhotoRecipeDraft {
        let heights = lines.map(\.height).sorted()
        let median = heights[heights.count / 2]
        let large = lines.filter { $0.height > median * 1.6 }.map(\.text)

        let session = LanguageModelSession(instructions: """
            You read text recognized from a photo of a cookbook page and sort it into a recipe.
            The lines come in reading order, but the page may have columns, so ingredients and steps can be interleaved with the introduction.
            Copy words and amounts exactly as they appear. Never add, change or convert an ingredient, amount, time or temperature, except that a capital I or l standing for the number 1 is the number 1.
            Join a line that wraps onto the next. Leave out text that isn't part of this recipe: page numbers, chapter names, running heads, and anything else the photo caught.
            """)
        var prompt = ""
        if pageCount > 1 {
            prompt += "This is page \(page) of \(pageCount) of one recipe. A later page may have no title and may carry on the steps.\n"
        }
        if !large.isEmpty {
            prompt += "The largest text on the page:\n\(large.joined(separator: "\n"))\n"
        }
        prompt += "\nText from the photo:\n\n" + lines.map(\.text).joined(separator: "\n")

        do {
            let response = try await session.respond(
                to: prompt,
                generating: GeneratedPhotoRecipe.self,
                options: GenerationOptions(temperature: 0)
            )
            let recipe = response.content
            return PhotoRecipeDraft(
                title: recipe.title,
                servings: recipe.servings,
                prepTime: recipe.prepTime,
                cookTime: recipe.cookTime,
                ingredientGroups: recipe.ingredientGroups.map { .init(name: $0.name, ingredients: $0.ingredients) },
                steps: recipe.steps,
                notes: recipe.notes
            )
        } catch let error as LanguageModelSession.GenerationError {
            #if DEBUG
            print("Add from Photo: on-device model failed on page \(page): \(error)")
            #endif
            switch error {
            case .exceededContextWindowSize: throw PhotoRecipeImporter.ImportError.tooMuchText
            case .assetsUnavailable: throw PhotoRecipeImporter.ImportError.notReady
            case .rateLimited, .concurrentRequests: throw PhotoRecipeImporter.ImportError.busy
            case .guardrailViolation, .refusal: throw PhotoRecipeImporter.ImportError.declined
            default: throw PhotoRecipeImporter.ImportError.unread
            }
        } catch {
            // The model's errors can arrive bridged from the system, not as GenerationError
            #if DEBUG
            print("Add from Photo: on-device model failed on page \(page): \(error)")
            #endif
            throw PhotoRecipeImporter.ImportError.unread
        }
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
nonisolated struct GeneratedPhotoIngredientGroup {
    @Guide(description: "The group's heading as printed, such as \"Sauce\" or \"Dipping sauce\". Empty for the main list or when the page prints no heading.")
    var name: String
    @Guide(description: "Each ingredient exactly as printed, with its amount. A line that wraps onto the next is one ingredient.")
    var ingredients: [String]
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
nonisolated struct GeneratedPhotoRecipe {
    @Guide(description: "The recipe's name as printed, usually among the largest text. Empty if this page doesn't show it.")
    var title: String
    @Guide(description: "Servings or yield as printed, such as \"Serves 4\", or empty.")
    var servings: String
    @Guide(description: "The preparation time, only if the page labels one as such, or empty.")
    var prepTime: String
    @Guide(description: "The cooking or baking time, only if the page labels one as such, or empty. Not a time from inside the steps.")
    var cookTime: String
    var ingredientGroups: [GeneratedPhotoIngredientGroup]
    @Guide(description: "The method, one entry per numbered step or paragraph, with wrapped lines joined, worded exactly as printed.")
    var steps: [String]
    @Guide(description: "The introduction, serving suggestions, substitutions and tips, each as printed.")
    var notes: [String]
}

#endif
