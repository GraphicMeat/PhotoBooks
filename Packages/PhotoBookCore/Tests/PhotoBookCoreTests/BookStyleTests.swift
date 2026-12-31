import Foundation
import Testing
import PhotoBookCore

@Suite struct BookStyleTests {

    @Test func standardStyleValues() {
        let style = BookStyle.standard
        #expect(style.pageMargin == 0.05)
        #expect(style.gutter == 0.02)
        #expect(style.cornerRadius == 0)
        #expect(style.backgroundColorHex == "#FFFFFF")
        #expect(style.defaultFontName == "HelveticaNeue")
    }

    /// Text on a black book is white, until the user picks a color.
    @Test func textReadsOnTheBookBackground() {
        var style = BookStyle.standard
        #expect(style.text(.body, pageHeight: 10).colorHex == "#000000")
        style.backgroundColorHex = "#000000"
        #expect(style.inkColorHex == "#FFFFFF")
        #expect(style.text(.title, pageHeight: 10).colorHex == "#FFFFFF")
        style.textStyles = [TextRole.title.rawValue: TextStyle(fontName: "Georgia", pointSizeFactor: 0.02, colorHex: "#FF0000")]
        #expect(style.text(.title, pageHeight: 10).colorHex == "#FF0000")
        #expect(BookStyle.contrastingColorHex(on: "#102040") == "#FFFFFF")
        #expect(BookStyle.contrastingColorHex(on: "#FFD60A") == "#000000")
    }

    @Test func aBackgroundForTypingIsThePagesUnlessTheLettersVanishOnIt() {
        #expect(BookStyle.typingBackgroundHex(page: "#FFFFFF", text: "#000000") == "#FFFFFF")
        #expect(BookStyle.typingBackgroundHex(page: "#102040", text: "#FFFFFF") == "#102040")
        // White letters on a photo, on a white page.
        #expect(BookStyle.typingBackgroundHex(page: "#FFFFFF", text: "#FFFFFF") == "#000000")
        #expect(BookStyle.typingBackgroundHex(page: "#000000", text: "#102040") == "#FFFFFF")
    }

    @Test func codableRoundTrip() throws {
        let original = BookStyle(pageMargin: 0.08, gutter: 0.03, cornerRadius: 0.01,
                                 backgroundColorHex: "#FAFAF0", defaultFontName: "Georgia")
        let decoded = try JSONDecoder().decode(BookStyle.self, from: JSONEncoder().encode(original))
        #expect(decoded == original)
    }

    // D1: edgeStyle field
    @Test func standardEdgeStyleIsFramed() {
        #expect(BookStyle.standard.edgeStyle == .framed)
    }

    @Test func edgeStyleRoundTrips() throws {
        for style in EdgeStyle.allCases {
            var bookStyle = BookStyle.standard
            bookStyle.edgeStyle = style
            let data = try JSONEncoder().encode(bookStyle)
            let decoded = try JSONDecoder().decode(BookStyle.self, from: data)
            #expect(decoded.edgeStyle == style)
        }
    }

    @Test func jsonWithoutEdgeStyleKeyDecodesFramed() throws {
        // Old-format JSON with neither "edgeStyle" nor "borderless" → framed.
        let json = """
        {"pageMargin":0.05,"gutter":0.02,"cornerRadius":0,
         "backgroundColorHex":"#FFFFFF","defaultFontName":"HelveticaNeue"}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(BookStyle.self, from: json)
        #expect(decoded.edgeStyle == .framed)
    }

    @Test func legacyBorderlessTrueMigratesToBorderless() throws {
        // Old-format JSON with legacy "borderless": true → .borderless.
        let json = """
        {"pageMargin":0.05,"gutter":0.02,"cornerRadius":0,
         "backgroundColorHex":"#FFFFFF","defaultFontName":"HelveticaNeue","borderless":true}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(BookStyle.self, from: json)
        #expect(decoded.edgeStyle == .borderless)
    }

    @Test func legacyBorderlessFalseMigratesToFramed() throws {
        let json = """
        {"pageMargin":0.05,"gutter":0.02,"cornerRadius":0,
         "backgroundColorHex":"#FFFFFF","defaultFontName":"HelveticaNeue","borderless":false}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(BookStyle.self, from: json)
        #expect(decoded.edgeStyle == .framed)
    }

    // photoOrder field
    @Test func standardPhotoOrderIsOldestFirst() {
        #expect(BookStyle.standard.photoOrder == .oldestFirst)
    }

    @Test func jsonWithoutPhotoOrderKeyDecodesOldestFirst() throws {
        let json = """
        {"pageMargin":0.05,"gutter":0.02,"cornerRadius":0,
         "backgroundColorHex":"#FFFFFF","defaultFontName":"HelveticaNeue"}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(BookStyle.self, from: json)
        #expect(decoded.photoOrder == .oldestFirst)
    }

    @Test func photoOrderRoundTripsAndIsAlwaysEncoded() throws {
        for order in PhotoOrder.allCases {
            var style = BookStyle.standard
            style.photoOrder = order
            let data = try JSONEncoder().encode(style)
            #expect(String(decoding: data, as: UTF8.self).contains("\"photoOrder\""))
            #expect(try JSONDecoder().decode(BookStyle.self, from: data).photoOrder == order)
        }
    }
}
