import Foundation
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Recipe text waiting for the import sheet: from the clipboard, a picked
/// file, or a file opened with Cookbo.
struct PendingRecipeText: Equatable {
    var text: String
    /// A file's name without its extension, or empty for text with no file.
    var suggestedTitle: String = ""
}

/// A file someone hands Cookbo, by picking it in Import Recipe or opening
/// it from Files or Finder, sorted by what it holds.
enum RecipeFile {
    case pdf(URL)
    case text(PendingRecipeText)
    /// A recipe Cookbo exported as JSON (`.cookbook.json`).
    case export(URL)

    static let textExtensions: Set<String> = ["md", "markdown", "txt", "text"]

    /// What Import Recipe's File offers. Markdown and text files conform to plain text.
    static let pickableTypes: [UTType] = [.pdf, .plainText]

    /// Nil for a file Cookbo can't read. A text file is read here, while
    /// access to it is open; a PDF is read by the import sheet.
    init?(url: URL) {
        let name = url.lastPathComponent.lowercased()
        let pathExtension = url.pathExtension.lowercased()

        if name.hasSuffix(".cookbook.json") {
            self = .export(url)
        } else if pathExtension == "pdf" {
            self = .pdf(url)
        } else if Self.isText(url) {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url),
                  let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
            else { return nil }
            self = .text(PendingRecipeText(text: text, suggestedTitle: url.deletingPathExtension().lastPathComponent))
        } else {
            return nil
        }
    }

    private static func isText(_ url: URL) -> Bool {
        let pathExtension = url.pathExtension.lowercased()
        if textExtensions.contains(pathExtension) { return true }
        return UTType(filenameExtension: pathExtension)?.conforms(to: .plainText) ?? false
    }
}

/// The clipboard, for pasting into Import Recipe.
enum Clipboard {
    /// True when the clipboard holds a recipe, or a link that may lead to
    /// one, that hasn't already been pasted into Import Recipe.
    ///
    /// On the Mac the text is read and tried as a recipe. iOS asks the person
    /// before an app reads the clipboard, and its pattern checks see a recipe
    /// as any other text, so there any text or link not yet pasted counts.
    static func holdsRecipe() -> Bool {
        #if os(macOS)
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != pastedChangeCount,
              let text = pasteboard.string(forType: .string)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return false }
        if isLink(text) { return true }
        return (try? RecipeTextImporter.importRecipe(fromText: text)) != nil
        #else
        let pasteboard = UIPasteboard.general
        guard pasteboard.changeCount != pastedChangeCount else { return false }
        return pasteboard.hasStrings || pasteboard.hasURLs
        #endif
    }

    /// A lone web or Cookbo link, with nothing around it.
    static func isLink(_ text: String) -> Bool {
        guard !text.contains(where: \.isWhitespace), let url = URL(string: text),
              let scheme = url.scheme?.lowercased() else { return false }
        return ["http", "https", "cookbook"].contains(scheme)
    }

    /// Notes that what's on the clipboard now has been pasted, so Paste
    /// doesn't offer it again.
    static func markPasted() {
        #if os(macOS)
        pastedChangeCount = NSPasteboard.general.changeCount
        #else
        pastedChangeCount = UIPasteboard.general.changeCount
        #endif
    }

    /// The clipboard's change count when it was last pasted from, kept
    /// across launches.
    private static var pastedChangeCount: Int? {
        get { UserDefaults.standard.object(forKey: pastedKey) as? Int }
        set { UserDefaults.standard.set(newValue, forKey: pastedKey) }
    }
    private static let pastedKey = "clipboardPastedChangeCount"

    /// Puts text on the clipboard.
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    /// The clipboard's text. On iOS, reading it asks the person to allow
    /// the paste, unless they've allowed Cookbo in Settings.
    static var text: String? {
        #if os(macOS)
        NSPasteboard.general.string(forType: .string)
        #else
        UIPasteboard.general.string
        #endif
    }

    /// Posted when the app comes back to the front, where the clipboard
    /// may have changed in another app.
    static var appBecameActive: Notification.Name {
        #if os(macOS)
        NSApplication.didBecomeActiveNotification
        #else
        UIApplication.didBecomeActiveNotification
        #endif
    }
}
