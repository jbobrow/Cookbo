import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import Vision
#if canImport(VisionKit)
import VisionKit
#endif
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
            let recognized = try await Task.detached(priority: .userInitiated) { try recognizeText(in: photo) }.value
            pages.append(await liveTextLines(in: photo, recognized: recognized) ?? recognized)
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
            // Marks are judged on the page's text, before a misread number is fixed
            let marked = PhotoRecipeAssembler.toCheck(in: woven, lines: allLines)
            var toCheck = Set<String>()
            func fixed(_ text: String, isIngredient: Bool) -> String {
                let result = PhotoRecipeAssembler.fixingMisreadNumbers(text, isIngredient: isIngredient)
                if marked.contains(text) { toCheck.insert(result) }
                return result
            }
            for index in woven.ingredientGroups.indices {
                woven.ingredientGroups[index].ingredients = woven.ingredientGroups[index].ingredients
                    .map { fixed($0, isIngredient: true) }
            }
            woven.directions = woven.directions.map { fixed($0, isIngredient: false) }
            #if DEBUG
            print("Add from Photo: read as a page that names its ingredients in its steps: \(woven.ingredients.count) ingredients")
            #endif
            return PhotoRecipe(recipe: woven, toCheck: toCheck)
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

    /// The recognizer's lines in the words Live Text reads, as Photos does:
    /// it reads small type better. Nil where Live Text can't read the photo.
    static func liveTextLines(in data: Data, recognized: [RecognizedLine]) async -> [RecognizedLine]? {
        #if canImport(VisionKit)
        guard ImageAnalyzer.isSupported,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = upright(source, maxPixelSize: fullSize)
        else { return nil }
        do {
            let analysis = try await ImageAnalyzer().analyze(image, orientation: .up, configuration: .init([.text]))
            let texts = analysis.transcript.split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !texts.isEmpty else { return nil }
            #if DEBUG
            print("Add from Photo: Live Text read:\n" + texts.map { "  > \($0)" }.joined(separator: "\n"))
            #endif
            return PhotoRecipeAssembler.lines(recognized, inWordsOf: texts.joined(separator: "\n"))
        } catch {
            #if DEBUG
            print("Add from Photo: Live Text couldn't read the photo: \(error)")
            #endif
            return nil
        }
        #else
        return nil
        #endif
    }

    /// The lines on a photo in reading order, with the recognizer's other
    /// readings of each. The photo is turned upright and read at full size,
    /// as Live Text in Photos reads it: scaled down, small type comes out garbled.
    nonisolated static func recognizeText(in data: Data) throws -> [RecognizedLine] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = upright(source, maxPixelSize: fullSize)
        else { throw ImportError.unreadable }

        let observations = try read(image)
        let clearLines = observations.compactMap { $0.topCandidates(1).first }.filter { $0.confidence >= 1 }.map(\.string)
        var lines: [RecognizedLine] = []
        for observation in observations {
            let candidates = observation.topCandidates(3)
            guard let best = candidates.first, !best.string.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let height = Double(observation.boundingBox.height)
            let line = RecognizedLine(text: best.string, alternatives: candidates.dropFirst().map(\.string), height: height)
            guard best.confidence < 1 else {
                lines.append(line)
                continue
            }
            // A line the recognizer wasn't sure of: read that part of the photo again, enlarged
            let reread = (try? read(observation.boundingBox, of: image)) ?? []
            let clear = reread.filter { $0.confidence >= 1 }.map(\.string)
            let new = clear.filter { text in !clearLines.contains { repeats(text, $0) } }
            if !new.isEmpty {
                lines += new.map { RecognizedLine(text: $0, height: height) }
            } else if !reread.isEmpty, clear.count == reread.count {
                // Read clearly, and all of it read already: the line was noise over
                // text read elsewhere, such as a large first letter
                continue
            } else {
                var unsure = line
                unsure.isUnsure = true
                lines.append(unsure)
            }
            #if DEBUG
            print("Add from Photo: unsure line \"\(best.string)\" read again as \(reread.map { "\"\($0.string)\" (\($0.confidence))" })")
            #endif
        }
        return lines
    }

    /// The longest side a photo is read at: the full size of a 48-megapixel photo.
    private nonisolated static let fullSize = 8192

    /// The photo turned upright, at most this many pixels a side.
    private nonisolated static func upright(_ source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary)
    }

    private nonisolated static func read(_ image: CGImage) throws -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: image).perform([request])
        return request.results ?? []
    }

    /// The text in one area of the photo, given as the recognizer's box,
    /// read again enlarged.
    private nonisolated static func read(_ box: CGRect, of image: CGImage) throws -> [VNRecognizedText] {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let margin = box.height * height * 0.3
        let area = CGRect(x: box.minX * width - margin, y: (1 - box.maxY) * height - margin,
                          width: box.width * width + 2 * margin, height: box.height * height + 2 * margin)
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard let crop = image.cropping(to: area) else { return [] }
        let scale = min(3, max(1, 64 / (box.height * height)))
        let enlarged = CIImage(cgImage: crop).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let big = CIContext().createCGImage(enlarged, from: enlarged.extent) else { return [] }
        return try read(big).compactMap { $0.topCandidates(1).first }
    }

    /// Whether most of a line's words are in another line read already.
    private nonisolated static func repeats(_ text: String, _ other: String) -> Bool {
        func words(_ text: String) -> [String] {
            text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        }
        let these = words(text), those = Set(words(other))
        guard !these.isEmpty else { return true }
        return these.filter(those.contains).count * 10 >= these.count * 7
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
