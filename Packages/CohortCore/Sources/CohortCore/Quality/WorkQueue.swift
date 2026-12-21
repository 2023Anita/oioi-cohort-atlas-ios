// OiOi Cohort Atlas · b15 (v5 step 1): one 待处理 queue instead of three entry points with three counts.
//
// Before b15 the same thing was counted up to three times: the review queue (values / labs / events / observations
// waiting for a person), the missing dashboard (unexplained gaps) and QC (which also listed every unreviewed
// low-confidence value). The queue below has three buckets and one total:
//   • 待核对 review   — everything waiting for a person, plus QC findings about a single value (range, coding, type,
//                       unit, stay); a finding about an item that already waits for review is folded into that item;
//   • 缺失   missing  — one item per patient × required / conditional / recommended variable with an unexplained gap (coded
//                       absences ND / NR / NA / UV are answers, not gaps), grouped by variable;
//   • 冲突   conflict — department-space sync conflicts (two values, two members) and QC contradictions between facts
//                       (same lab twice with different values, A after B, overlapping stays, outcome inconsistent).
// `unreviewedLowConfidence` is never an item of its own: it is the review item itself.
// The app's tab badge, the 今天 page and the 待处理 page all read `total` and the three bucket counts from here.

import Foundation

public enum WorkBucket: String, Sendable, Hashable, CaseIterable, Identifiable {
    case review, missing, conflict
    public var id: String { rawValue }
}

/// b19: 待处理 narrowed to one patient or one record (opened from the read-only patient page / record page).
public enum WorkFilter: Sendable, Hashable {
    case patient(String)
    case document(String)
}

/// What a queue item points at.
public enum WorkSubject: Sendable, Hashable {
    /// A research value waiting for review (FieldValue id).
    case value(String)
    case lab(String)
    case event(String)
    case observation(String)
    /// A QC finding not covered by another item (QCIssue id).
    case qc(String)
    /// An unexplained gap: patient × variable.
    case gap(patientId: String, fieldKey: String)
    /// A department-space sync conflict (SyncConflict id).
    case syncConflict(String)
    /// Several QC findings that describe one contradiction (e.g. the same lab item reported twice with different
    /// values: one finding per result, one item here).
    case qcGroup([String])
}

public struct WorkItem: Sendable, Hashable, Identifiable {
    public var id: String
    public var bucket: WorkBucket
    public var subject: WorkSubject
    public var patientId: String?
    public var fieldKey: String?
    public var documentId: String?
    /// Extraction confidence for review items.
    public var confidence: Double?
    /// QC findings folded into this item (their kinds, and the issues themselves for the explanation).
    public var findings: [QCIssue]
    public var severity: QCSeverity?
    /// b19: the fact a research value was taken from, when it also waits for review (F1008 血清 CEA ← 化验项 癌胚抗原):
    /// one card for both; confirming the value confirms the fact.
    public var linked: WorkSubject?

    public init(id: String, bucket: WorkBucket, subject: WorkSubject, patientId: String? = nil, fieldKey: String? = nil,
                documentId: String? = nil, confidence: Double? = nil, findings: [QCIssue] = [], severity: QCSeverity? = nil,
                linked: WorkSubject? = nil) {
        self.id = id; self.bucket = bucket; self.subject = subject; self.patientId = patientId; self.fieldKey = fieldKey
        self.documentId = documentId; self.confidence = confidence; self.findings = findings; self.severity = severity
        self.linked = linked
    }

    /// The lab / observation folded into this item.
    public var linkedFactId: String? {
        switch linked {
        case .lab(let id)?, .observation(let id)?, .event(let id)?: return id
        default: return nil
        }
    }
}

/// A sync conflict reduced to what the queue shows: the two values and who wrote them, when.
public struct WorkConflict: Sendable, Hashable, Identifiable {
    public var id: String
    public var entity: String
    public var patientId: String?
    public var fieldKey: String?
    public var localValue: String
    public var incomingValue: String
    public var localAuthor: String
    public var incomingAuthor: String
    public var localAt: Date?
    public var incomingAt: Date?
    public var detectedAt: Date
    public var reason: String

