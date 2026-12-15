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
    /// True when the clipboard holds text or a link, which may be a recipe
    /// or lead to one. This looks at the kinds of data on the clipboard,
    /// not the data itself, so iOS shows no paste prompt.
    static var hasContent: Bool {
        #if os(macOS)
        let types = NSPasteboard.general.types ?? []
        return types.contains(.string) || types.contains(.URL)
        #else
        return UIPasteboard.general.hasStrings || UIPasteboard.general.hasURLs
        #endif
    }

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
