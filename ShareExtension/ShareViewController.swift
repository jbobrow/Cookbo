import Foundation
import UniformTypeIdentifiers

/// A PDF a share carries, read while the file the system hands over is
/// still there.
enum SharedPDF {
    static func load(from provider: NSItemProvider, completion: @escaping @Sendable (Data?, String) -> Void) {
        let suggestedName = provider.suggestedName
        _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.pdf.identifier) { url, _ in
            let data = url.flatMap { try? Data(contentsOf: $0) }
            completion(data, suggestedName ?? url?.lastPathComponent ?? "")
        }
    }
}

/// The web page a share carries, however the sharing app packed it. Safari
/// hands over a URL, but SwiftUI's ShareLink and others send data, which can
/// be an archived URL rather than the address's text.
enum SharedURL {
    static func load(from provider: NSItemProvider, completion: @escaping @Sendable (String?) -> Void) {
        guard provider.canLoadObject(ofClass: URL.self) else {
            loadItem(from: provider, completion: completion)
            return
        }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            if let url, isWeb(url) {
                completion(url.absoluteString)
            } else {
                loadItem(from: provider, completion: completion)
            }
        }
    }

    private static func loadItem(from provider: NSItemProvider, completion: @escaping @Sendable (String?) -> Void) {
        provider.loadItem(forTypeIdentifier: "public.url", options: nil) { item, _ in
            completion(webAddress(in: item))
        }
    }

    static func webAddress(in item: NSSecureCoding?) -> String? {
        if let url = item as? URL {
            return isWeb(url) ? url.absoluteString : nil
        }
        if let text = item as? String {
            return webAddress(inText: text)
        }
        guard let data = item as? Data else { return nil }
        if let url = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSURL.self, from: data) as URL?, isWeb(url) {
            return url.absoluteString
        }
        if let text = String(data: data, encoding: .utf8), let address = webAddress(inText: text) {
            return address
        }
        if let url = URL(dataRepresentation: data, relativeTo: nil), isWeb(url) {
            return url.absoluteString
        }
        return nil
    }

    /// The address, when the whole text is one web address.
    static func webAddress(inText text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), isWeb(url) else { return nil }
        return trimmed
    }

    private static func isWeb(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        return scheme == "http" || scheme == "https"
    }
}

/// The text a share carries: an assistant's reply or a note as a string,
/// UTF-8 data, or a Markdown or text file. The suggested title is the
/// file's name without its extension, or empty for text with no file.
enum SharedText {
    static let fileExtensions: Set<String> = ["md", "markdown", "txt", "text"]

    static func load(from provider: NSItemProvider, completion: @escaping @Sendable (String?, String) -> Void) {
        let suggestedName = provider.suggestedName
        provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
            if let url = item as? URL {
                completion(text(inFile: url), title(fromFileName: url.lastPathComponent))
                return
            }
            let suggestedTitle = suggestedName.map { title(fromFileName: $0) } ?? ""
            switch item {
            case let string as String:
                completion(string, suggestedTitle)
            case let string as NSAttributedString:
                completion(string.string, suggestedTitle)
            case let data as Data:
                completion(String(data: data, encoding: .utf8), suggestedTitle)
            default:
                completion(nil, "")
            }
        }
    }

    /// A shared file's text, read while the system still hands it over.
    private static func text(inFile url: URL) -> String? {
        guard url.isFileURL, fileExtensions.contains(url.pathExtension.lowercased()) else { return nil }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// "Lemon Pancakes.md" → "Lemon Pancakes". A name that isn't a text
    /// file's, such as a snippet of the text itself, gives no title.
    private static func title(fromFileName name: String) -> String {
        let url = URL(fileURLWithPath: name)
        guard fileExtensions.contains(url.pathExtension.lowercased()) else { return "" }
        return url.deletingPathExtension().lastPathComponent
    }
}

