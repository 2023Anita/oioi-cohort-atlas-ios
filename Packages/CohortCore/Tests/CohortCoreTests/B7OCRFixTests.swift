// b7: OCR fix-ups and glyph folding seen on a real device screenshot (b6, iPhone): "Sa02", "淋巴细胞百分比(EYMPH96)",
// "単核細胞百分比(MONO%)" were left unmapped at 29 % confidence. Synthetic names only.

import XCTest
@testable import CohortCore

final class B7OCRFixTests: XCTestCase {
    let dict = LabDictionary.builtIn

    func testDigitZeroForLetterOInGasNames() {
        XCTAssertEqual(TextNorm.ocrFixed(TextNorm.key("Sa02")), "sao2")
        XCTAssertEqual(TextNorm.ocrFixed(TextNorm.key("PC02")), "pco2")
        let m = dict.match("Sa02", specimenHint: .wholeBlood)
        XCTAssertEqual(m?.item.id, 900050)
        XCTAssertGreaterThanOrEqual(m?.confidence ?? 0, 0.9)
    }

    func testPercentReadAs96AndLReadAsE() {
        XCTAssertEqual(TextNorm.ocrFixed(TextNorm.key("EYMPH96")), "lymph%")
        XCTAssertEqual(TextNorm.ocrFixed(TextNorm.key("MONO96")), "mono%")
        // A trailing 96 after a digit or a single letter is left alone.
        XCTAssertEqual(TextNorm.ocrFixed("ca196"), "ca196")
        XCTAssertEqual(TextNorm.ocrFixed("b96"), "b96")
        for raw in ["淋巴细胞百分比(EYMPH96)", "淋巴细胞百分比 (LYMPH%)", "EYMPH96", "LYMPH%"] {
            let m = dict.match(raw, specimenHint: .wholeBlood)
            XCTAssertEqual(m?.item.id, 900043, raw)
            XCTAssertGreaterThanOrEqual(m?.confidence ?? 0, 0.9, raw)
        }
    }

    func testJapaneseAndTraditionalGlyphsFoldToSimplified() {
        XCTAssertEqual(TextNorm.simplifiedGlyphs("単核細胞百分比"), "单核细胞百分比")
        XCTAssertEqual(TextNorm.simplifiedGlyphs("單核細胞"), "单核细胞")
        for raw in ["単核細胞百分比(MONO%)", "单核細胞百分比 (MONO%)", "單核細胞百分比"] {
            let m = dict.match(raw, specimenHint: .wholeBlood)
            XCTAssertEqual(m?.item.id, 900044, raw)
            XCTAssertEqual(m?.item.nameZh, "单核细胞百分比")
            XCTAssertGreaterThanOrEqual(m?.confidence ?? 0, 0.9, raw)
        }
    }

    func testPleuralTwinStillWins() {
        // On a pleural-fluid report the blood differential name is the fluid item; on blood it is the blood item.
        XCTAssertEqual(dict.match("淋巴细胞百分比", specimenHint: .pleuralFluid)?.item.id, 900031)
        XCTAssertEqual(dict.match("胸水淋巴细胞百分比")?.item.id, 900031)
        XCTAssertEqual(dict.match("淋巴细胞百分比", specimenHint: .wholeBlood)?.item.id, 900043)
        XCTAssertEqual(dict.match("淋巴细胞%", specimenHint: .wholeBlood)?.item.id, 900043)
    }
}
