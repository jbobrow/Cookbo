import SwiftUI
import ImageIO
#if os(macOS)
import AppKit
#else
import UIKit
#endif

#if os(iOS)
/// A UITextField wrapper that renders the placeholder in tertiary grey,
/// bypassing SwiftUI Form's tint color which otherwise colours it blue.
struct URLTextField: UIViewRepresentable {
    @Binding var text: String
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.attributedPlaceholder = NSAttributedString(
            string: "https://example.com/recipe",
            attributes: [.foregroundColor: UIColor.tertiaryLabel]
        )
        field.textContentType = .URL
        field.keyboardType = .webSearch
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.returnKeyType = .go
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.textChanged(_:)), for: .editingChanged)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        if uiView.text != text { uiView.text = text }
    }

    class Coordinator: NSObject, UITextFieldDelegate {
        var parent: URLTextField
        init(_ parent: URLTextField) { self.parent = parent }

        @objc func textChanged(_ field: UITextField) {
            parent.text = field.text ?? ""
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            parent.onSubmit()
            return true
        }
    }
}
#endif

struct ImportRecipeFromURLView: View {
    @EnvironmentObject var store: RecipeStore
    @Environment(\.dismiss) private var dismiss

    @State private var urlString: String
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var parsedRecipe: RecipeURLImporter.ParsedRecipe?
    @State private var previewImageData: Data?
    /// The page being read from the photos, while they're read.
    @State private var readingPage: Int?
    /// Ingredients and steps read from photos to check against them.
    @State private var toCheck: Set<String> = []
    @State private var enlargedPhoto: PhotoPage?
    private let initialPDF: URL?
    private let initialText: PendingRecipeText?
    /// Kept as the sheet opened with them, however the list behind it changes.
    @State private var initialPhotos: [Data]

    /// `initialPDF` is a file already picked or opened. `initialText` is
    /// recipe text from the clipboard, a picked file or an opened one.
    /// `initialPhotos` are photos of cookbook pages, read in order.
    init(initialURL: String = "", initialPDF: URL? = nil, initialText: PendingRecipeText? = nil,
         initialPhotos: [Data] = []) {
        _urlString = State(initialValue: initialURL)
        self.initialPDF = initialPDF
        self.initialText = initialText
        _initialPhotos = State(initialValue: initialPhotos)
    }

