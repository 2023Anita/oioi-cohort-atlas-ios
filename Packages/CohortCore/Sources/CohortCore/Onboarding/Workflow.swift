// OiOi Cohort Atlas · b11: the work-order structure (sidebar groups), the 下一步 board, review auto-advance,
// the 10-second undo window and the global search. Pure logic, no UI; nothing here confirms, edits or deletes data.

import Foundation

// MARK: sidebar groups

/// The four work-order groups of the sidebar: 收集 → 整理 → 分析 → 发布. 概览 sits above them, 设置 below.
public enum WorkflowGroup: String, CaseIterable, Sendable, Hashable, Identifiable {
    case collect, organize, analyze, publish
    public var id: String { rawValue }

    /// Section ids (the app's `ProjectSection` raw values) in each group, in work order. Every section of the app
    /// appears exactly once across `WorkflowLayout.top` and the groups (checked by B11WorkflowTests).
    public var sections: [String] {
        switch self {
        case .collect: ["patients", "documents"]
        // b20 (A12): 核对 and 缺失 live in 待处理 (its 待核对 / 缺失 segments); the sidebar no longer repeats them.
        case .organize: ["qc", "evaluation"]
        case .analyze: ["cohort", "fields"]
        case .publish: ["versions", "export", "sharing"]
        }
    }
}

public enum WorkflowLayout {
    /// Shown above the groups. b15: 今天 and 待处理 (the merged review / missing / conflict queue) come first.
    public static let top = ["today", "inbox", "overview"]
    /// Every section id in sidebar order.
    public static var allSections: [String] { top + WorkflowGroup.allCases.flatMap(\.sections) }
    /// b20 (A12): sections still in the app (opened from a link) but not listed in the sidebar — their work is in 待处理.
    public static let folded = ["review", "missing"]
    /// Group of a section (nil for 概览).
    public static func group(of section: String) -> WorkflowGroup? {
        WorkflowGroup.allCases.first { $0.sections.contains(section) }
    }
}

// MARK: 下一步 board

/// What the overview suggests next: values waiting for a person, the variable with the most unexplained gaps,
/// and the last export. Each item opens its page; none of them changes data.
public struct NextStepBoard: Sendable, Hashable {
    public enum Item: String, Sendable, Hashable, CaseIterable { case review, missing, export }

    public var pendingReview: Int
    /// Variable with the most unexplained gaps, nil / "" / 0 when nothing is missing.
    public var topMissingKey: String?
    public var topMissingLabel: String
    public var topMissingCount: Int
    public var lastExportAt: Date?
    /// Data changed since the last export (any audit entry after it other than the export itself).
    public var changedSinceExport: Bool

    public init(pendingReview: Int, missing: [FieldMissingStat], lastExportAt: Date?, changedSinceExport: Bool) {
        self.pendingReview = max(0, pendingReview)
        let top = missing.filter { $0.unexplained > 0 }
            .sorted { ($0.unexplained, -$0.fieldNumber) > ($1.unexplained, -$1.fieldNumber) }.first
        topMissingKey = top?.fieldKey
        topMissingLabel = top?.label ?? ""
        topMissingCount = top?.unexplained ?? 0
        self.lastExportAt = lastExportAt
        self.changedSinceExport = changedSinceExport
    }

    /// Whether an item asks for work now (shown with the accent; the others are shown calm).
    public func needsAttention(_ item: Item) -> Bool {
        switch item {
        case .review: pendingReview > 0
        case .missing: topMissingCount > 0
        case .export: pendingReview == 0 && (lastExportAt == nil || changedSinceExport)
        }
    }

    /// Items in the order to show them: the ones that need attention first, then work order.
    public var ordered: [Item] {
        Item.allCases.enumerated().sorted { a, b in
            let x = needsAttention(a.element) ? 0 : 1, y = needsAttention(b.element) ? 0 : 1
            return (x, a.offset) < (y, b.offset)
        }.map(\.element)
    }
}

// MARK: review auto-advance