    public init(id: String, entity: String, patientId: String?, fieldKey: String?, localValue: String, incomingValue: String,
                localAuthor: String, incomingAuthor: String, localAt: Date?, incomingAt: Date?, detectedAt: Date, reason: String = "") {
        self.id = id; self.entity = entity; self.patientId = patientId; self.fieldKey = fieldKey
        self.localValue = localValue; self.incomingValue = incomingValue; self.localAuthor = localAuthor
        self.incomingAuthor = incomingAuthor; self.localAt = localAt; self.incomingAt = incomingAt
        self.detectedAt = detectedAt; self.reason = reason
    }
}

/// 缺失 grouped by variable: who lacks it and how many of them have a document that may hold it.
public struct WorkMissingGroup: Sendable, Hashable, Identifiable {
    public var id: String { fieldKey }
    public var fieldKey: String
    public var fieldNumber: Int
    public var label: String
    public var requirement: Requirement
    public var patientIds: [String]
    /// Of those patients, how many have an unprocessed document or a matching fact (可补).
    public var fillable: Int
}

public struct WorkQueue: Sendable, Hashable {
    public var review: [WorkItem]
    public var missing: [WorkItem]
    public var conflicts: [WorkItem]
    public var missingGroups: [WorkMissingGroup]
    public var conflictDetails: [String: WorkConflict]
    /// b19: lab results waiting for review whose item no variable and no derivation rule uses (其他化验, folded, not in
    /// the main queue or its count).
    public var otherLabs: [WorkItem]
    /// b19 (优化建议 v2 #5): observations (体温, 脉搏 …) waiting for review that no variable uses (未用的观察记录, an
    /// audit list; each can still be reviewed with the same card).
    public var unusedObservations: [WorkItem]

    public init(review: [WorkItem] = [], missing: [WorkItem] = [], conflicts: [WorkItem] = [],
                missingGroups: [WorkMissingGroup] = [], conflictDetails: [String: WorkConflict] = [:],
                otherLabs: [WorkItem] = [], unusedObservations: [WorkItem] = []) {
        self.review = review; self.missing = missing; self.conflicts = conflicts
        self.missingGroups = missingGroups; self.conflictDetails = conflictDetails
        self.otherLabs = otherLabs; self.unusedObservations = unusedObservations
    }

    /// b19: the queue narrowed to one patient or one record (病历详情 / 患者页 → "N 项待核对 →").
    public func filtered(_ f: WorkFilter?) -> WorkQueue {
        guard let f else { return self }
        func keep(_ i: WorkItem) -> Bool {
            switch f {
            case .patient(let p): return i.patientId == p
            case .document(let d): return i.documentId == d
            }
        }
        var q = self
        q.review = review.filter(keep); q.missing = missing.filter(keep); q.conflicts = conflicts.filter(keep)
        q.otherLabs = otherLabs.filter(keep); q.unusedObservations = unusedObservations.filter(keep)
        let gaps = Set(q.missing.compactMap(\.fieldKey))
        q.missingGroups = missingGroups.filter { gaps.contains($0.fieldKey) }.map { g in
            var g = g; g.patientIds = g.patientIds.filter { pid in q.missing.contains { $0.patientId == pid && $0.fieldKey == g.fieldKey } }; return g
        }
        return q
    }

    /// Items to review for one record (its own facts and the values read from it), for the record's banner.
    /// b26: counted directly (it narrowed the whole queue, gaps and groups included, twice per call).
    public func reviewCount(_ f: WorkFilter) -> Int {
        func keep(_ i: WorkItem) -> Bool {
            switch f {
            case .patient(let p): return i.patientId == p
            case .document(let d): return i.documentId == d
            }
        }
        return review.reduce(0) { $0 + (keep($1) ? 1 : 0) } + conflicts.reduce(0) { $0 + (keep($1) ? 1 : 0) }
    }

    public static let empty = WorkQueue()

    /// The one number: tab badge, 今天, 待处理 header.
    public var total: Int { review.count + missing.count + conflicts.count }

    /// b20 (A11): the red badge (tab bar, sidebar) — values to review + conflicts. Gaps are shown on their own
    /// (待处理 缺失 segment), never in the badge; 概览 / 导出 / 冻结 read the same `count(.review)`.
    public var badgeCount: Int { review.count + conflicts.count }

