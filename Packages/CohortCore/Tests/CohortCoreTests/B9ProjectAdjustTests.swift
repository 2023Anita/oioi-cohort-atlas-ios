// b9 project settings rules (pure): title normalisation, template append plan (by key or label, never by a
// colliding Field ID alone), date-shift lock. Synthetic definitions only.

import XCTest
@testable import CohortCore

final class B9ProjectAdjustTests: XCTestCase {
    func f(_ key: String, _ n: Int, _ label: String, en: String = "") -> FieldDefinition {
        FieldDefinition(projectId: "p", key: key, fieldNumber: n, label: label, labelEn: en, type: .number)
    }

    func testNormalizedName() {
        XCTAssertEqual(ProjectAdjust.normalizedName("  合成队列 \n"), "合成队列")
        XCTAssertNil(ProjectAdjust.normalizedName("   "))
        XCTAssertNil(ProjectAdjust.normalizedName(""))
    }

    func testMissingFieldsMatchesByKeyOrLabelNotByFieldId() {
        let existing = [f("age_years", 1001, "年龄", en: "Age"), f("asa_class", 1002, "ASA 分级")]
        let t = ProjectTemplate(name: "合成模板", fields: [
            f("AGE_YEARS", 2001, "年龄（岁）"),          // same key (case-insensitive) → present
            f("asa", 2002, "ASA 分级"),                  // same label → present
            f("bmi", 2003, "体质指数", en: " age "),      // same English label → present
            f("crp", 1001, "C 反应蛋白"),                 // Field ID collides only → still a new variable
            f("pct", 2005, "降钙素原"),
            f("pct2", 2006, "降钙素原"),                 // duplicate label inside the template → added once
        ])
        let missing = ProjectAdjust.missingFields(of: t, in: existing)
        XCTAssertEqual(missing.map(\.key), ["crp", "pct"])
        XCTAssertTrue(ProjectAdjust.missingFields(of: t, in: existing + missing).isEmpty, "second append adds nothing")
    }

    func testDateShiftLock() {
        XCTAssertFalse(ProjectAdjust.dateShiftLocked(patientCount: 0, documentCount: 0))
        XCTAssertTrue(ProjectAdjust.dateShiftLocked(patientCount: 1, documentCount: 0))
        XCTAssertTrue(ProjectAdjust.dateShiftLocked(patientCount: 0, documentCount: 1))
    }
}