    var body: some View {
        NavigationStack {
            Form {
                if initialPhotos.isEmpty {
                    urlInputSection
                    if parsedRecipe == nil {
                        assistantSection
                    }
                } else {
                    photosSection
                }
                if let error = errorMessage {
                    errorSection(error)
                }
                if let parsed = parsedRecipe {
                    previewSection(parsed)
                    ingredientsPreview(parsed)
                    directionsPreview(parsed)
                    #if os(iOS)
                    saveSection
                    #endif
                }
            }
            #if os(macOS)
            // The Mac draws the same sections as grouped boxes, as Settings does
            .formStyle(.grouped)
            .frame(minWidth: 520, idealWidth: 560, minHeight: 380, idealHeight: 520)
            #endif
            .navigationTitle("Import Recipe")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            .toolbarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                // Save stays in reach at the top, however long the preview runs
                ToolbarItem(placement: .confirmationAction) {
                    #if os(macOS)
                    Button("Save Recipe", action: saveRecipe)
                        .disabled(parsedRecipe == nil)
                    #else
                    Button("Save", action: saveRecipe)
                        .disabled(parsedRecipe == nil)
                    #endif
                }
            }
            .onAppear {
                if !urlString.isEmpty && parsedRecipe == nil {
                    fetchRecipe()
                } else if let initialPDF, parsedRecipe == nil {
                    importPDF(.success(initialPDF))
                } else if let initialText, parsedRecipe == nil {
                    importText(initialText)
                } else if !initialPhotos.isEmpty, parsedRecipe == nil, readingPage == nil {
                    importPhotos()
                }
            }
            .sheet(item: $enlargedPhoto) { page in
                PhotoPageView(data: initialPhotos[page.id])
            }
        }
    }

    // MARK: - Sections

    private var urlInputSection: some View {
        Section {
            #if os(macOS)
            TextField("Recipe URL", text: $urlString, prompt: Text("https://example.com/recipe"))
                .labelsHidden()
                .onSubmit(fetchRecipe)
            #else
            URLTextField(text: $urlString, onSubmit: fetchRecipe)
            #endif
            fetchButton
        } header: {
            Text("Recipe URL")
        } footer: {
            Text("Paste a URL from a recipe website to automatically import the ingredients and steps.")
        }
    }

    /// Where a recipe from an AI assistant comes in. Its reply is read as it
    /// is, so there's no prompt to copy first.
    private var assistantSection: some View {
        Section {
            Link(destination: URL(string: "https://cookbo.app/assistants")!) {
                Label("Recipes from AI Assistants", systemImage: "sparkles")
            }
        } footer: {
            Text("Copy a recipe from your AI assistant, then choose Add from Clipboard. Or share its reply to Cookbo.")
        }
    }

    /// The photos being read, and how the read is going.
    private var photosSection: some View {
        Section {
            if let readingPage {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(initialPhotos.count > 1
                         ? "Reading page \(readingPage + 1) of \(initialPhotos.count)…"
                         : "Reading the recipe…")
                        .foregroundStyle(.secondary)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(initialPhotos.indices, id: \.self) { index in
                        Button(action: { enlargedPhoto = PhotoPage(id: index) }) {
                            if let thumbnail = Self.image(from: initialPhotos[index], maxPixelSize: 360) {
                                Image(decorative: thumbnail, scale: 1)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 90, height: 120)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(initialPhotos.count > 1 ? "Page \(index + 1)" : "Photo")
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text(initialPhotos.count > 1 ? "Photos" : "Photo")
        } footer: {
            if readingPage != nil {
                Text("Reading a page takes up to half a minute, all on this device.")
            } else if !toCheck.isEmpty {
                Text("Lines marked \(Image(systemName: "exclamationmark.triangle.fill")) may have been misread, often a ¼ for a ¾. Tap the photo to check them, and fix any after saving.")
            }
        }
    }

    /// A photo scaled down and turned upright, for showing.
    static func image(from data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary)
    }

    private var fetchButton: some View {
        Button(action: fetchRecipe) {
            if isLoading {
                HStack {
                    ProgressView()
                        .controlSize(.small)
                    Text("Fetching recipe...")
                }
            } else {
                Label("Fetch Recipe", systemImage: "arrow.down.circle")
            }
        }
        .disabled(urlString.isEmpty || isLoading)
    }

    private func errorSection(_ error: String) -> some View {
        Section {
            Label(error, systemImage: "exclamationmark.triangle")
                .foregroundColor(.red)
        }
    }

    private func previewSection(_ parsed: RecipeURLImporter.ParsedRecipe) -> some View {
        Section("Preview") {
            if let image = previewImage {
                image
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity)
                    .frame(height: 200)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .listRowInsets(EdgeInsets())
            }
            LabeledContent("Title", value: parsed.title)
            LabeledContent("Ingredients", value: "\(parsed.ingredients.count)")
            LabeledContent("Steps", value: "\(parsed.directions.count)")
            if parsed.prepDuration > 0 {
                LabeledContent("Prep Time", value: formatDuration(parsed.prepDuration))
            }
            if parsed.cookDuration > 0 {
                LabeledContent("Cook Time", value: formatDuration(parsed.cookDuration))
            }
        }
    }

    private var previewImage: Image? {
        guard let previewImageData else { return nil }
        #if os(macOS)
        return NSImage(data: previewImageData).map(Image.init(nsImage:))
        #else
        return UIImage(data: previewImageData).map(Image.init(uiImage:))
        #endif
    }

    @ViewBuilder
    private func ingredientsPreview(_ parsed: RecipeURLImporter.ParsedRecipe) -> some View {
        if !parsed.ingredients.isEmpty {
            let hasGroupNames = parsed.ingredientGroups.contains { !$0.name.isEmpty }
            Section("Ingredients") {
                ForEach(Array(parsed.ingredientGroups.enumerated()), id: \.offset) { _, group in
                    if hasGroupNames && !group.name.isEmpty {
                        Text(group.name)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    ForEach(group.ingredients, id: \.self) { ingredient in
                        checkable(ingredient)
                    }
                }
            }
        }
    }

    /// A line read from a photo, marked when it's worth checking against it.
    @ViewBuilder
    private func checkable(_ text: String) -> some View {
        if toCheck.contains(text) {
            Label {
                Text(text).font(.subheadline)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .accessibilityHint("May be misread. Check it against the photo.")
        } else {
            Text(text).font(.subheadline)
        }
    }

    @ViewBuilder
    private func directionsPreview(_ parsed: RecipeURLImporter.ParsedRecipe) -> some View {
        if !parsed.directions.isEmpty {
            Section("Directions") {
                ForEach(Array(parsed.directions.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(index + 1).")
                            .foregroundColor(.secondary)
                        checkable(step)
                    }
                }
            }
        }
    }

    private var saveSection: some View {
        Section {
            Button(action: saveRecipe) {
                Label("Save Recipe", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            .font(.headline)
        }
    }

    // MARK: - Actions

    private func fetchRecipe() {
        guard !urlString.isEmpty else { return }

        // Add https:// if no scheme is present
        if !urlString.contains("://") {
            urlString = "https://" + urlString
        }

        isLoading = true
        errorMessage = nil
        parsedRecipe = nil
        previewImageData = nil

        Task {
            do {
                let parsed = try await RecipeURLImporter.importRecipe(from: urlString)
                parsedRecipe = parsed
                isLoading = false

                // Load preview image in background
                if let imageURL = parsed.imageURL {
                    if let imageData = await RecipeURLImporter.downloadImage(from: imageURL) {
                        previewImageData = imageData
                    }
                }
            } catch {
                errorMessage = error.localizedDescription
                isLoading = false
            }
        }
    }

    private func importPDF(_ result: Result<URL, Error>) {
        errorMessage = nil
        parsedRecipe = nil
        previewImageData = nil
        do {
            let url = try result.get()
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            parsedRecipe = try RecipePDFReader.importRecipe(from: data, fileName: url.lastPathComponent)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Photos of cookbook pages, read on this device.
    private func importPhotos() {
        errorMessage = nil
        parsedRecipe = nil
        previewImageData = nil
        readingPage = 0
        Task {
            do {
                let result = try await PhotoRecipeImporter.importRecipe(from: initialPhotos) { page in
                    readingPage = page
                }
                toCheck = result.toCheck
                parsedRecipe = result.recipe
            } catch {
                errorMessage = error.localizedDescription
            }
            readingPage = nil
        }
    }

    /// Text from the clipboard or a file, such as an assistant's reply.
    private func importText(_ pending: PendingRecipeText) {
        errorMessage = nil
        parsedRecipe = nil
        previewImageData = nil
        do {
            parsedRecipe = try RecipeTextImporter.importRecipe(fromText: pending.text, fallbackTitle: pending.suggestedTitle)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveRecipe() {
        guard let parsed = parsedRecipe else { return }

        let sections = parsed.ingredientGroups.map { group in
            IngredientSection(name: group.name, ingredients: group.ingredients.map { Ingredient(text: $0) })
        }
        var recipe = Recipe(
            title: parsed.title,
            ingredientSections: sections,
            directions: parsed.directions.enumerated().map { Direction(text: $1, order: $0 + 1) },
            sourceURL: parsed.sourceURL,
            prepDuration: parsed.prepDuration,
            cookDuration: parsed.cookDuration,
            notes: parsed.notes
        )

        // Use already-downloaded preview image if available, otherwise fetch in background
        if let previewImageData {
            recipe.imageData = previewImageData
        }

        let savedID = recipe.id
        store.saveRecipe(recipe)

        if previewImageData == nil, let imageURL = parsed.imageURL {
            Task.detached {
                if let imageData = await RecipeURLImporter.downloadImage(from: imageURL) {
                    await MainActor.run {
                        if var latest = store.recipes.first(where: { $0.id == savedID }) {
                            latest.imageData = imageData
                            store.saveRecipe(latest)
                        }
                    }
                }
            }
        }

        // Asks after a pause, once the sheet has gone
        ReviewPrompter.shared.recordSignificantEvent(promptIfAppropriate: true)
        dismiss()
    }

    private func formatDuration(_ duration: TimeInterval) -> String {
        let totalMinutes = Int(duration / 60)
        if totalMinutes < 60 {
            return "\(totalMinutes) min"
        }
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
    }
}

#Preview {
    ImportRecipeFromURLView()
        .environmentObject(RecipeStore())
}

/// A photo's place in the list, for showing it full size.
private struct PhotoPage: Identifiable {
    let id: Int
}

/// A photographed page, full size, to check what was read from it.
/// Pinch or double-tap to zoom.
private struct PhotoPageView: View {
    let data: Data
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView([.horizontal, .vertical]) {
                    if let image = ImportRecipeFromURLView.image(from: data, maxPixelSize: 3000) {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .scaledToFit()
                            .frame(width: geometry.size.width * min(4, max(1, zoom * pinch)))
                    }
                }
                .gesture(
                    MagnifyGesture()
                        .updating($pinch) { value, state, _ in state = value.magnification }
                        .onEnded { value in zoom = min(4, max(1, zoom * value.magnification)) }
                )
                .onTapGesture(count: 2) {
                    withAnimation { zoom = zoom > 1 ? 1 : 2.5 }
                }
            }
            .navigationTitle("Photo")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 640)
        #endif
    }
}
