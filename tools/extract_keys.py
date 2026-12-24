#!/usr/bin/env python3
"""Every localisation key the app uses: literal L("…") / LF("…") calls in Swift, plus the families built at
runtime from enum raw values (listed in DYNAMIC, generated from the CohortCore enums below)."""
import os, re

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "CohortAtlas")
# b31: LFA("…", [args]) too (paywall.trial.terms / licence.status.department* were missing from the catalog).
PAT = re.compile(r'\b(?:LFA|LF|L)\(\s*"([a-zA-Z0-9_.]+)"')
# b20: L(cond ? "a" : "b") — both keys (a key inside a ternary was dropped from the catalog twice: fix.saveNext in
# b19, review.fromFact in b20).
TERN = re.compile(r'\bLF?\(\s*[A-Za-z0-9_.!]+\s*\?\s*"([a-zA-Z0-9_.]+)"\s*:\s*"([a-zA-Z0-9_.]+)"')

ENUMS = {
    "group": ["collect", "organize", "analyze", "publish"],
    "identity.basis": ["nationalId", "medicalRecordNumber", "admissionNumber", "nameSexBirth", "sameSourceFile"],
    "search.kind": ["patient", "variable", "document"],
    "checklist.step": ["project", "patient", "document", "extraction", "review", "export"],
    "tip": ["today", "inbox", "overview", "patients", "fields", "missing", "documents", "review", "qc", "cohort", "versions", "export", "evaluation", "sharing"],
    "help": ["today", "inbox", "overview", "patients", "fields", "missing", "documents", "review", "qc", "cohort", "versions", "export", "evaluation", "sharing"],
    "section": ["today", "inbox", "overview", "patients", "fields", "missing", "documents", "review", "qc", "cohort", "versions", "export", "evaluation", "sharing"],
    "missing": ["ND", "NR", "NA", "UV"],
    "work.bucket": ["review", "missing", "conflict"],
    "focus.from": ["inbox", "qc", "missing", "resume"],
    "fix.suggestion": ["ai", "extracted"],
    "sex": ["male", "female", "other", "unknown"],
    "origin": ["imported", "manual", "extracted", "derived"],
    "collection": ["imported", "manual", "extracted", "derived"],
    "fieldType": ["integer", "number", "text", "categorical", "date", "datetime", "boolean"],
    "requirement": ["required", "conditional", "recommended", "optional"],
    "selection": ["nearest", "first", "last", "max", "min", "mean", "all"],
    "censored": ["keep", "limit", "halfLimit"],
    "event": ["diagnosis", "medication", "procedure", "pathology", "followUp", "allergy"],
    "docKind": ["labReport", "admissionNote", "progressNote", "dischargeSummary", "operativeNote", "pathologyReport", "imagingReport", "other", "inpatientRecord"],
    "archive.skip": ["macMetadata", "hidden", "unsupportedType", "tooLarge", "unsafePath", "nestedTooDeep", "encrypted", "compressionBomb", "unreadable", "empty", "duplicate", "inProject"],
    "split.doubt": ["headerlessPageAtCut", "admissionNumberOnly", "singlePageSegment", "differentPerson", "outOfOrder"],
    "studyType": ["retrospectiveCohort", "prospectiveCohort", "caseControl", "crossSectional", "randomizedTrial", "registry"],
    "specimen": ["serum", "plasma", "wholeBlood", "pleuralFluid", "ascites", "csf", "urine", "tissue", "bodyTemperature", "other", "unknown"],
    "identifier": ["name", "nationalId", "phone", "medicalRecordNumber", "address", "other"],
    "qc.severity": ["error", "warning", "info"],
    "qc.kind": ["outOfRange", "implausibleLab", "notInCodingTable", "wrongType", "logic", "temporal", "duplicateConflict", "unreviewedLowConfidence", "unitNotConvertible", "outsideStay", "stayConflict", "stayTiming", "outcomeConsistency"],
    "audit": ["create", "update", "delete", "verify", "reject", "importData", "extract", "derive", "freeze", "export"],
    "shape": ["widePerPatient", "widePerInstance", "long", "widePerEncounter", "widePerStay"],
    "careUnit": ["ward", "icu", "ed", "or", "other"],
    "encounterKind": ["inpatient", "outpatient", "emergency", "other"],
    "stayMeasure": ["icuAdmitted", "icuStayCount", "icuLengthOfStayDays", "firstICULengthOfStayDays", "hospitalLengthOfStayDays", "inHospitalDeath", "dischargeAgainstAdvice"],
    "precision": ["minute", "hour", "day", "month", "unknown"],
    "valueKind": ["numeric", "censored", "titer", "semiQuantitative", "qualitative", "text"],
    "timeBasis": ["sample", "report", "observation", "event", "stay", "none"],
    "windowUnit": ["day", "hour"],
    "disposition": ["home", "transferHospital", "communityFacility", "againstAdvice", "died", "other", "unknown"],
    "admitSource": ["outpatient", "emergency", "transferIn", "other", "unknown"],
    "admitType": ["elective", "emergency", "unknown"],
    "deathSource": ["hospitalRecord", "followUpCall", "registry", "other", "unknown"],
    "reviewerRole": ["reviewer", "adjudicator", "dataManager", "other"],
    "transferImport.role": ["recordId", "department", "inAt", "outAt", "serviceDepartment", "careUnit", "admissionSeq", "admitAt", "dischargeAt"],
    "format": ["csv", "xlsx", "redcap"],
    "missingStyle": ["code", "numeric", "blank"],
    "review.status": ["pending", "accepted", "edited", "rejected"],
    "project.template": ["empty", "wang", "supplement"],
    "eval.outcome": ["exact", "corrected", "missed", "added"],
    "dateShift": ["applyOnImport", "alreadyShifted"],
    "qc.fact": ["lab", "event", "document", "observation"],
    "model.error": ["memory", "entitlement", "modelFile", "runtime", "terminatedDuringLoad", "other"],
    "synonymKind": ["labItem", "unit", "drug"],
    "synonymSource": ["builtIn", "user", "learned"],
    "field.history": ["created", "edited", "deprecated", "restored", "imported", "baseline"],
    "space.role": ["owner", "editor", "viewer"],
    "nearby.phase": ["found", "handshake", "sending", "importing", "done", "error", "lost"],
    "sync.log": ["export", "import", "nearby", "invite", "join", "create", "member", "resolve"],
    "sync.entity": ["project", "projectSettings", "reviewer", "patient", "encounter", "transfer", "document", "specimen", "fieldDefinition",
                    "fieldRevision", "derivationRule", "fieldValue", "labResult", "clinicalEvent", "observation", "cohortQuery", "auditEntry"],
    "cohort.op": ["present", "missing", "equals", "notEquals", "less", "lessOrEqual", "greater", "greaterOrEqual", "between", "inCodes", "notInCodes", "contains"],
    "chrono.filter": ["all", "labs", "events", "observations", "documents", "abnormal"],
    "center.mismatch": ["missingInRemote", "extraInRemote", "fieldIdKeyDiffer", "keyFieldIdDiffer", "typeDiffers", "unitDiffers", "codesDiffer",
                        "definitionChanged", "outOfRange", "unknownCode"],
    "field.change": ["key", "labels", "type", "unit", "codes", "range", "definition", "hint", "requirement", "group", "source", "instances", "status"],
    # b30: InviteActivationError.key (CohortCore InviteGate.swift) → invite.error.<case>.
    "invite.error": ["network", "format", "invalid", "used", "expired", "revoked", "rateLimited", "server"],
    # b31: PaywallView reasonText → paywall.reason.<LicenceAction> (the ones with a sentence).
    "paywall.reason": ["addRecords", "extract", "newProject", "welcome"],
}
DYNAMIC = [f"{p}.{v}" for p, vs in ENUMS.items() for v in vs]
DYNAMIC += [f"shape.{s}.help" for s in ENUMS["shape"]]
DYNAMIC += [f"project.template.{t}.footer" for t in ENUMS["project.template"]]
DYNAMIC += [f"dateShift.{t}.footer" for t in ENUMS["dateShift"]]
# QC sentences (CohortCore QCExplain.keys), read at run time with L() or LFA().
QC_MSG = ["aboveMax", "belowMin", "labAboveMax", "labBelowMin", "notNumber", "notDate", "notInCoding", "lowConfidence", "logicPresent",
          "logicPresentAny", "logicAbsent", "logicAbsentAny", "temporal", "sampledAfterReport", "duplicate", "duplicateItem", "unit", "outsideAdmission",
          "outsideStayGap", "stayConflict", "outBeforeIn", "otherPatient", "inBeforeAdmit", "outAfterDischarge", "overlap",
          "deathBeforeAdmission", "deathAfterDischarge", "diedWithoutTime", "patientDeathMissing", "admissionAfterDeath",
          "deathBeforeDischarge", "aliveAfterDeath", "other"]
DYNAMIC += [f"qc.msg.{m}" for m in QC_MSG]


def collect():
    keys = set(DYNAMIC)
    for d, _, files in os.walk(SRC):
        for f in files:
            if f.endswith(".swift"):
                src = open(os.path.join(d, f), encoding="utf-8").read()
                keys |= set(PAT.findall(src))
                for a, b in TERN.findall(src): keys |= {a, b}
    return keys


if __name__ == "__main__":
    ks = sorted(collect())
    print(len(ks))
    for k in ks:
        print(k)