public enum ReviewNavigator {
    /// After a decision on `current`, the next item still pending: the one after it in `order`, else the first
    /// pending one before it, else nil (the document is done). `pending` is the set still waiting after the decision.
    public static func next(after current: String?, order: [String], pending: Set<String>) -> String? {
        guard let current, let i = order.firstIndex(of: current) else { return order.first { pending.contains($0) } }
        if let n = order[(i + 1)...].first(where: { pending.contains($0) }) { return n }
        return order[..<i].first { pending.contains($0) }
    }

    /// ↓ on the keyboard: the next item in order (pending or not), wrapping to the first.
    public static func step(from current: String?, order: [String]) -> String? {
        guard !order.isEmpty else { return nil }
        guard let current, let i = order.firstIndex(of: current) else { return order[0] }
        return order[(i + 1) % order.count]
    }
}

// MARK: undo window

/// An action that can still be undone for a short time (10 s): a review decision or a confirmed delete.
public struct UndoWindow: Sendable, Hashable {
    public static let seconds: TimeInterval = 10
    public var startedAt: Date
    public var duration: TimeInterval

    public init(startedAt: Date = Date(), duration: TimeInterval = UndoWindow.seconds) {
        self.startedAt = startedAt; self.duration = duration
    }
    public var deadline: Date { startedAt.addingTimeInterval(duration) }
    public func isOpen(at now: Date = Date()) -> Bool { now < deadline && now >= startedAt }
    /// Whole seconds left, for the countdown on the toast (0 when closed).
    public func secondsLeft(at now: Date = Date()) -> Int { isOpen(at: now) ? Int(ceil(deadline.timeIntervalSince(now))) : 0 }
}

// MARK: global search

public struct SearchHit: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable, CaseIterable { case patient, variable, document }
    public var kind: Kind
    /// Patient id, field key or document id.
    public var targetId: String
    public var title: String
    public var subtitle: String
    /// Lower is better: 0 exact, 1 prefix, 2 contains.
    public var rank: Int
    public var id: String { kind.rawValue + ":" + targetId }
}

public enum GlobalSearch {
    /// Case- and width-insensitive key ("ＣＥＡ" == "cea", "S01 0002" matches "S01-0002").
    public static func key(_ s: String) -> String {
        TextNorm.halfWidth(s).lowercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
    }

    static func rank(_ query: String, in candidates: [String]) -> Int? {
        var best: Int?
        for c in candidates where !c.isEmpty {
            let k = key(c)
            let r: Int? = k == query ? 0 : k.hasPrefix(query) ? 1 : k.contains(query) ? 2 : nil
            if let r, r < (best ?? 9) { best = r }
        }
        return best
    }

    /// Patients by research ID, variables by key / label (all languages) / Field ID, documents by file name.
    /// Deprecated variables are found too (marked in the subtitle by the caller). Results: best rank first, then kind
    /// order (patient, variable, document), then title; at most `limit` per kind.
    public static func search(_ query: String, patients: [Patient], fields: [FieldDefinition], documents: [Document],
                              language: String = "zh-Hans", limit: Int = 20) -> [SearchHit] {
        let q = key(query)
        guard !q.isEmpty else { return [] }
        var out: [SearchHit] = []
        var p: [SearchHit] = []
        for x in patients {
            if let r = rank(q, in: [x.studyCode]) { p.append(SearchHit(kind: .patient, targetId: x.id, title: x.studyCode, subtitle: "", rank: r)) }
        }
        var f: [SearchHit] = []
        for x in fields {
            let names = [x.key, x.label, x.labelEn, String(x.fieldNumber)] + Array(x.labels.values)
            if let r = rank(q, in: names) {
                f.append(SearchHit(kind: .variable, targetId: x.key, title: x.label(for: language),
                                   subtitle: "\(x.fieldNumber) · \(x.key)", rank: r))
            }
        }
        var d: [SearchHit] = []
        for x in documents {
            if let r = rank(q, in: [x.fileName, (x.fileName as NSString).deletingPathExtension]) {
                d.append(SearchHit(kind: .document, targetId: x.id, title: x.fileName, subtitle: "", rank: r))
            }
        }
        let sort: (SearchHit, SearchHit) -> Bool = { ($0.rank, $0.title) < ($1.rank, $1.title) }
        out += p.sorted(by: sort).prefix(limit)
        out += f.sorted(by: sort).prefix(limit)
        out += d.sorted(by: sort).prefix(limit)
        return out
    }
}
