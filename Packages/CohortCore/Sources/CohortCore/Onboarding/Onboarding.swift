// OiOi Cohort Atlas · b10 guidance logic (pure). Guidance only points the way: nothing here confirms, edits or
// assigns data by itself — a suggestion is applied only when a person accepts it.
//
//  • OnboardingChecklist — the 上手清单 on the overview: six steps along the main line
//    (project → first patient → first document → one extraction → 10 reviewed values → one export).
//  • PatientSuggester — "material first, patient after": suggest the patient of an imported file from a research
//    ID (study code) in its file name, then in its (already de-identified) text. Ambiguous or no match → no
//    suggestion; the file waits in 待归档 (inbox) until a person assigns it.
//  • ImportBatch — which picked files are duplicates (same SHA-256 as a stored document or as an earlier file
//    of the same batch) and are skipped.

import Foundation

public enum OnboardingStep: String, CaseIterable, Sendable, Codable {
    case project, patient, document, extraction, review, export
}

public struct OnboardingChecklist: Sendable, Hashable {
    /// Values a person confirmed / edited / rejected before the review step counts as done.
    public static let reviewTarget = 10

    public var done: Set<OnboardingStep>
    public var reviewed: Int

    public init(hasProject: Bool, patients: Int, documents: Int, extractedDocuments: Int, reviewedValues: Int, exports: Int) {
        var d = Set<OnboardingStep>()
        if hasProject { d.insert(.project) }
        if patients > 0 { d.insert(.patient) }
        if documents > 0 { d.insert(.document) }
        if extractedDocuments > 0 { d.insert(.extraction) }
        if reviewedValues >= Self.reviewTarget { d.insert(.review) }
        if exports > 0 { d.insert(.export) }
        done = d
        reviewed = reviewedValues
    }

    public var completed: Int { done.count }
    public var total: Int { OnboardingStep.allCases.count }
    public var isComplete: Bool { completed == total }
    public var progress: Double { Double(completed) / Double(total) }
    /// First step not done yet (the one to highlight), nil when all are done.
    public var next: OnboardingStep? { OnboardingStep.allCases.first { !done.contains($0) } }
    public func isDone(_ s: OnboardingStep) -> Bool { done.contains(s) }
}

public enum PatientSuggester {
    public struct Candidate: Sendable, Hashable {
        public var id: String
        public var studyCode: String
        public init(id: String, studyCode: String) { self.id = id; self.studyCode = studyCode }
    }

    public enum Source: String, Sendable, Hashable { case fileName, text }

    public struct Suggestion: Sendable, Hashable {
        public var patientId: String
        public var studyCode: String
        public var source: Source
    }

    /// The single patient whose study code appears in the file name (preferred) or the text as a whole token
    /// (not inside a longer code: "C01-0001" does not match "C01-00012"). Several matches → nil (ambiguous).
    public static func suggest(fileName: String, text: String = "", patients: [Candidate]) -> Suggestion? {
        if let s = unique(in: fileName, patients: patients) { return Suggestion(patientId: s.id, studyCode: s.studyCode, source: .fileName) }
        if containsAny(fileName, patients: patients) { return nil }   // ambiguous file name: do not fall back to the text
        if !text.isEmpty, let s = unique(in: text, patients: patients) { return Suggestion(patientId: s.id, studyCode: s.studyCode, source: .text) }
        return nil
    }

    static func matches(_ haystack: String, _ code: String) -> Bool {
        let code = code.trimmingCharacters(in: .whitespaces)
        guard code.count >= 3 else { return false }
        let h = haystack.uppercased(), c = code.uppercased()
        var search = h.startIndex..<h.endIndex
        while let r = h.range(of: c, range: search) {
            let before = r.lowerBound == h.startIndex ? nil : h[h.index(before: r.lowerBound)]
            let after = r.upperBound == h.endIndex ? nil : h[r.upperBound]
            if !isCodeChar(before) && !isCodeChar(after) { return true }
            search = h.index(after: r.lowerBound)..<h.endIndex
        }
        return false
    }

    static func isCodeChar(_ c: Character?) -> Bool {
        guard let c else { return false }
        return c.isASCII && (c.isLetter || c.isNumber)
    }

    static func unique(in s: String, patients: [Candidate]) -> Candidate? {
        let hits = patients.filter { matches(s, $0.studyCode) }
        // A code that is a prefix-with-separator of another ("C01-1" vs "C01-1-2") is not a separate hit.
        let codes = Set(hits.map { $0.studyCode.uppercased() })
        return codes.count == 1 ? hits.first : nil
    }

    static func containsAny(_ s: String, patients: [Candidate]) -> Bool { patients.contains { matches(s, $0.studyCode) } }
}

public enum ImportBatch {
    public struct Plan: Sendable, Hashable {
        /// Indexes (into the picked list) to import, in order.
        public var keep: [Int]
        /// Indexes skipped because the same content is already stored in the project.
        public var alreadyStored: [Int]
        /// Indexes skipped because an earlier file of this batch has the same content.
        public var repeatedInBatch: [Int]
        public var skipped: Int { alreadyStored.count + repeatedInBatch.count }
    }

    /// `hashes[i]` is the SHA-256 of picked file i (nil when it could not be read — kept, the import reports it).
    public static func plan(hashes: [String?], existing: Set<String>) -> Plan {
        var seen = Set<String>()
        var p = Plan(keep: [], alreadyStored: [], repeatedInBatch: [])
        for (i, h) in hashes.enumerated() {
            guard let h, !h.isEmpty else { p.keep.append(i); continue }
            let k = h.lowercased()
            if existing.contains(k) { p.alreadyStored.append(i) }
            else if seen.contains(k) { p.repeatedInBatch.append(i) }
            else { seen.insert(k); p.keep.append(i) }
        }
        return p
    }
}