    /// "99+" over 99.
    public static func badgeText(_ n: Int) -> String { n > 99 ? "99+" : "\(n)" }

    public func count(_ bucket: WorkBucket) -> Int {
        switch bucket {
        case .review: review.count
        case .missing: missing.count
        case .conflict: conflicts.count
        }
    }

    /// Items of one bucket, or all of them (nil) in the order the 待处理 page lists them: conflicts first (someone
    /// has to decide between two values), then gaps by variable, then values waiting for review.
    public func items(_ bucket: WorkBucket?) -> [WorkItem] {
        switch bucket {
        case .review?: review
        case .missing?: missing
        case .conflict?: conflicts
        case nil: conflicts + missing + review
        }
    }

    /// The item to do first (先处理).
    public var first: WorkItem? { items(nil).first }

    public func item(id: String) -> WorkItem? { (items(nil) + otherLabs + unusedObservations).first { $0.id == id } }

    /// 1-based position of an item in a list ("第 n / N 条").
    public func position(of id: String, in bucket: WorkBucket?) -> (n: Int, total: Int)? {
        let list = items(bucket)
        guard let i = list.firstIndex(where: { $0.id == id }) else { return nil }
        return (i + 1, list.count)
    }

    // MARK: build

    /// QC kinds that describe a contradiction between two facts (冲突); every other kind is about one value (待核对).
    public static let contradictionKinds: Set<QCKind> = [.duplicateConflict, .temporal, .stayConflict, .stayTiming, .outcomeConsistency]

