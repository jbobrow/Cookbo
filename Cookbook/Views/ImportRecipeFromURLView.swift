import SwiftUI
import ImageIO
import PhotosUI
import UniformTypeIdentifiers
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
    /// The photos being read: those the sheet opened with, kept however the
    /// list behind it changes, or those scanned or picked here.
    @State private var initialPhotos: [Data]
    /// Whether the clipboard holds a recipe, or a link, to paste.
    @State private var canPaste = false
    /// Whether this person has shared a recipe to Cookbo, and so knows the way.
    @State private var hasShared = PendingRecipes.hasShared
    @State private var showingScanner = false
    @State private var showingPhotoPicker = false
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var showingFilePicker = false
    @State private var showingAssistantGuide = false
    @State private var showingLinkOrText = false
    @State private var showingShareSteps = false
    /// The recipe came from a link typed or pasted here, which sharing the
    /// page to Cookbo would have brought in without the copy and paste.
    @State private var couldHaveShared = false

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
                if let error = errorMessage {
                    errorSection(error)
                }
                if !initialPhotos.isEmpty {
                    photosSection
                } else if isLoading {
                    loadingSection
                } else if parsedRecipe == nil {
                    // Every way in, each a box: the share sheet over them, as
                    // the quickest, until it has been used
                    if !hasShared {
                        shareSection
                    }
                    sourcesSection
                } else if !urlString.isEmpty {
                    urlInputSection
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
            .navigationDestination(isPresented: $showingAssistantGuide) {
                AssistantGuideView()
            }
            .navigationDestination(isPresented: $showingLinkOrText) {
                LinkOrTextView { text, pasted in
                    if pasted { Clipboard.markPasted() }
                    showingLinkOrText = false
                    paste(text)
                }
            }
            .fileImporter(isPresented: $showingFilePicker, allowedContentTypes: RecipeFile.pickableTypes) { result in
                guard case .success(let url) = result else { return }
                importFile(url)
            }
            .photosPicker(isPresented: $showingPhotoPicker, selection: $pickedPhotos,
                          maxSelectionCount: PhotoRecipeImporter.maxPhotos,
                          selectionBehavior: .ordered, matching: .images)
            .onChange(of: pickedPhotos) { _, items in loadPickedPhotos(items) }
            #if os(iOS)
            .fullScreenCover(isPresented: $showingScanner) {
                PageScannerView { pages in
                    initialPhotos = pages
                    importPhotos()
                }
                .ignoresSafeArea()
            }
            #endif
            .onAppear(perform: checkClipboard)
            .onReceive(NotificationCenter.default.publisher(for: Clipboard.appBecameActive)) { _ in
                hasShared = PendingRecipes.hasShared
                checkClipboard()
            }
            #if os(iOS)
            .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in
                checkClipboard()
            }
            #endif
        }
    }

    // MARK: - Sections

    private var urlInputSection: some View {
        Section {
            #if os(macOS)
            TextField("Recipe Link", text: $urlString, prompt: Text(verbatim: "https://example.com/recipe"))
                .labelsHidden()
                .onSubmit(fetchFromLink)
            #else
            URLTextField(text: $urlString, onSubmit: fetchFromLink)
            #endif
            fetchButton
        } header: {
            sectionHeader("Recipe Link")
        }
    }

    /// The share sheet, the quickest way in: one tap from the recipe's own
    /// page, with no link to copy. Shown first, with how to bring Cookbo into
    /// the first four of the sheet's row of apps, which show without scrolling.
    private var shareSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                #if os(iOS)
                ShareSheetApps(order: ShareSheetApps.cookboInReach, highlightsCookbo: true)
                    .padding(.top, 6)
                #endif
                VStack(alignment: .leading, spacing: 4) {
                    Text("Share to Cookbo")
                        .font(.headline)
                    #if os(macOS)
                    Text("On a recipe page in Safari, click Share, then Import to Cookbo. Just the recipe comes in, without the ads and the life story.")
                        .foregroundStyle(.secondary)
                    #else
                    Text("On a recipe page in Safari or any app, tap Share, then \(ShareSheetApps.cookboLabel). Just the recipe comes in, without the ads and the life story.")
                        .foregroundStyle(.secondary)
                    #endif
                }
            }
            #if os(iOS)
            DisclosureGroup("Keep Cookbo in Reach", isExpanded: $showingShareSteps) {
                VStack(alignment: .leading, spacing: 14) {
                    ShareFirstSteps(carded: false)
                    ShareFirstButton()
                        .frame(maxWidth: .infinity)
                }
                .padding(.vertical, 6)
            }
            #endif
        }
    }

    /// A link being fetched.
    private var loadingSection: some View {
        Section {
            HStack(spacing: 10) {
                ProgressView()
                Text("Fetching the recipe…")
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Every way in but the share sheet, each a box: a link or text, photos
    /// of cookbook pages, a file, and help with AI assistants.
    private var sourcesSection: some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
                // Marked when something new is copied, to paste on its page
                sourceTile("Link or Text", canPaste ? "Something's copied" : "A recipe page, or a recipe's text",
                           systemImage: canPaste ? "doc.on.clipboard" : "link", highlighted: canPaste) {
                    showingLinkOrText = true
                }
                // Only where Apple's on-device model can sort what the photo shows
                if PhotoRecipeImporter.isAvailable {
                    #if os(iOS)
                    if PageScannerView.isSupported {
                        sourceTile("Camera", "Scan cookbook pages", systemImage: "camera") {
                            showingScanner = true
                        }
                    }
                    #endif
                    sourceTile("Photos", "Pages you've photographed", systemImage: "photo.on.rectangle") {
                        showingPhotoPicker = true
                    }
                }
                sourceTile("File", "PDF, Markdown or text", systemImage: "doc.text") {
                    showingFilePicker = true
                }
                sourceTile("AI Assistant", "How to ask for a recipe", systemImage: "sparkles") {
                    showingAssistantGuide = true
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        } header: {
            if !hasShared {
                sectionHeader("More Ways In")
            }
        }
    }

    private func sourceTile(_ title: String, _ detail: String, systemImage: String,
                            highlighted: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: systemImage)
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(height: 30, alignment: .leading)
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
            .padding(12)
            .background(Self.tileBackground, in: RoundedRectangle(cornerRadius: Self.tileRadius, style: .continuous))
            .overlay {
                if highlighted {
                    RoundedRectangle(cornerRadius: Self.tileRadius, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: Self.tileRadius, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    /// As round as the form's own sections, which clip the outer tiles'
    /// corners: iOS 26 rounds them more.
    private static var tileRadius: CGFloat {
        #if os(iOS)
        if #available(iOS 26, *) { return 26 }
        #endif
        return 12
    }

    /// The same color as the form's rows around the tiles.
    private static var tileBackground: Color {
        #if os(macOS)
        Color(nsColor: .quaternarySystemFill)
        #else
        Color(uiColor: .secondarySystemGroupedBackground)
        #endif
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
            sectionHeader(initialPhotos.count > 1 ? "Photos" : "Photo")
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
            Label(error, systemImage: "exclamationmark.circle")
                .foregroundStyle(.secondary)
        }
    }

    private func previewSection(_ parsed: RecipeURLImporter.ParsedRecipe) -> some View {
        Section {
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
        } header: {
            sectionHeader("Preview")
        } footer: {
            if couldHaveShared && !hasShared {
                #if os(macOS)
                Text("Next time, skip copying the link: in Safari, click Share, then Import to Cookbo.")
                #else
                Text("Next time, skip copying the link: on the recipe's page, tap Share, then \(ShareSheetApps.cookboLabel).")
                #endif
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
            Section {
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
            } header: {
                sectionHeader("Ingredients")
            }
        }
    }

    /// A section's title, as the rest of the app sets them: in headline
    /// type, as written, rather than the form's small capitals.
    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(Color.primary)
            .textCase(nil)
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
            Section {
                ForEach(Array(parsed.directions.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(index + 1).")
                            .foregroundColor(.secondary)
                        checkable(step)
                    }
                }
            } header: {
                sectionHeader("Directions")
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

    /// A link typed or pasted into the field.
    private func fetchFromLink() {
        couldHaveShared = true
        fetchRecipe()
    }

    private func checkClipboard() {
        canPaste = Clipboard.holdsRecipe()
    }

    /// Text pasted or typed: a link to fetch, a Cookbo link with its recipe
    /// inside, or the recipe itself.
    private func paste(_ text: String) {
        canPaste = Clipboard.holdsRecipe()
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A link typed without its https://
        if !trimmed.contains(where: \.isWhitespace), !trimmed.contains("://"), trimmed.contains(".") {
            trimmed = "https://" + trimmed
        }
        if Clipboard.isLink(trimmed), let url = URL(string: trimmed) {
            switch ImportLink.parse(url) {
            case .text(let recipe):
                importText(PendingRecipeText(text: recipe))
            case .page(let page):
                urlString = page
                fetchRecipe()
            case nil:
                urlString = trimmed
                fetchFromLink()
            }
        } else {
            importText(PendingRecipeText(text: text))
        }
    }

    /// A file picked here: recipe text or a PDF to preview, or recipes
    /// Cookbo exported, saved straight away.
    private func importFile(_ url: URL) {
        switch RecipeFile(url: url) {
        case .text(let text):
            importText(text)
        case .pdf(let url):
            importPDF(.success(url))
        case .export(let url):
            store.importRecipeFiles([url])
            dismiss()
        case nil:
            errorMessage = "Cookbo can read recipes from PDF, Markdown and text files."
        }
    }

    /// The picked photos, in the order picked.
    private func loadPickedPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        pickedPhotos = []
        Task {
            var photos: [Data] = []
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self) { photos.append(data) }
            }
            guard !photos.isEmpty else { return }
            initialPhotos = photos
            importPhotos()
        }
    }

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

/// How to get a recipe from an AI assistant into Cookbo. Its reply is read
/// as it is, so no special prompt is needed; one line makes it tidier.
private struct AssistantGuideView: View {
    @State private var copied = false

    private static let request = "Write it for Cookbo: cookbo.app/llms.txt"

    var body: some View {
        Form {
            Section {
                step(1, "Ask Claude, ChatGPT or another assistant for a recipe, or send it a photo of a cookbook page.")
                step(2, "Share its reply to Cookbo, or copy it.")
                step(3, "If you copied it, come back to Import Recipe and paste.")
            } footer: {
                Text("No special prompt is needed: Cookbo reads the reply as it is.")
            }

            Section {
                Text(Self.request)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                Button(action: copyRequest) {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
            } header: {
                Text("For a Tidier Recipe")
                    .font(.headline)
                    .foregroundStyle(Color.primary)
                    .textCase(nil)
            } footer: {
                Text("End your request with this line. The assistant then writes the recipe as Cookbo reads it best, and may give you a link that opens it here.")
            }

            Section {
                Link(destination: URL(string: "https://cookbo.app/assistants")!) {
                    Label("More About AI Assistants", systemImage: "safari")
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 380, idealHeight: 520)
        #endif
        .navigationTitle("AI Assistant")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Color.accentColor, in: Circle())
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func copyRequest() {
        Clipboard.copy(Self.request)
        copied = true
    }
}

/// A link or a recipe's text: pasted with one tap, which iOS doesn't ask
/// to allow, or typed or pasted into the field.
private struct LinkOrTextView: View {
    /// The text, and whether it came from the clipboard.
    let onImport: (String, Bool) -> Void
    @State private var text = ""
    /// Whether there's something copied to paste; the button shows only then.
    @State private var canPaste = Clipboard.holdsRecipe()

    private var typed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Form {
            if canPaste {
                Section {
                    #if os(iOS)
                    WidePasteButton { onImport($0, true) }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    #else
                    Button {
                        if let pasted = Clipboard.text { onImport(pasted, true) }
                    } label: {
                        Label("Paste from Clipboard", systemImage: "doc.on.clipboard")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                    #endif
                } header: {
                    #if os(iOS)
                    // iOS words the button itself, as only "Paste"
                    header("From Your Clipboard")
                    #endif
                }
            }

            Section {
                TextField("Link or Text", text: $text,
                          // Verbatim, or the address would be drawn as a link
                          prompt: Text(verbatim: "A link, like example.com/recipe, or the recipe's text")
                              .foregroundStyle(Color.secondary),
                          axis: .vertical)
                    .lineLimit(3...12)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif
                    .labelsHidden()
            } header: {
                header("Enter a Link or Recipe")
            }
        }
        .onAppear { canPaste = Clipboard.holdsRecipe() }
        .onReceive(NotificationCenter.default.publisher(for: Clipboard.appBecameActive)) { _ in
            canPaste = Clipboard.holdsRecipe()
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 380, idealHeight: 520)
        #endif
        .navigationTitle("Link or Text")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Import") { onImport(typed, false) }
                    .disabled(typed.isEmpty)
            }
        }
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(Color.primary)
            .textCase(nil)
    }
}

#if os(iOS)
/// The system's paste control, as wide as its row, which SwiftUI's
/// PasteButton won't stretch to. iOS doesn't ask to allow a paste made
/// with it, and in return words it itself.
private struct WidePasteButton: UIViewRepresentable {
    let onPaste: @MainActor (String) -> Void

    func makeCoordinator() -> Receiver { Receiver(onPaste: onPaste) }

    func makeUIView(context: Context) -> UIPasteControl {
        let configuration = UIPasteControl.Configuration()
        configuration.displayMode = .iconAndLabel
        configuration.cornerStyle = .capsule
        configuration.baseBackgroundColor = .tintColor
        configuration.baseForegroundColor = .white
        let control = UIPasteControl(configuration: configuration)
        control.target = context.coordinator
        return control
    }

    func updateUIView(_ control: UIPasteControl, context: Context) {
        context.coordinator.onPaste = onPaste
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIPasteControl, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? uiView.intrinsicContentSize.width, height: 50)
    }

    /// Takes what's pasted: text, or a link copied with no text beside it.
    final class Receiver: UIResponder {
        var onPaste: @MainActor (String) -> Void

        init(onPaste: @escaping @MainActor (String) -> Void) {
            self.onPaste = onPaste
            super.init()
            pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: [
                UTType.utf8PlainText.identifier, UTType.plainText.identifier, UTType.url.identifier,
            ])
        }

        override func canPaste(_ itemProviders: [NSItemProvider]) -> Bool {
            itemProviders.contains { $0.canLoadObject(ofClass: String.self) || $0.canLoadObject(ofClass: URL.self) }
        }

        override func paste(itemProviders: [NSItemProvider]) {
            let onPaste = onPaste
            if let provider = itemProviders.first(where: { $0.canLoadObject(ofClass: String.self) }) {
                _ = provider.loadObject(ofClass: String.self) { text, _ in
                    guard let text else { return }
                    Task { @MainActor in onPaste(text) }
                }
            } else if let provider = itemProviders.first(where: { $0.canLoadObject(ofClass: URL.self) }) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in onPaste(url.absoluteString) }
                }
            }
        }
    }
}
#endif
