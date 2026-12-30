import CoreText
import Foundation
import Observation
import PhotoBookCore

/// Fonts of the starter templates that Apple's systems don't have. They come
/// from Google Fonts when the user asks for them, stay in the app's own folder,
/// and are known to this app only. Text in views follows `revision`.
@MainActor @Observable
public final class DownloadedFonts {
    public static let shared = DownloadedFonts(folder: .applicationSupportDirectory.appending(path: "Fonts"))

    /// Goes up when new fonts arrive, so text on screen is drawn again.
    public private(set) var revision = 0

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let fetch: @Sendable (URL) async throws -> Data

    init(folder: URL, fetch: @escaping @Sendable (URL) async throws -> Data = DownloadedFonts.load) {
        self.folder = folder
        self.fetch = fetch
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
        }
    }

    /// Core Text puts another font in for one it doesn't have.
    nonisolated static func isAvailable(_ name: String) -> Bool {
        CTFontCopyPostScriptName(CTFontCreateWithName(name as CFString, 12, nil)) as String == name
    }

    /// Those of `names` that are not on this device but can be downloaded.
    public func missing(_ names: some Sequence<String>) -> [String] {
        _ = revision
        return Set(names).filter { StarterTemplate.googleFonts[$0] != nil && !Self.isAvailable($0) }.sorted()
    }

    /// Downloads fonts and makes them known to the app. Those that arrive stay,
    /// also when a later one fails.
    public func download(_ names: [String]) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { revision += 1 }
        for name in names {
            guard let family = StarterTemplate.googleFonts[name] else { continue }
            var api = URLComponents(string: "https://fonts.googleapis.com/css2")!
            api.queryItems = [URLQueryItem(name: "family", value: family)]
            let css = String(decoding: try await fetch(api.url!), as: UTF8.self)
            guard let match = css.firstMatch(of: /url\((https:\/\/fonts\.gstatic\.com\/[^)]+\.ttf)\)/),
                  let source = URL(string: String(match.1)) else { throw URLError(.cannotParseResponse) }
            let data = try await fetch(source)
            // Only a font, and only the one asked for.
            guard let fonts = CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor],
                  fonts.contains(where: { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String == name })
            else { throw URLError(.cannotDecodeContentData) }
            let file = folder.appending(path: name + ".ttf")
            try data.write(to: file, options: .atomic)
            CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
        }
    }

    private nonisolated static func load(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        // Browsers get web fonts in pieces; an unknown client gets the whole font.
        request.setValue("PhotoBooks", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}
