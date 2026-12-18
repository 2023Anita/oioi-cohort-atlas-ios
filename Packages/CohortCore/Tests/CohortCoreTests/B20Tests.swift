// b20 (2026-12-18): one gate for every model call (hang-b15), the compact template designer (tdesign), review safety
// (A7 A8 A19). Synthetic data only.

import XCTest
@testable import CohortCore

final class B20GateTests: XCTestCase {
    func testOneCallAtATimeInOrderAndWaitingIsMeasured() async throws {
        let gate = ModelCallGate()
        let a = ModelCallTicket(kind: .design), b = ModelCallTicket(kind: .extraction)
        let wa = try await gate.acquire(a)
        XCTAssertEqual(wa, 0, accuracy: 0.2)
        XCTAssertTrue(gate.designerBusy)
        let t0 = Date()
        let waiter = Task { try await gate.acquire(b, poll: 0.01) }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(gate.current === a, "b waits while a holds the gate")
        let r = gate.release(a)
        XCTAssertFalse(r.reset)
        let wb = try await waiter.value
        XCTAssertGreaterThanOrEqual(wb, 0.25)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 3)
        XCTAssertTrue(gate.current === b)
        XCTAssertFalse(gate.designerBusy)
        gate.release(b)
        XCTAssertFalse(gate.isBusy)
    }

    func testCancelWhileWaitingLeavesTheLine() async throws {
        let gate = ModelCallGate()
        let a = ModelCallTicket(kind: .extraction), b = ModelCallTicket(kind: .extraction)
        _ = try await gate.acquire(a)
        let waiter = Task { () -> Bool in
            do { _ = try await gate.acquire(b, poll: 0.01); return false } catch is CancellationError { return true } catch { return false }
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        b.cancel()
        let cancelled = await waiter.value
        XCTAssertTrue(cancelled)
        gate.release(a)
        XCTAssertFalse(gate.isBusy)
    }

    func testAnEarlyCancelIsRememberedAndResentWhileTheCallRuns() async throws {
        let t = ModelCallTicket(kind: .extraction)
        t.cancel()
        let count = Counter()
        XCTAssertFalse(t.attach { count.add() }, "cancelled before the conversation existed: do not start it")
        let t2 = ModelCallTicket(kind: .extraction)
        XCTAssertTrue(t2.attach { count.add() })
        let pump = t2.keepCancelling(every: 0.05)
        t2.cancel()
        XCTAssertEqual(count.value, 1, "cancel goes to the native call at once")
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertGreaterThanOrEqual(t2.resendCount, 3, "and again while it keeps running")
        t2.finish()
        let after = count.value
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(count.value, after, "no more cancels once the call is back")
        pump.cancel()
    }

    func testResetOnlyForACallThatCameBackLateOrAnError() {
        XCTAssertFalse(ModelCallGate.shouldReset(cancelled: true, stopSeconds: 0.2, error: CancellationError()), "decode stops in 0.1 s: keep the engine")
        XCTAssertFalse(ModelCallGate.shouldReset(cancelled: true, stopSeconds: 12, error: nil), "prefill ran to its end: keep the engine")
        XCTAssertTrue(ModelCallGate.shouldReset(cancelled: true, stopSeconds: 31, error: nil), "came back after 30 s: reset")
        XCTAssertFalse(ModelCallGate.shouldReset(cancelled: false, stopSeconds: nil, error: nil))
        struct RuntimeError: Error {}
        XCTAssertTrue(ModelCallGate.shouldReset(cancelled: false, stopSeconds: nil, error: RuntimeError()), "the runtime threw: reset")
    }

    func testAWaiterGivesUpOnlyBehindACallCancelledLongAgo() async throws {
        let gate = ModelCallGate()
        let a = ModelCallTicket(kind: .extraction), b = ModelCallTicket(kind: .extraction), c = ModelCallTicket(kind: .extraction)
        _ = try await gate.acquire(a)
        // a is still working normally (not cancelled): b keeps waiting past maxWait.
        let waitB = Task { () -> String in
            do { _ = try await gate.acquire(b, maxWait: 0.1, stuckAfter: 0.1, poll: 0.01); return "got" } catch is ModelGateStuckError { return "stuck" } catch { return "other" }
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(gate.current === a)
        a.cancel(now: Date().addingTimeInterval(-1))   // cancelled 1 s ago and still not back
        let rb = await waitB.value
        XCTAssertEqual(rb, "stuck")
        let back = gate.release(a, stuckAfter: 0.1)
        XCTAssertTrue(back.reset, "came back after the stuck limit")
        let wc = try await gate.acquire(c)
        XCTAssertLessThan(wc, 0.2)
        gate.release(c)
    }

    func testWatchdogClockCountsOnlyReadingAndWriting() {
        var c = ModelWatchdogClock(limit: 10, loadLimit: 20, prepareLimit: 3)
        XCTAssertNil(c.tick(.waitingForEngine, dt: 500), "waiting for the previous part never times out")
        XCTAssertNil(c.tick(.waitingForeground, dt: 50))
        XCTAssertNil(c.tick(.loading, dt: 15))
        XCTAssertNil(c.tick(.preparing, dt: 2.5))
        XCTAssertEqual(c.tick(.preparing, dt: 1), .preparing, "准备中 has its own 30 s (here 3 s) limit")
        var d = ModelWatchdogClock(limit: 10)
        XCTAssertNil(d.tick(.prefill, dt: 6))
        XCTAssertEqual(d.tick(.generating, dt: 5), .generating)
        XCTAssertEqual(d.waiting, 0)
        XCTAssertEqual(ModelWatchdog.prepareLimit, 30)
    }

    func testTracesRoundTripInMetricsAndStages() throws {
        var t = ModelCallTrace(kind: .design)
        t.queueSeconds = 3.2; t.createSeconds = 2.1; t.cancelled = true; t.stopSeconds = 0.12; t.cancelResends = 2; t.designerBusy = true
        var m = ModelRunMetrics(); m.addTrace(t)
        var s = ExtractionStages(); s.modelTraces = [t]
        XCTAssertEqual(try JSONDecoder().decode(ModelRunMetrics.self, from: JSONEncoder().encode(m)), m)
        XCTAssertEqual(try JSONDecoder().decode(ExtractionStages.self, from: JSONEncoder().encode(s)), s)
        // Metrics stored before b20 still decode.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(m)) as! [String: Any]
        json["callTraces"] = nil
        XCTAssertNil(try JSONDecoder().decode(ModelRunMetrics.self, from: JSONSerialization.data(withJSONObject: json)).callTraces)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}

final class B20DesignerTests: XCTestCase {
    let copd = TemplateDesignRequest(description: "呼吸科慢阻肺急性加重住院患者，研究无创通气失败的危险因素", studyType: .retrospectiveCohort,
                                     outcomes: "无创通气失败（改气管插管或死亡）")

    func testRespiratoryStudiesStartFromTheRespiratoryBase() {
        let b = TemplateBase.pickB20(copd)
        XCTAssertEqual(b.id, "respiratory")
        let keys = Set(b.fields.map(\.key))
        for k in ["age_years", "sex", "smoking_status", "paco2_admission", "fev1_pct_pred", "gold_grade", "niv_use", "intubation"] {
            XCTAssertTrue(keys.contains(k), k)
        }
        XCTAssertEqual(Set(b.fields.map(\.key)).count, b.fields.count, "unique keys")
        let cap = TemplateBase.pickB20(TemplateDesignRequest(description: "社区获得性肺炎 CURB-65 与 30 天死亡"))
        XCTAssertTrue(cap.fields.contains { $0.key == "curb65" })
        XCTAssertFalse(cap.fields.contains { $0.key == "fev1_pct_pred" }, "no COPD block for pneumonia")
        XCTAssertEqual(TemplateBase.pickB20(TemplateDesignRequest(description: "Lung capacity after cardiac surgery")).id,
                       TemplateLibrary.periopId, "surgery wins; 'capacity' is not CAP")
        XCTAssertEqual(TemplateBase.pickB20(TemplateDesignRequest(description: "甲状腺结节良恶性")).id, "common", "a thyroid nodule is not a lung nodule")
        XCTAssertEqual(TemplateBase.pickB20(TemplateDesignRequest(description: "胸腔积液 Wang 评分")).id, TemplateLibrary.pleuralId)
        XCTAssertEqual(TemplateBase.pickB20(TemplateDesignRequest(description: "Asthma control and ICS adherence")).id, "respiratory")
    }

    func testCompactPromptAndSchema() throws {
        let base = TemplateBase.pickB20(copd).fields
        let p = TemplateDesignPrompt.designCompact(copd, base: base)
        XCTAssertTrue(p.system.contains("ONE line"))
        XCTAssertTrue(p.system.contains("never add a key or label that is already included"))
        XCTAssertTrue(TemplateDesignPrompt.compactDesignSchemaJSON.contains(#""enum":["a"]"#))
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(TemplateDesignPrompt.compactDesignSchemaJSON.utf8)))
        XCTAssertTrue(TemplateDesignPrompt.reviseCompact(fields: base, instruction: "x").system.contains(#""r" remove"#))
        XCTAssertTrue(p.user.contains(TemplateDesignPrompt.baseMarker))
        XCTAssertTrue(p.user.contains("fev1_pct_pred | FEV1 占预计值%"))
        let schema = TemplateDesignPrompt.compactSchemaJSON
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(schema.utf8)))
        // Properties in writing order (o before k before d).
        let o = schema.range(of: "\"o\":")!.lowerBound, k = schema.range(of: "\"k\":")!.lowerBound, d = schema.range(of: "\"d\":")!.lowerBound
        XCTAssertTrue(o < k && k < d)
        XCTAssertFalse(TemplateDesignPrompt.compactSchema.isEmpty)
    }

    static let answer = #"{"c":[{"o":"a","k":"niv_failure","l":"无创通气失败","e":"NIV failure","g":"结局","t":"b","q":1,"d":"改插管或死亡"},{"o":"a","k":"sex","l":"性别","e":"Sex","g":"基本信息","t":"c","x":"1=男;2=女"},{"o":"a","k":"gender","l":"性别","e":"Gender","g":"基本信息","t":"c","x":"1=男;2=女"},{"o":"m","k":"paco2_admission","hi":200},{"o":"r","k":"last_followup_date"},{"o":"a","k":"rr_admission","l":"入院呼吸频率","e":"Respiratory rate","g":"检查","t":"i","u":"/min","lo":5,"hi":60},{"o":"a","k":"niv_failure","l":"NIV 失败","t":"b"}]}"#

    func testCompactAnswerDropsBaseDuplicatesAndApplies() throws {
        let base = TemplateBase.pickB20(copd).fields
        let r = try TemplateBase.draftB20(base: base, answer: Self.answer)
        XCTAssertTrue(r.complete)
        let keys = r.fields.map(\.key)
        XCTAssertTrue(keys.contains("niv_failure"))
        XCTAssertTrue(keys.contains("rr_admission"))
        XCTAssertFalse(keys.contains("gender"), "same label as the base's 性别: dropped")
        XCTAssertFalse(keys.contains("last_followup_date"), "removed")
        XCTAssertEqual(keys.filter { $0 == "sex" }.count, 1)
        XCTAssertEqual(keys.filter { $0 == "niv_failure" }.count, 1, "the same key twice: the second is dropped")
        XCTAssertEqual(Set(keys).count, keys.count)
        XCTAssertEqual(r.fields.first { $0.key == "paco2_admission" }?.maxValue, 200, "modify keeps the rest")
        XCTAssertEqual(r.fields.first { $0.key == "paco2_admission" }?.unit, "mmHg")
        let rr = try XCTUnwrap(r.fields.first { $0.key == "rr_admission" })
        XCTAssertEqual(rr.type, .integer); XCTAssertEqual(rr.unit, "/min"); XCTAssertEqual(rr.minValue, 5)
        XCTAssertEqual(r.fields.first { $0.key == "niv_failure" }?.requirement, .required)
        XCTAssertEqual(r.fields.first { $0.key == "niv_failure" }?.type, .boolean)
        XCTAssertEqual(r.repairs.filter { $0.kind == .baseDuplicateDropped }.count, 3, "sex, gender, second niv_failure")
        XCTAssertEqual(r.fields.map(\.fieldNumber), Array(TemplateDraftParser.firstFieldNumber..<(TemplateDraftParser.firstFieldNumber + r.fields.count)))
    }

    func testACutOffAnswerKeepsItsCompleteItems() throws {
        let base = TemplateBase.pickB20(copd).fields
        let cut = String(Self.answer.prefix(Self.answer.range(of: "\"rr_admission\"")!.lowerBound.utf16Offset(in: Self.answer) + 30))
        XCTAssertEqual(CompactChanges.countListed(cut), 5)
        let r = try TemplateBase.draftB20(base: base, answer: cut)
        XCTAssertFalse(r.complete)
        XCTAssertTrue(r.repairs.contains { $0.kind == .answerCutOff })
        XCTAssertTrue(r.fields.contains { $0.key == "niv_failure" })
        XCTAssertFalse(r.fields.contains { $0.key == "rr_admission" }, "the half-written item is not taken")
        // Nothing complete yet: the base as it is.
        XCTAssertEqual(try TemplateBase.draftB20(base: base, answer: #"{"c":[{"o":"a","k":"x"#).fields.count, base.count)
        XCTAssertEqual(CompactChanges.countListed(#"{"c":[{"o":"a","k":"a1","l":"甲{\"}"},{"o""#), 1, "braces and quotes inside strings")
        XCTAssertThrowsError(try TemplateBase.draftB20(base: base, answer: "sorry, no JSON"))
    }

    func testIteration5PromptHintsAndSchemaLimits() throws {
        let base = TemplateBase.pickB20(copd).fields
        let p = TemplateDesignPrompt.designCompact(copd, base: base)
        XCTAssertTrue(p.system.contains("Example item:"))
        XCTAssertTrue(p.system.contains("List 8 to 12 items"))
        XCTAssertTrue(p.user.contains("Often needed in such studies"))
        XCTAssertTrue(p.user.contains("NIV failure"))
        let schema = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(TemplateDesignPrompt.compactDesignSchemaJSON.utf8)) as? [String: Any])
        let c = try XCTUnwrap((schema["properties"] as? [String: Any])?["c"] as? [String: Any])
        XCTAssertEqual(c["maxItems"] as? Int, 12)
        // A hint the base already covers is not repeated.
        var withRR = base
        withRR.append(FieldDefinition(projectId: "", key: "rr_admission", fieldNumber: 9999, group: "检查", label: "入院呼吸频率", type: .integer))
        XCTAssertFalse(TemplateBase.candidateHints(copd, base: withRR).contains("respiratory rate"))
        XCTAssertTrue(TemplateBase.candidateHints(copd, base: base).contains("respiratory rate"))
        // A non-respiratory study gets the generic hints only.
        let dm = TemplateDesignRequest(description: "2 型糖尿病患者 SGLT2 抑制剂与急性肾损伤")
        XCTAssertTrue(TemplateBase.candidateHints(dm, base: TemplateBase.common).contains("key labs"))
        // The respiratory (non-COPD-NIV) and pneumonia hints.
        let cap = TemplateDesignRequest(description: "社区获得性肺炎 30 天死亡")
        XCTAssertTrue(TemplateBase.candidateHints(cap, base: TemplateBase.pickB20(cap).fields).contains("PSI class"))
    }

    func testALoopingAnswerIsStoppedAndKeepsWhatCameBefore() throws {
        let base = TemplateBase.pickB20(copd).fields
        let loop = #"{"c":[{"o":"a","k":"rr_admission","l":"入院呼吸频率"},{"o":"a","k":"hr_admission","l":"入院心率"},{"o":"a","k":"rr_admission_2","l":"入院呼吸频率"},{"o":"a","k":"x1","l":"甲"}"#
        XCTAssertEqual(CompactChanges.loopCut(loop, included: base), 2, "the label repeats at item 3")
        XCTAssertTrue(CompactChanges.isLooping(loop))
        let kept = CompactChanges.firstItems(loop, 2)
        let r = try TemplateBase.draftB20(base: base, answer: kept)
        XCTAssertTrue(r.complete)
        XCTAssertTrue(r.fields.contains { $0.key == "hr_admission" })
        XCTAssertFalse(r.fields.contains { $0.key == "rr_admission_2" })
        let sameKey = #"{"c":[{"o":"a","k":"a1","l":"甲"},{"o":"a","k":"a1","l":"乙"}]}"#
        XCTAssertEqual(CompactChanges.loopCut(sameKey), 1)
        // Re-listing included variables: three in a row is a loop, one is just dropped later.
        let rebase = #"{"c":[{"o":"a","k":"sex","l":"性别"},{"o":"a","k":"q1","l":"丙"},{"o":"a","k":"age_years","l":"年龄"},{"o":"a","k":"los_days","l":"住院天数"}]}"#
        XCTAssertEqual(CompactChanges.loopCut(rebase, included: base), 3)
        XCTAssertNil(CompactChanges.loopCut(#"{"c":[{"o":"a","k":"sex","l":"性别"},{"o":"a","k":"q1","l":"丙"}]}"#, included: base))
        XCTAssertNil(CompactChanges.loopCut(#"{"c":[{"o":"a","k":"k1","l":"甲"},{"o":"m","k":"sex","hi":2},{"o":"r","k":"age_years"},{"o":"r","k":"los_days"}]}"#, included: base),
                     "modify / remove never count")
    }

    func testLongFormAnswersStillWork() throws {
        let base = TemplateBase.common
        let long = #"{"changes":[{"op":"add","key":"egfr","field":{"key":"egfr","label":"EGFR 突变","group":"病理与分子","type":"categorical","options":[{"code":"1","label":"阳性"},{"code":"0","label":"阴性"}]},"reason":"x"},{"op":"add","key":"age_years","field":{"key":"age_years","label":"年龄","group":"基本信息","type":"integer"}}]}"#
        let r = try TemplateBase.draftB20(base: base, answer: long)
        XCTAssertTrue(r.fields.contains { $0.key == "egfr" })
        XCTAssertEqual(r.fields.filter { $0.key == "age_years" }.count, 1)
        // The scripted stand-in answers the compact prompts too.
        let p = TemplateDesignPrompt.designCompact(TemplateDesignRequest(description: "非小细胞肺癌 EGFR 靶向治疗"), base: base)
        let scripted = ScriptedTemplateModel().respond(system: p.system, user: p.user)
        XCTAssertGreaterThan(try TemplateBase.draftB20(base: base, answer: scripted).fields.count, base.count)
        let rv = TemplateDesignPrompt.reviseCompact(fields: base, instruction: "加一个 PD-L1 TPS")
        XCTAssertNoThrow(try TemplateDraftParser.parseChanges(ScriptedTemplateModel().respond(system: rv.system, user: rv.user), current: base,
                                                               dropBaseDuplicates: false))
    }

    func testEstimateComesFromTheAnswerLengthAndTheDesignersOwnSpeed() {
        var s = DesignSpeed()
        XCTAssertFalse(s.isMeasured)
        let first = s.estimate(promptCharacters: 1_600)
        // ≈ 1200 prompt tokens / 60 + 552 answer tokens / 8 ≈ 20 + 69 s: never "约 1 秒".
        XCTAssertGreaterThan(first, 60)
        XCTAssertLessThan(first, 180)
        s.record(decodeTPS: 20, prefillTPS: 600)
        XCTAssertTrue(s.isMeasured)
        let measured = s.estimate(promptCharacters: 1_600)
        XCTAssertEqual(measured, 1_200.0 / 600 + DesignSpeed.expectedAnswerTokens() / 20, accuracy: 0.5)
        XCTAssertLessThan(s.remaining(listed: 10), s.remaining(listed: 2))
        XCTAssertEqual(s.remaining(listed: 100), 0)
        XCTAssertLessThanOrEqual(DesignSpeed.expectedAnswerTokens(), Double(TemplateDesignPrompt.compactAnswerCap))
    }
}

final class B20ReviewTests: XCTestCase {
    func testUnitIsShownOnce() {
        XCTAssertEqual(ReviewUnitText.join("36.8℃", unit: "℃"), "36.8 ℃")
        XCTAssertEqual(ReviewUnitText.join("36.8°C", unit: "℃"), "36.8 ℃")
        XCTAssertEqual(ReviewUnitText.join("36.8", unit: "°C"), "36.8 °C")
        XCTAssertEqual(ReviewUnitText.join("7.7", unit: ""), "7.7")
        let o = ClinicalObservation(patientId: "p", itemId: 910001, valueRaw: "36.8℃", value: 36.8, unit: "℃")
        XCTAssertEqual(o.valueWithoutUnit, "36.8")
        XCTAssertEqual(o.shownWithUnit, "36.8 ℃")
    }

    func testAnotherReadingOnThePageKeepsAValueOutOfTheBatch() {
        let f = FieldDefinition(projectId: "p", key: "temp_admission", fieldNumber: 1001, group: "体征", label: "入院体温", type: .number, unit: "℃")
        let box = SourceBox(x: 0.1, y: 0.1, width: 0.1, height: 0.02)
        let t1 = ClinicalObservation(patientId: "p1", itemId: 910001, valueRaw: "36.8℃", value: 36.8, unit: "℃", sourceDocumentId: "d", sourcePage: 1,
                                     sourceBox: box, method: .rule, confidence: 0.95)
        var t2 = ClinicalObservation(patientId: "p1", itemId: 910001, valueRaw: "38.2℃", value: 38.2, unit: "℃", sourceDocumentId: "d", sourcePage: 1,
                                     sourceBox: box, method: .model, confidence: 0.6)
        let v = FieldValue(projectId: "p", patientId: "p1", fieldKey: f.key, value: "36.8", origin: .extracted, sourceFactId: t1.id, sourceDocumentId: "d",
                           confidence: 0.95, reviewStatus: .pending, updatedBy: RuleFieldFiller.version)
        let item = WorkItem(id: "value:" + v.id, bucket: .review, subject: .value(v.id), patientId: "p1", fieldKey: f.key, documentId: "d", confidence: 0.95)
        let alone = ReviewContext(fields: [f], values: [v], labs: [], observations: [t1], events: [], dictionary: .builtIn)
        XCTAssertTrue(ReviewBatch.candidates(item, in: alone).isEmpty)
        t2.reviewStatus = .rejected
        let both = ReviewContext(fields: [f], values: [v], labs: [], observations: [t1, t2], events: [], dictionary: .builtIn)
        let c = ReviewBatch.candidates(item, in: both)
        XCTAssertEqual(c.count, 2)
        XCTAssertEqual(c.first { $0.isOwn }?.value, "36.8")
        XCTAssertEqual(c.first { !$0.isOwn }?.value, "38.2")
        XCTAssertTrue(c.first { !$0.isOwn }?.excluded == true, "an excluded reading is still listed")
        XCTAssertFalse(ReviewBatch.isEligible(item, in: both, threshold: 0.8), "two readings on the page → one by one")
        let e = ReviewEvidence.of(item, in: both)
        XCTAssertEqual(e?.fromFact?.value, "36.8", "the number once, the unit separately")
        XCTAssertEqual(e?.fromObservation, true)
    }

    func testDuplicateResultsNameTheItemAndTheirSources() {
        let issue = QCIssue(kind: .duplicateConflict, severity: .error, patientId: "p", factId: "l1",
                            detail: "values=32.4/23.4;item=血红蛋白;unit=g/L;src=2026-11-03/2026-11-04")
        let m = QCExplain.message(issue)
        XCTAssertEqual(m.key, "qc.msg.duplicateItem")
        XCTAssertEqual(m.args, ["血红蛋白", "32.4 / 23.4", "g/L", "2026-11-03 / 2026-11-04"])
        XCTAssertEqual(QCExplain.message(QCIssue(kind: .duplicateConflict, severity: .error, patientId: "p", factId: "l", detail: "values=1/2")).key,
                       "qc.msg.duplicate", "older detail still reads")
    }

    func testBadgeLeavesGapsOut() {
        var q = WorkQueue()
        q.review = [WorkItem(id: "a", bucket: .review, subject: .value("a"))]
        q.missing = (0..<103).map { WorkItem(id: "g\($0)", bucket: .missing, subject: .gap(patientId: "p", fieldKey: "k\($0)")) }
        XCTAssertEqual(q.badgeCount, 1)
        XCTAssertEqual(q.total, 104)
        XCTAssertEqual(WorkQueue.badgeText(111), "99+")
        XCTAssertEqual(WorkQueue.badgeText(9), "9")
    }
}

/// Writes the b19 and b20 designer prompts of the 呼吸科 example for the Linux replay with the real model
/// (work/b20/design_replay.py). Skipped unless B20_DUMP_DESIGN names an output file.
final class B20DesignDumpTests: XCTestCase {
    func testDumpDesignerPrompts() throws {
        guard let path = ProcessInfo.processInfo.environment["B20_DUMP_DESIGN"], !path.isEmpty else { throw XCTSkip("B20_DUMP_DESIGN not set") }
        let r = TemplateDesignRequest(description: "呼吸科慢阻肺急性加重住院患者，研究无创通气失败的危险因素", studyType: .retrospectiveCohort,
                                      outcomes: "无创通气失败（改气管插管或死亡）")
        let oldBase = TemplateBase.pick(r)
        let old = TemplateDesignPrompt.designChanges(r, base: oldBase.fields)
        let newBase = TemplateBase.pickB20(r)
        let new = TemplateDesignPrompt.designCompact(r, base: newBase.fields)
        let out: [String: Any] = [
            "old": ["system": old.system, "user": old.user, "schema": TemplateDesignPrompt.json(TemplateDesignPrompt.revisionSchema),
                    "maxTokens": TemplateDesignPrompt.answerTokenCap, "base": oldBase.id, "baseKeys": oldBase.fields.map(\.key)],
            "new": ["system": new.system, "user": new.user, "schema": TemplateDesignPrompt.compactDesignSchemaJSON,
                    "maxTokens": TemplateDesignPrompt.compactAnswerCap, "base": newBase.id, "baseKeys": newBase.fields.map(\.key)],
        ]
        var all = out
        // Two more studies for the replay: a pneumonia study (respiratory base, other hints) and a non-respiratory one.
        for (id, req) in [("pneu", TemplateDesignRequest(description: "社区获得性肺炎住院患者，研究 30 天死亡的危险因素", studyType: .retrospectiveCohort,
                                                       outcomes: "30 天全因死亡")),
                          ("gen", TemplateDesignRequest(description: "2 型糖尿病患者，研究 SGLT2 抑制剂与急性肾损伤的关系", studyType: .retrospectiveCohort,
                                                      outcomes: "住院期间急性肾损伤（KDIGO）"))] {
            let b = TemplateBase.pickB20(req)
            let pr = TemplateDesignPrompt.designCompact(req, base: b.fields)
            all[id] = ["system": pr.system, "user": pr.user, "schema": TemplateDesignPrompt.compactDesignSchemaJSON,
                       "maxTokens": TemplateDesignPrompt.compactAnswerCap, "base": b.id, "baseKeys": b.fields.map(\.key)]
        }
        try JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted]).write(to: URL(fileURLWithPath: path))
    }
}