    public static func build(fields: [FieldDefinition], patients: [Patient], values: [FieldValue], labs: [LabResult],
                             events: [ClinicalEvent], observations: [ClinicalObservation], qc: [QCIssue],
                             missing: [FieldMissingStat], conflicts: [WorkConflict] = [],
                             hidden: Set<String> = [], rules: [DerivationRule] = [], legacy: Bool = false) -> WorkQueue {
        let fieldByKey = Dictionary(fields.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let studyOrder = Dictionary(patients.map { ($0.id, $0.studyCode) }, uniquingKeysWith: { a, _ in a })
        var review: [WorkItem] = []
        // Review items, indexed so QC findings can be folded into them.
        var byFact: [String: Int] = [:]
        var byValue: [String: Int] = [:]   // "patient|field" → index (baseline slot)
        // b19: items of the dictionary a variable or a derivation rule reads (a fact of any other item is not in the
        // main queue: 其他化验 / 未用的观察记录). `legacy` = the b15–b18 queue, for before / after counts.
        let used = Set(fields.filter { !$0.isDeprecated }.compactMap(\.labItemId)).union(rules.flatMap(\.labItemIds))
        let pendingLabIds = Set(labs.filter { $0.reviewStatus == .pending && !hidden.contains($0.id) }.map(\.id))
        let pendingObsIds = Set(observations.filter { $0.reviewStatus == .pending && !hidden.contains($0.id) }.map(\.id))
        var factDoc: [String: String] = [:]
        for l in labs where pendingLabIds.contains(l.id) { if let d = l.sourceDocumentId { factDoc[l.id] = d } }
        for o in observations where pendingObsIds.contains(o.id) { if let d = o.sourceDocumentId { factDoc[o.id] = d } }
        var folded = Set<String>()
        for v in values where v.reviewStatus == .pending && !hidden.contains(v.id) {
            guard let f = fieldByKey[v.fieldKey], !f.isDeprecated else { continue }
            byValue[v.patientId + "|" + v.fieldKey] = review.count
            var linked: WorkSubject?
            if !legacy, let fid = v.sourceFactId, !folded.contains(fid) {
                if pendingLabIds.contains(fid) { linked = .lab(fid) } else if pendingObsIds.contains(fid) { linked = .observation(fid) }
                if linked != nil { folded.insert(fid); byFact[fid] = review.count }
            }
            let doc = v.sourceDocumentId ?? v.sourceFactId.flatMap { factDoc[$0] }
            review.append(WorkItem(id: "value:" + v.id, bucket: .review, subject: .value(v.id), patientId: v.patientId,
                                   fieldKey: v.fieldKey, documentId: doc, confidence: v.confidence, linked: linked))
        }
        var otherLabs: [WorkItem] = [], unusedObs: [WorkItem] = []
        var byOther: [String: (Bool, Int)] = [:]   // fact id → (is lab, index in otherLabs / unusedObs)
        for l in labs where l.reviewStatus == .pending && !hidden.contains(l.id) && !folded.contains(l.id) {
            let item = WorkItem(id: "lab:" + l.id, bucket: .review, subject: .lab(l.id), patientId: l.patientId,
                                documentId: l.sourceDocumentId, confidence: l.confidence)
            if !legacy, !(l.itemId.map(used.contains) ?? false) {
                byOther[l.id] = (true, otherLabs.count); otherLabs.append(item); continue
            }
            byFact[l.id] = review.count
            review.append(item)
        }
        for e in events where e.reviewStatus == .pending && !hidden.contains(e.id) {
            byFact[e.id] = review.count
            review.append(WorkItem(id: "event:" + e.id, bucket: .review, subject: .event(e.id), patientId: e.patientId,
                                   documentId: e.sourceDocumentId, confidence: e.confidence))
        }
        for o in observations where o.reviewStatus == .pending && !hidden.contains(o.id) && !folded.contains(o.id) {
            let item = WorkItem(id: "obs:" + o.id, bucket: .review, subject: .observation(o.id), patientId: o.patientId,
                                documentId: o.sourceDocumentId, confidence: o.confidence)
            if !legacy, !used.contains(o.itemId) {
                byOther[o.id] = (false, unusedObs.count); unusedObs.append(item); continue
            }
            byFact[o.id] = review.count
            review.append(item)
        }

        // Gaps (required, conditional and recommended variables; optional ones are not work).
        var missingItems: [WorkItem] = []
        var groups: [WorkMissingGroup] = []
        var byGap: [String: Int] = [:]
        for st in missing where st.unexplained > 0 && st.requirement != .optional {
            guard let f = fieldByKey[st.fieldKey], !f.isDeprecated else { continue }
            let lacking = st.patientsLacking
            groups.append(WorkMissingGroup(fieldKey: st.fieldKey, fieldNumber: st.fieldNumber, label: st.label,
                                           requirement: st.requirement, patientIds: lacking, fillable: st.fillable))
            for pid in lacking {
                byGap[pid + "|" + st.fieldKey] = missingItems.count
                missingItems.append(WorkItem(id: "gap:" + pid + "|" + st.fieldKey, bucket: .missing,
                                             subject: .gap(patientId: pid, fieldKey: st.fieldKey), patientId: pid, fieldKey: st.fieldKey))
            }
        }

        // QC: fold into the item it is about, or make an item of its own.
        var conflictItems: [WorkItem] = []
        var qcReview: [WorkItem] = []
        var duplicateGroups: [String: [QCIssue]] = [:]
        var duplicateOrder: [String] = []
        for issue in qc where issue.kind != .unreviewedLowConfidence {
            if let fid = issue.factId, hidden.contains(fid) { continue }
            if let fid = issue.factId, let i = byFact[fid] {
                review[i].findings.append(issue)
                review[i].severity = worse(review[i].severity, issue.severity)
                continue
            }
            if let fid = issue.factId, let (isLab, i) = byOther[fid] {
                if isLab { otherLabs[i].findings.append(issue); otherLabs[i].severity = worse(otherLabs[i].severity, issue.severity) }
                else { unusedObs[i].findings.append(issue); unusedObs[i].severity = worse(unusedObs[i].severity, issue.severity) }
                continue
            }
            if let k = issue.fieldKey {
                let key = issue.patientId + "|" + k
                if let i = byValue[key] {
                    review[i].findings.append(issue)
                    review[i].severity = worse(review[i].severity, issue.severity)
                    continue
                }
                if let i = byGap[key] {
                    missingItems[i].findings.append(issue)
                    missingItems[i].severity = worse(missingItems[i].severity, issue.severity)
                    continue
                }
            }
            if issue.kind == .duplicateConflict {
                let g = issue.patientId + "|" + issue.detail
                if duplicateGroups[g] == nil { duplicateOrder.append(g) }
                duplicateGroups[g, default: []].append(issue)
                continue
            }
            let item = WorkItem(id: "qc:" + issue.id, bucket: contradictionKinds.contains(issue.kind) ? .conflict : .review,
                                subject: .qc(issue.id), patientId: issue.patientId, fieldKey: issue.fieldKey,
                                findings: [issue], severity: issue.severity)
            if item.bucket == .conflict { conflictItems.append(item) } else { qcReview.append(item) }
        }
        for g in duplicateOrder {
            let issues = duplicateGroups[g] ?? []
            guard let head = issues.first else { continue }
            conflictItems.append(WorkItem(id: "qcg:" + g, bucket: .conflict, subject: .qcGroup(issues.map(\.id)),
                                          patientId: head.patientId, fieldKey: head.fieldKey, findings: issues, severity: head.severity))
        }

        // Sync conflicts first among conflicts, newest first (same moment: by study code, variable, id).
        // b15 fix: every order below ends in study code → variable number → item id, so 先处理 and the 冲突 list are
        // the same on every reload (QC findings arrive in no fixed order).
        func code(_ pid: String?) -> String { studyOrder[pid ?? ""] ?? "" }
        func fieldNo(_ k: String?) -> Int { k.flatMap { fieldByKey[$0]?.fieldNumber } ?? Int.max }
        func stable(_ x: WorkItem, _ y: WorkItem) -> Bool {
            let cx = code(x.patientId), cy = code(y.patientId)
            if cx != cy { return cx.compare(cy, options: [.numeric]) == .orderedAscending }
            let fx = fieldNo(x.fieldKey), fy = fieldNo(y.fieldKey)
            if fx != fy { return fx < fy }
            return x.id < y.id
        }
        var details: [String: WorkConflict] = [:]
        let sync = conflicts.map { c -> (WorkConflict, WorkItem) in
            details[c.id] = c
            return (c, WorkItem(id: "sync:" + c.id, bucket: .conflict, subject: .syncConflict(c.id), patientId: c.patientId,
                                fieldKey: c.fieldKey, severity: .error))
        }.sorted { a, b in
            if a.0.detectedAt != b.0.detectedAt { return a.0.detectedAt > b.0.detectedAt }
            return stable(a.1, b.1)
        }.map(\.1)

        // Order: review by severity (errors first), then lowest confidence, then study code, variable, id.
        func rank(_ s: QCSeverity?) -> Int { switch s { case .error?: 0; case .warning?: 1; case .info?: 2; case nil: 3 } }
        let reviewSorted = (review + qcReview).sorted { x, y in
            if rank(x.severity) != rank(y.severity) { return rank(x.severity) < rank(y.severity) }
            let cx = x.confidence ?? 1, cy = y.confidence ?? 1
            if cx != cy { return cx < cy }
            return stable(x, y)
        }
        let qcConflicts = conflictItems.sorted { x, y in
            if rank(x.severity) != rank(y.severity) { return rank(x.severity) < rank(y.severity) }
            return stable(x, y)
        }
        return WorkQueue(review: reviewSorted, missing: missingItems, conflicts: sync + qcConflicts,
                         missingGroups: groups, conflictDetails: details,
                         otherLabs: otherLabs.sorted(by: stable), unusedObservations: unusedObs.sorted(by: stable))
    }

    private static func worse(_ a: QCSeverity?, _ b: QCSeverity) -> QCSeverity {
        guard let a else { return b }
        let order: [QCSeverity] = [.error, .warning, .info]
        return (order.firstIndex(of: a) ?? 2) <= (order.firstIndex(of: b) ?? 2) ? a : b
    }
}

// MARK: deep link into the patient page

/// Where the patient page scrolls and what its banner says when it is opened from a queue (待处理 / QC / 缺失).
public struct PatientFocus: Sendable, Hashable {
    /// inbox / qc / missing: a list the banner leads back to; resume: 继续上次 (scroll + highlight, no banner).
    public enum Origin: String, Sendable, Hashable { case inbox, qc, missing, resume }
    public var patientId: String
    public var fieldKey: String?
    /// The queue item it came from (回到队列 reopens the card there).
    public var itemId: String?
    public var origin: Origin
    /// 1-based position and list length, when it came from a list.
    public var n: Int
    public var total: Int

