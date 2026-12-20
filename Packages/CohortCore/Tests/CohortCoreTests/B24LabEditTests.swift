// b24 修改化验行: what the 核对卡 makes of a typed lab result. Synthetic values only.
import XCTest
@testable import CohortCore

final class B24LabEditTests: XCTestCase {
    private func row(_ raw: String, unit: String, ref: (Double?, Double?) = (nil, nil)) -> LabResult {
        let p = ResultValueParser.parse(raw)
        return LabResult(patientId: "pt", specimen: .wholeBlood, itemId: 900044, rawName: "单核细胞百分比(MN%)", comparator: p.comparator, value: p.value,
                         valueText: p.valueText, unit: unit, refLow: ref.0, refHigh: ref.1, flag: p.flag, method: .model, confidence: 0.7,
                         valueRaw: raw, valueKind: p.kind)
    }

    private func edited(_ o: LabHandEdit.Outcome, file: StaticString = #filePath, line: UInt = #line) -> LabResult? {
        if case .edited(let r) = o { return r }
        XCTFail("not edited: \(o)", file: file, line: line); return nil
    }

    func testPrefillIsTheResultWithoutUnit() {
        XCTAssertEqual(LabHandEdit.prefill(row("78", unit: "%")), "78")
        XCTAssertEqual(LabHandEdit.prefill(row("<0.5", unit: "mg/L")), "<0.5")
        XCTAssertEqual(LabHandEdit.prefill(row("阴性", unit: "")), "阴性")
    }

    func testNumberEdited() throws {
        let r = try XCTUnwrap(edited(LabHandEdit.apply("80", unit: "%", to: row("78", unit: "%", ref: (3, 10)))))
        XCTAssertEqual(r.value, 80); XCTAssertEqual(r.valueKind, .numeric); XCTAssertEqual(r.comparator, .eq)
        XCTAssertEqual(r.displayValue, "80"); XCTAssertEqual(r.unit, "%")
        XCTAssertEqual(r.flag, .high, "flag follows the new value and the reference range")
    }

    func testUnitTypedWithTheNumberAndFullWidth() throws {
        let r = try XCTUnwrap(edited(LabHandEdit.apply("８０ %", unit: "%", to: row("78", unit: "%"))))
        XCTAssertEqual(r.value, 80)
        let c = try XCTUnwrap(edited(LabHandEdit.apply("4,1", unit: "mmol/L", to: row("4.4", unit: "mmol/L"))))
        XCTAssertEqual(c.value, 4.1)
    }

    func testCensoredValuesAreAccepted() throws {
        let lo = try XCTUnwrap(edited(LabHandEdit.apply("<0.5", unit: "mg/L", to: row("8.2", unit: "mg/L"))))
        XCTAssertEqual(lo.valueKind, .censored); XCTAssertEqual(lo.comparator, .lt); XCTAssertEqual(lo.value, 0.5)
        XCTAssertEqual(lo.displayValue, "<0.5")
        let hi = try XCTUnwrap(edited(LabHandEdit.apply(">2500", unit: "pg/mL", to: row("2400", unit: "pg/mL"))))
        XCTAssertEqual(hi.comparator, .gt); XCTAssertEqual(hi.value, 2500); XCTAssertEqual(hi.displayValue, ">2500")
        XCTAssertNil(hi.flag)
    }

    func testUnitCanBeChanged() throws {
        let r = try XCTUnwrap(edited(LabHandEdit.apply("77", unit: "umol/L", to: row("77", unit: "mg/dL"))))
        XCTAssertEqual(r.unit, "μmol/L")
    }

    func testInvalidEmptyUnchanged() {
        XCTAssertEqual(LabHandEdit.apply("abc", unit: "%", to: row("78", unit: "%")), .invalid)
        XCTAssertEqual(LabHandEdit.apply("阳性", unit: "%", to: row("78", unit: "%")), .invalid)
        XCTAssertEqual(LabHandEdit.apply("  ", unit: "%", to: row("78", unit: "%")), .empty)
        XCTAssertEqual(LabHandEdit.apply("%", unit: "%", to: row("78", unit: "%")), .empty)
        XCTAssertEqual(LabHandEdit.apply("78", unit: "%", to: row("78", unit: "%")), .unchanged)
        XCTAssertEqual(LabHandEdit.apply("78.0", unit: "%", to: row("78", unit: "%")), .unchanged)
    }

    func testQualitativeRowTakesText() throws {
        let r = try XCTUnwrap(edited(LabHandEdit.apply("阳性", unit: "", to: row("阴性", unit: ""))))
        XCTAssertEqual(r.valueKind, .qualitative); XCTAssertEqual(r.displayValue, "阳性")
        let t = try XCTUnwrap(edited(LabHandEdit.apply("1:320", unit: "", to: row("阴性", unit: ""))))
        XCTAssertEqual(t.valueKind, .titer); XCTAssertEqual(t.displayValue, "1:320")
    }
}