extension SharedRecipe {
    /// Picks what a share carries, in order: a PDF, then a web link, then
    /// text. Text that is only a web address is a link. Nil when nothing
    /// could be read.
    static func load(from inputItems: [Any]?, completion: @escaping @Sendable (SharedRecipe?) -> Void) {
        let providers = (inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }

        // A PDF comes in as itself, ahead of any link to it
        if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) }) {
            SharedPDF.load(from: provider) { data, fileName in
                completion(data.map { .pdf($0, fileName: fileName) })
            }
            return
        }

        // A web page wins over text shared beside it. A file's own URL isn't a page.
        if let provider = providers.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.url.identifier)
                && !$0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }) {
            SharedURL.load(from: provider) { urlString in
                completion(urlString.map { .link($0) })
            }
            return
        }

        if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) }) {
            SharedText.load(from: provider) { text, suggestedTitle in
                guard let text else { return completion(nil) }
                if let address = SharedURL.webAddress(inText: text) {
                    completion(.link(address))
                } else {
                    completion(.text(text, suggestedTitle: suggestedTitle))
                }
            }
            return
        }

        completion(nil)
    }
}

#if canImport(UIKit)
import UIKit
import SwiftUI

class ShareViewController: UIViewController {

    private let appGroupID = "group.com.jonbobrow.Cookbook"
    private let pendingRecipesFolder = "PendingRecipes"

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        extractURL()
    }

    private func extractURL() {
        SharedRecipe.load(from: extensionContext?.inputItems) { [weak self] shared in
            DispatchQueue.main.async {
                if let shared {
                    self?.showShareUI(shared)
                } else {
                    self?.dismiss()
                }
            }
        }
    }

    private func showShareUI(_ shared: SharedRecipe) {
        let shareView = ShareExtensionView(
            shared: shared,
            onSave: { [weak self] recipe in
                self?.saveRecipe(recipe)
            },
            onCancel: { [weak self] in
                self?.dismiss()
            }
        )

        let hostingController = UIHostingController(rootView: shareView)
        addChild(hostingController)
        hostingController.view.frame = view.bounds
        hostingController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(hostingController.view)
        hostingController.didMove(toParent: self)
    }

    private func saveRecipe(_ recipe: RecipeParser.ParsedRecipe) {
        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupID
        ) else { return }

        let folder = containerURL.appendingPathComponent(pendingRecipesFolder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let fileName = "\(UUID().uuidString).json"
        let fileURL = folder.appendingPathComponent(fileName)

        if let data = try? JSONEncoder().encode(recipe) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private func dismiss() {
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }
}

#elseif canImport(AppKit)
import AppKit
import SwiftUI

class ShareViewController: NSViewController {

    private let appGroupID = "group.com.jonbobrow.Cookbook"
    private let pendingRecipesFolder = "PendingRecipes"

    override func loadView() {
        self.view = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 600))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        extractURL()
    }

    private func extractURL() {
        SharedRecipe.load(from: extensionContext?.inputItems) { [weak self] shared in
            DispatchQueue.main.async {
                if let shared {
                    self?.showShareUI(shared)
                } else {
                    self?.dismiss()
                }
            }
        }
    }

    private func showShareUI(_ shared: SharedRecipe) {
        let shareView = ShareExtensionView(
            shared: shared,
            onSave: { [weak self] recipe in
                self?.saveRecipe(recipe)
            },
            onCancel: { [weak self] in
                self?.dismiss()
            }
        )

        let hostingView = NSHostingView(rootView: shareView)
        hostingView.frame = view.bounds
        hostingView.autoresizingMask = [.width, .height]
        view.addSubview(hostingView)
    }

    private func saveRecipe(_ recipe: RecipeParser.ParsedRecipe) {
        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupID
        ) else { return }

        let folder = containerURL.appendingPathComponent(pendingRecipesFolder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let fileName = "\(UUID().uuidString).json"
        let fileURL = folder.appendingPathComponent(fileName)

        if let data = try? JSONEncoder().encode(recipe) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private func dismiss() {
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }
}
#endif