    public init(patientId: String, fieldKey: String?, itemId: String? = nil, origin: Origin, n: Int = 0, total: Int = 0) {
        self.patientId = patientId; self.fieldKey = fieldKey; self.itemId = itemId; self.origin = origin; self.n = n; self.total = total
    }

    /// Scroll anchor of a variable's row on the patient page.
    public static func anchor(fieldKey: String) -> String { "pv." + fieldKey }
    public var anchor: String? { fieldKey.map(PatientFocus.anchor(fieldKey:)) }

    /// Focus for a queue item: patient + variable + "第 n / N 条" within the list it was opened from.
    public static func from(_ queue: WorkQueue, itemId: String, bucket: WorkBucket?) -> PatientFocus? {
        guard let item = queue.item(id: itemId), let pid = item.patientId else { return nil }
        let pos = queue.position(of: itemId, in: bucket) ?? queue.position(of: itemId, in: nil)
        return PatientFocus(patientId: pid, fieldKey: item.fieldKey, itemId: itemId, origin: .inbox, n: pos?.n ?? 0, total: pos?.total ?? 0)
    }

    /// Focus for a row of a plain list (QC issues, patients lacking a variable): its position in that list.
    public static func inList(patientId: String, fieldKey: String?, origin: Origin, index: Int, count: Int) -> PatientFocus {
        PatientFocus(patientId: patientId, fieldKey: fieldKey, origin: origin, n: index + 1, total: count)
    }
}

// MARK: evidence snippet

/// A few lines of a document's text around the line that holds a value, with that line marked (修正卡 原文片段).
public struct EvidenceSnippet: Sendable, Hashable {
    public var lines: [String]
    /// Index into `lines` of the line to highlight.
    public var highlight: Int

