// b10 guidance logic: getting-started checklist, patient suggestion from file name / text, duplicate skipping.
// Synthetic study codes and hashes only.

import XCTest
@testable import CohortCore

final class B10OnboardingTests: XCTestCase {
    func testChecklistSteps() {
        let empty = OnboardingChecklist(hasProject: true, patients: 0, documents: 0, extractedDocuments: 0, reviewedValues: 0, exports: 0)
        XCTAssertEqual(empty.completed, 1); XCTAssertEqual(empty.next, .patient); XCTAssertFalse(empty.isComplete)
        let nine = OnboardingChecklist(hasProject: true, patients: 2, documents: 3, extractedDocuments: 1, reviewedValues: 9, exports: 0)
        XCTAssertEqual(nine.next, .review, "review needs 10 values")
        XCTAssertEqual(nine.completed, 4)
        let all = OnboardingChecklist(hasProject: true, patients: 1, documents: 1, extractedDocuments: 1, reviewedValues: 10, exports: 1)
        XCTAssertTrue(all.isComplete); XCTAssertNil(all.next); XCTAssertEqual(all.progress, 1)
        XCTAssertEqual(OnboardingStep.allCases.count, 6)
    }

    let pts = [PatientSuggester.Candidate(id: "a", studyCode: "C01-0001"),
               PatientSuggester.Candidate(id: "b", studyCode: "C01-0002"),
               PatientSuggester.Candidate(id: "c", studyCode: "C01-00012")]

    func testSuggestFromFileName() {
        let s = PatientSuggester.suggest(fileName: "c01-0001_胸水生化_文字版.pdf", patients: pts)
        XCTAssertEqual(s?.patientId, "a"); XCTAssertEqual(s?.source, .fileName)
        XCTAssertEqual(PatientSuggester.suggest(fileName: "C01-00012 血常规.jpg", patients: pts)?.patientId, "c", "whole token only")
        XCTAssertNil(PatientSuggester.suggest(fileName: "IMG_4021.HEIC", patients: pts))
        XCTAssertNil(PatientSuggester.suggest(fileName: "C01-0001+C01-0002.pdf", patients: pts), "two codes → inbox")
    }

    func testSuggestFromTextOnlyWhenFileNameSilent() {
        let s = PatientSuggester.suggest(fileName: "scan_2026.pdf", text: "研究编号：C01-0002\n白细胞 5.2", patients: pts)
        XCTAssertEqual(s?.patientId, "b"); XCTAssertEqual(s?.source, .text)
        XCTAssertNil(PatientSuggester.suggest(fileName: "scan.pdf", text: "C01-0001 / C01-0002", patients: pts))
        XCTAssertNil(PatientSuggester.suggest(fileName: "C01-0001 C01-0002.pdf", text: "C01-0001", patients: pts),
                     "an ambiguous file name is not overridden by the text")
    }

    func testImportBatchSkipsDuplicates() {
        let p = ImportBatch.plan(hashes: ["AA", "bb", "aa", nil, "cc", "BB"], existing: ["cc"])
        XCTAssertEqual(p.keep, [0, 1, 3])
        XCTAssertEqual(p.alreadyStored, [4])
        XCTAssertEqual(p.repeatedInBatch, [2, 5])
        XCTAssertEqual(p.skipped, 3)
    }
}
