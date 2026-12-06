import AppKit
import CoreText

/// Only files resolved from the active font registry can be requested by the editor.
final class SystemFonts {
    private var files: [String: URL] = [:]

    func faces(for family: String) -> [[String: String]] {
        let manager = NSFontManager.shared
        guard let installedFamily = manager.availableFontFamilies.first(where: {
            $0.caseInsensitiveCompare(family) == .orderedSame
        }) else { return [] }
        var result: [[String: String]] = []
        var names = Set<String>()
        let styles: [NSFontTraitMask] = [[], .boldFontMask, .italicFontMask, [.boldFontMask, .italicFontMask]]
        for requested in styles {
            let weight = requested.contains(.boldFontMask) ? 9 : 5
            guard let font = manager.font(withFamily: installedFamily, traits: requested, weight: weight, size: 40),
                  let url = CTFontCopyAttribute(font as CTFont, kCTFontURLAttribute) as? URL,
                  url.isFileURL, names.insert(font.fontName).inserted else { continue }
            let traits = manager.traits(of: font)
            var face = ["name": font.fontName,
                        "weight": traits.contains(.boldFontMask) ? "bold" : "normal",
                        "style": traits.contains(.italicFontMask) ? "italic" : "normal"]
            // System-provided faces can use WebKit's local source directly. For installed
            // fonts supply a web-font source as well, including for detached print canvases.
            if !url.path.hasPrefix("/System/") {
                let key = Data(font.fontName.utf8).base64EncodedString()
                    .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
                let path = "/installed-fonts/" + key
                files[path] = url
                var resource = URLComponents()
                resource.scheme = "niimblue"
                resource.host = "editor"
                resource.path = path
                if ["ttc", "otc"].contains(url.pathExtension.lowercased()) { resource.fragment = font.fontName }
                face["url"] = resource.string
            }
            result.append(face)
        }
        return result
    }

    func file(for path: String) -> URL? { files[path] }
}