    public init(lines: [String], highlight: Int) { self.lines = lines; self.highlight = highlight }

    /// The first line that contains every needle of a group (tried in order: the most specific group first), with
    /// `radius` lines either side. Matching ignores case and runs of spaces. nil when no group matches or the text is empty.
    public static func find(in text: String, needles groups: [[String]], radius: Int = 2) -> EvidenceSnippet? {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        guard !lines.isEmpty else { return nil }
        func norm(_ s: String) -> String {
            s.lowercased().split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\u{3000}" }).joined(separator: " ")
        }
        let normalized = lines.map(norm)
        for group in groups {
            let ns = group.map(norm).filter { !$0.isEmpty }
            guard !ns.isEmpty else { continue }
            if let i = normalized.firstIndex(where: { line in ns.allSatisfy { line.contains($0) } }) {
                var lo = max(0, i - radius), hi = min(lines.count - 1, i + radius)
                // Skip blank lines at the edges.
                while lo < i && lines[lo].isEmpty { lo += 1 }
                while hi > i && lines[hi].isEmpty { hi -= 1 }
                return EvidenceSnippet(lines: Array(lines[lo...hi]), highlight: i - lo)
            }
        }
        return nil
    }
}

// MARK: correction-card session

/// The cards a 修正卡 session walks through: a snapshot of the list it was opened from, so "第 n / N 条" stays put
/// while saved items leave the live queue; 保存并下一条 skips items that are no longer open.
public struct WorkSession: Sendable, Hashable {
    public var items: [WorkItem]
    public var index: Int

    public init(items: [WorkItem], startAt id: String?) {
        self.items = items
        self.index = id.flatMap { i in items.firstIndex { $0.id == i } } ?? 0
    }

    public var current: WorkItem? { items.indices.contains(index) ? items[index] : nil }
    public var n: Int { index + 1 }
    public var total: Int { items.count }

    /// Next (or previous) item that is still open; nil when there is none in that direction.
    public func step(_ direction: Int, open: Set<String>) -> Int? {
        var i = index + direction
        while items.indices.contains(i) {
            if open.contains(items[i].id) { return i }
            i += direction
        }
        return nil
    }
}
