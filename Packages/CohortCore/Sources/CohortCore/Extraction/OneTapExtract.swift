// OiOi Cohort Atlas · b27 一键抽取 + 模板删除 (pure parts, tested on Linux).
//
// 一键抽取: one prominent button (今天 card, 病历 page top) instead of 病历 → + → 抽取全部未处理文档. It counts the
// records not read yet (and those that cannot be read before they belong to a patient), and offers 全部重新抽取 after
// a template or variable change. Re-extraction never touches what a person decided:
//   • a value someone confirmed (accepted), changed (edited), rejected, or typed (manual) is not sent to the rules or the
//     model again — `ReextractTargets.decided` keeps those variables out of the run — and the store refuses to write an
//     extracted value over it (CohortRepository.upsert);
//   • a value still waiting for review (pending) is read again only from the record it came from; a different reading
//     replaces it as pending and the old value goes into the audit trail (old → new);
//   • lab rows someone reviewed stay; the same printed line is not added again, also when the reviewer had changed its
//     value (the extracted literal is taken from the audit trail); rows still pending are replaced, and a pending row
//     the new run no longer reads is logged in the audit trail before it goes.
// 模板删除: built-in templates cannot be deleted; deleting the template chosen in 新建项目 falls back to the default
// starting point (空白). A project made from a template keeps its own copy of the fields and rules (instantiate), so
// deleting the template never changes it.

import Foundation

/// What 一键抽取 would do now for a project's records.
public struct OneTapExtractPlan: Sendable, Hashable {
    /// Records with a patient and no extraction yet (一键抽取 queues these), in list order.
    public var toExtract: [String]
    /// Records not read yet that wait for a patient (待归档): they cannot be extracted before they are filed.
    public var waitingForPatient: Int
    /// Records with a patient (全部重新抽取 queues these).
    public var all: [String]
    /// Records already extracted.
    public var extracted: Int

    public var isEmpty: Bool { all.isEmpty && waitingForPatient == 0 }
    /// Nothing left to read (the button shows 全部已抽取).
    public var allExtracted: Bool { toExtract.isEmpty }

    public init(documents: [Document], hidden: Set<String> = []) {
        let docs = documents.filter { !hidden.contains($0.id) }
        toExtract = docs.filter { $0.patientId != nil && $0.extractedAt == nil }.map(\.id)
        waitingForPatient = docs.filter { $0.patientId == nil && $0.extractedAt == nil }.count
        all = docs.filter { $0.patientId != nil }.map(\.id)
        extracted = docs.filter { $0.extractedAt != nil }.count
    }
}

/// The 第 n/N 份 line of a run: n is the record being read (finished + 1, at most N).
public enum OneTapProgress {
    public static func position(finished: Int, total: Int) -> (n: Int, total: Int) {
        guard total > 0 else { return (0, 0) }
        return (min(total, max(1, finished + 1)), total)
    }
}

public enum ReextractTargets {
    /// A person decided this value: confirmed, changed, rejected, or typed in by hand.
    public static func isDecided(_ v: FieldValue) -> Bool {
        v.origin == .manual || v.reviewStatus == .accepted || v.reviewStatus == .edited || v.reviewStatus == .rejected
    }

    /// Variables (field keys) of one patient that the rules and the model must leave alone when `documentId` is read.
    /// First extraction (`reextract` false): every variable that already has a value or a coded absence (as before b27).
    /// 全部重新抽取: decided values, and pending values read from another record (each record re-reads only its own).
    public static func settled(values: [FieldValue], patientId: String, documentId: String, reextract: Bool) -> Set<String> {
        var out = Set<String>()
        for v in values where v.patientId == patientId && (v.isPresent || v.missing != nil) {
            if !reextract || isDecided(v) || v.sourceDocumentId != documentId { out.insert(v.fieldKey) }
        }
        return out
    }
}

public enum TemplateDeletion {
    /// Built-in (bundled, synthetic example) templates stay; templates saved or imported on this device can go.
    public static func canDelete(_ t: ProjectTemplate) -> Bool {
        t.source != .builtIn && !t.id.hasPrefix("builtin.")
    }

    /// The starting point chosen in 新建项目 after a template was deleted: nil = the default (空白) when the deleted one
    /// was chosen, else the choice stays.
    public static func selectionAfterDelete(selected: String?, deleted: String) -> String? {
        selected == deleted ? nil : selected
    }
}
