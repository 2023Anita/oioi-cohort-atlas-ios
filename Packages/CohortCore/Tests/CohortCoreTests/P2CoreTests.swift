// P2 core (b6): space crypto, invites, roster rules, merge decisions, nearby handshake over a mocked channel,
// second-centre analysis tables.

import XCTest
@testable import CohortCore

final class P2CoreTests: XCTestCase {
    let owner = DeviceIdentity(deviceId: "dev-owner")
    let bob = DeviceIdentity(deviceId: "dev-bob")

    func genesis() throws -> SpaceGenesis {
        try SpaceGenesis.make(spaceId: "space-1", projectId: "proj-1", projectName: "合成项目", hospital: "合成医院", department: "麻醉科", owner: owner)
    }

    func invite(_ g: SpaceGenesis, role: SpaceRole = .editor, expires: Date = Date().addingTimeInterval(86_400), key: Data) throws -> InvitePayload {
        var t = InviteToken(inviteId: "inv-1", spaceId: g.spaceId, role: role, expiresAt: Date(timeIntervalSince1970: expires.timeIntervalSince1970.rounded(.down)),
                            maxUses: 2, createdAt: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) - 10), signature: Data())
        t.signature = try owner.sign(t.signedBytes)
        return InvitePayload(version: 1, genesis: g, token: t, keyEpoch: 0, spaceKey: key)
    }

    // MARK: crypto

    func testSealOpenRoundTripAndTamperDetection() throws {
        let key = SyncCrypto.randomKey()
        let aad = Data("header".utf8)
        let sealed = try SyncCrypto.seal(Data("病历事实".utf8), spaceKey: key, purpose: "p", aad: aad)
        XCTAssertEqual(String(decoding: try SyncCrypto.open(sealed, spaceKey: key, purpose: "p", aad: aad), as: UTF8.self), "病历事实")
        var bad = sealed; bad[bad.count / 2] ^= 0x01
        XCTAssertThrowsError(try SyncCrypto.open(bad, spaceKey: key, purpose: "p", aad: aad))
        XCTAssertThrowsError(try SyncCrypto.open(sealed, spaceKey: key, purpose: "p", aad: Data("other".utf8)), "header is bound")
        XCTAssertThrowsError(try SyncCrypto.open(sealed, spaceKey: SyncCrypto.randomKey(), purpose: "p", aad: aad), "wrong key")
        let sig = try owner.sign(Data("m".utf8))
        XCTAssertTrue(SyncCrypto.verify(sig, message: Data("m".utf8), publicKey: owner.signingPublicKey))
        XCTAssertFalse(SyncCrypto.verify(sig, message: Data("n".utf8), publicKey: owner.signingPublicKey))
        XCTAssertFalse(SyncCrypto.verify(sig, message: Data("m".utf8), publicKey: bob.signingPublicKey))
        let w = try SyncCrypto.wrap(key, toAgreementKey: bob.agreementPublicKey, context: "c")
        XCTAssertEqual(try SyncCrypto.unwrap(w, agreementKey: bob.agreementKey, context: "c"), key)
        XCTAssertThrowsError(try SyncCrypto.unwrap(w, agreementKey: owner.agreementKey, context: "c"))
    }

    func testPackageSealParseOpenAndSignature() throws {
        let g = try genesis()
        let me = try MemberRecord(spaceId: g.spaceId, deviceId: owner.deviceId, displayName: "主任", role: .owner, signingKey: owner.signingPublicKey,
                                  agreementKey: owner.agreementPublicKey, joinedAt: g.createdAt, invite: nil, revokedAt: nil, revision: 1,
                                  signerDeviceId: owner.deviceId, signature: Data()).signedByOwner(owner)
        let key = SyncCrypto.randomKey()
        let rec = SyncRecord(entity: "patient", key: "p1", projectId: "proj-1", payload: Data("{}".utf8), hash: SyncCrypto.sha256Hex(Data("{}".utf8)),
                             version: 1, ancestors: [], authorDeviceId: owner.deviceId, createdByDeviceId: owner.deviceId, modifiedAt: Date(timeIntervalSince1970: 1_800_000_000), deleted: false)
        let header = SyncPackageHeader(format: SyncPackageHeader.formatName, version: 1, packageId: "pk1", spaceId: g.spaceId, keyEpoch: 0,
                                       authorDeviceId: owner.deviceId, author: me, epochs: [], createdAt: Date(), recordCount: 1, fileCount: 1,
                                       recipientDeviceId: "")
        let pdf = Data("%PDF-1.4 synthetic".utf8)
        let p = try SealedPackage.seal(SyncPayload(members: [me], records: [rec], files: [SyncFile(sha256: SyncCrypto.sha256Hex(pdf), data: pdf)], throughSeq: 3),
                                       header: header, spaceKey: key, author: owner)
        let parsed = try SealedPackage.parse(p.data)
        XCTAssertTrue(parsed.signatureValid(publicKey: owner.signingPublicKey))
        XCTAssertFalse(parsed.signatureValid(publicKey: bob.signingPublicKey))
        let body = try parsed.open(spaceKey: key)
        XCTAssertEqual(body.records, [rec]); XCTAssertEqual(body.files.first?.data, pdf); XCTAssertEqual(body.throughSeq, 3)
        // Plaintext never appears in the package bytes.
        XCTAssertNil(p.data.range(of: Data("synthetic".utf8)))
        var bad = p.data; bad[bad.count - 5] ^= 0xFF
        let tampered = try SealedPackage.parse(bad)
        XCTAssertFalse(tampered.signatureValid(publicKey: owner.signingPublicKey))
        XCTAssertThrowsError(try tampered.open(spaceKey: key))
        XCTAssertThrowsError(try SealedPackage.parse(Data("not a package".utf8)))
    }

    // MARK: invites and roster

    func testInviteCodeRoundTripExpiryAndForgery() throws {
        let g = try genesis()
        let key = SyncCrypto.randomKey()
        let inv = try invite(g, key: key)
        let back = try InvitePayload.decode(inv.code)
        XCTAssertEqual(back.token.role, .editor); XCTAssertEqual(back.spaceKey, key); XCTAssertEqual(back.genesis.department, "麻醉科")
        XCTAssertThrowsError(try InvitePayload.decode(inv.code, now: Date().addingTimeInterval(2 * 86_400))) { XCTAssertEqual($0 as? SyncCryptoError, .inviteExpired) }
        // A role upgraded by hand breaks the owner's signature.
        var forged = inv; forged.token.role = .owner
        XCTAssertThrowsError(try InvitePayload.decode(forged.code)) { XCTAssertEqual($0 as? SyncCryptoError, .badInvite) }
        // A token signed by someone else.
        var other = inv; other.token.signature = try bob.sign(other.token.signedBytes)
        XCTAssertThrowsError(try InvitePayload.decode(other.code))
        XCTAssertThrowsError(try InvitePayload.decode("OIOICA1.garbage"))
        XCTAssertNoThrow(try InvitePayload.decode(" " + inv.code + "\n"), "whitespace from copy / paste is ignored")
    }

    func testRosterAcceptsSelfJoinWithInviteRejectsForgedRoles() throws {
        let g = try genesis()
        let inv = try invite(g, role: .viewer, key: SyncCrypto.randomKey())
        let joined = try MemberRecord.selfJoin(spaceId: g.spaceId, me: bob, name: "Bob", invite: inv.token)
        XCTAssertTrue(joined.isValid(genesis: g))
        var upgraded = joined; upgraded.role = .editor; upgraded.signature = try bob.sign(upgraded.signedBytes)
        XCTAssertFalse(upgraded.isValid(genesis: g), "role must equal the invite's role")
        var late = joined; late.joinedAt = inv.token.expiresAt.addingTimeInterval(60); late.signature = try bob.sign(late.signedBytes)
        XCTAssertFalse(late.isValid(genesis: g), "joined after the invite expired")
        let roster = Roster.merge([], [joined, upgraded], genesis: g)
        XCTAssertEqual(roster.count, 1); XCTAssertEqual(roster.first?.role, .viewer)
        // Owner promotes, then removes; a later self-join cannot undo an owner decision.
        var promoted = joined; promoted.role = .editor; promoted.revision = 2; promoted.invite = nil
        let r2 = Roster.merge(roster, [try promoted.signedByOwner(owner)], genesis: g)
        XCTAssertEqual(Roster.role(of: bob.deviceId, in: r2, genesis: g), .editor)
        var removed = promoted; removed.revision = 3; removed.revokedAt = Date()
        let r3 = Roster.merge(r2, [try removed.signedByOwner(owner), joined], genesis: g)
        XCTAssertNil(Roster.role(of: bob.deviceId, in: r3, genesis: g))
        XCTAssertEqual(Roster.role(of: owner.deviceId, in: r3, genesis: g), .owner)
    }

    func testKeyEpochWrapsOnlyForRemainingMembers() throws {
        let g = try genesis()
        let carol = DeviceIdentity(deviceId: "dev-carol")
        let inv = try invite(g, key: SyncCrypto.randomKey())
        let b = try MemberRecord.selfJoin(spaceId: g.spaceId, me: bob, name: "Bob", invite: inv.token)
        var c = try MemberRecord.selfJoin(spaceId: g.spaceId, me: carol, name: "Carol", invite: inv.token)
        c.revokedAt = Date()
        let newKey = SyncCrypto.randomKey()
        let rec = try KeyEpochRecord.make(spaceId: g.spaceId, epoch: 1, key: newKey, members: [b, c], owner: owner)
        XCTAssertTrue(rec.isValid(genesis: g))
        XCTAssertEqual(try rec.unwrap(for: bob), newKey)
        XCTAssertThrowsError(try rec.unwrap(for: carol))
        var forged = rec; forged.epoch = 2
        XCTAssertFalse(forged.isValid(genesis: g))
    }

    // MARK: merge decisions

    func testMergeDecisions() {
        func rec(_ h: String, _ anc: [String] = [], deleted: Bool = false) -> SyncRecord {
            SyncRecord(entity: "fieldValue", key: "k", projectId: "p", payload: Data(), hash: h, version: 1, ancestors: anc,
                       authorDeviceId: "x", createdByDeviceId: "x", modifiedAt: Date(), deleted: deleted)
        }
        let local = SyncLocalState(hash: "B", version: 2, ancestors: ["A"], deleted: false)
        XCTAssertEqual(SyncMerge.decide(local: nil, incoming: rec("A")), .insert)
        XCTAssertEqual(SyncMerge.decide(local: local, incoming: rec("B", ["A"])), .duplicate)
        XCTAssertEqual(SyncMerge.decide(local: local, incoming: rec("C", ["B", "A"])), .fastForward)
        XCTAssertEqual(SyncMerge.decide(local: local, incoming: rec("A")), .stale)
        XCTAssertEqual(SyncMerge.decide(local: local, incoming: rec("D", ["A"])), .conflict, "both edited A")
        XCTAssertEqual(SyncMerge.decide(local: SyncLocalState(hash: "P", version: 0, ancestors: [], deleted: false), incoming: rec("Q")), .fastForward,
                       "placeholder rows take the space's version")
        XCTAssertEqual(SyncMerge.decide(local: SyncLocalState(hash: "tomb:B", version: 3, ancestors: ["B"], deleted: true), incoming: rec("tomb:A", ["A"], deleted: true)), .duplicate)
        XCTAssertEqual(SyncMerge.ancestors(after: local).first, "B")
        XCTAssertLessThanOrEqual(SyncMerge.union((0..<40).map(String.init), []).count, SyncMerge.ancestorLimit)
    }

    // MARK: nearby handshake (mocked transport)

    final class MockEndpoint: SyncEndpoint, @unchecked Sendable {
        var ctx: HandshakeContext
        var outgoing: Data?
        var imported: [Data] = []
        var acked: [(String, Int)] = []
        var learned: [MemberRecord] = []
        init(ctx: HandshakeContext, outgoing: Data?) { self.ctx = ctx; self.outgoing = outgoing }
        func handshakeContext(spaceId: String) throws -> HandshakeContext { ctx }
        func makePackage(spaceId: String, forPeer deviceId: String) throws -> (data: Data, throughSeq: Int)? { outgoing.map { ($0, 7) } }
        func importPackage(_ data: Data) throws -> SyncImportSummary { imported.append(data); var s = SyncImportSummary(); s.inserted = 1; return s }
        func acknowledge(spaceId: String, peer: String, throughSeq: Int, at: Date) throws { acked.append((peer, throughSeq)) }
        func learn(member: MemberRecord, spaceId: String) throws { learned.append(member) }
    }

    func members(_ g: SpaceGenesis) throws -> (MemberRecord, MemberRecord, InvitePayload) {
        let key = SyncCrypto.randomKey()
        let inv = try invite(g, key: key)
        let o = try MemberRecord(spaceId: g.spaceId, deviceId: owner.deviceId, displayName: "主任", role: .owner, signingKey: owner.signingPublicKey,
                                 agreementKey: owner.agreementPublicKey, joinedAt: g.createdAt, invite: nil, revokedAt: nil, revision: 1,
                                 signerDeviceId: owner.deviceId, signature: Data()).signedByOwner(owner)
        let b = try MemberRecord.selfJoin(spaceId: g.spaceId, me: bob, name: "Bob", invite: inv.token)
        return (o, b, inv)
    }

    func testNearbyExchangeBetweenMembers() async throws {
        let g = try genesis()
        let (o, b, inv) = try members(g)
        // Bob has not met the owner yet (knows only the genesis); the owner has not seen Bob's self-join.
        let epA = MockEndpoint(ctx: HandshakeContext(me: owner, genesis: g, members: [o], keys: [0: inv.spaceKey], currentEpoch: 0), outgoing: Data("A→B".utf8))
        let epB = MockEndpoint(ctx: HandshakeContext(me: bob, genesis: g, members: [b], keys: [0: inv.spaceKey], currentEpoch: 0), outgoing: Data("B→A".utf8))
        let (ca, cb) = MemoryChannel.pair()
        async let ra = NearbyExchange.run(channel: ca, endpoint: epA, spaceId: g.spaceId)
        async let rb = NearbyExchange.run(channel: cb, endpoint: epB, spaceId: g.spaceId)
        let (x, y) = try await (ra, rb)
        XCTAssertEqual(x.peerDeviceId, bob.deviceId); XCTAssertEqual(y.peerDeviceId, owner.deviceId)
        XCTAssertEqual(epA.imported, [Data("B→A".utf8)]); XCTAssertEqual(epB.imported, [Data("A→B".utf8)])
        XCTAssertEqual(epA.acked.first?.0, bob.deviceId); XCTAssertEqual(epA.acked.first?.1, 7)
        XCTAssertEqual(epA.learned.map(\.deviceId), [bob.deviceId]); XCTAssertEqual(epB.learned.map(\.deviceId), [owner.deviceId])
        XCTAssertEqual(x.peerChanged, 1)
    }

    func testNearbyRejectsDeviceWithoutTheSpaceKey() async throws {
        let g = try genesis()
        let (o, b, inv) = try members(g)
        let epA = MockEndpoint(ctx: HandshakeContext(me: owner, genesis: g, members: [o], keys: [0: inv.spaceKey], currentEpoch: 0), outgoing: Data("secret".utf8))
        // An outsider who copied Bob's roster entry but has neither the key nor Bob's signing key.
        let mallory = DeviceIdentity(deviceId: bob.deviceId)
        let epM = MockEndpoint(ctx: HandshakeContext(me: mallory, genesis: g, members: [b], keys: [0: SyncCrypto.randomKey()], currentEpoch: 0), outgoing: nil)
        let (ca, cm) = MemoryChannel.pair()
        async let ra: NearbyExchangeResult = NearbyExchange.run(channel: ca, endpoint: epA, spaceId: g.spaceId)
        async let rm: NearbyExchangeResult = NearbyExchange.run(channel: cm, endpoint: epM, spaceId: g.spaceId)
        do { _ = try await ra; XCTFail("owner must refuse") } catch { XCTAssertEqual(error as? NearbySyncError, .badProof) }
        do { _ = try await rm; XCTFail("outsider must fail") } catch {}
        XCTAssertTrue(epM.imported.isEmpty, "nothing reaches the outsider")
        XCTAssertTrue(epA.imported.isEmpty)
    }

    func testNearbyRejectsRemovedMemberAndWrongSpace() async throws {
        let g = try genesis()
        let (o, b, inv) = try members(g)
        var removed = b; removed.revision = 2; removed.revokedAt = Date(); removed.invite = nil
        removed = try removed.signedByOwner(owner)
        let epA = MockEndpoint(ctx: HandshakeContext(me: owner, genesis: g, members: [o, removed], keys: [0: inv.spaceKey], currentEpoch: 0), outgoing: Data("x".utf8))
        let epB = MockEndpoint(ctx: HandshakeContext(me: bob, genesis: g, members: [b], keys: [0: inv.spaceKey], currentEpoch: 0), outgoing: nil)
        let (ca, cb) = MemoryChannel.pair()
        async let ra: NearbyExchangeResult = NearbyExchange.run(channel: ca, endpoint: epA, spaceId: g.spaceId)
        async let rb: NearbyExchangeResult = NearbyExchange.run(channel: cb, endpoint: epB, spaceId: g.spaceId)
        do { _ = try await ra; XCTFail() } catch { XCTAssertEqual(error as? NearbySyncError, .removedMember) }
        do { _ = try await rb; XCTFail() } catch {}
        XCTAssertTrue(epB.imported.isEmpty)

        // Different space id.
        let g2 = try SpaceGenesis.make(spaceId: "space-2", projectId: "p2", projectName: "x", hospital: "h", department: "d", owner: owner)
        let epC = MockEndpoint(ctx: HandshakeContext(me: owner, genesis: g2, members: [o], keys: [0: inv.spaceKey], currentEpoch: 0), outgoing: nil)
        let epD = MockEndpoint(ctx: HandshakeContext(me: bob, genesis: g, members: [b], keys: [0: inv.spaceKey], currentEpoch: 0), outgoing: nil)
        let (cc, cd) = MemoryChannel.pair()
        async let rc: NearbyExchangeResult = NearbyExchange.run(channel: cc, endpoint: epC, spaceId: "space-2")
        async let rd: NearbyExchangeResult = NearbyExchange.run(channel: cd, endpoint: epD, spaceId: g.spaceId)
        do { _ = try await rc; XCTFail() } catch { XCTAssertEqual(error as? NearbySyncError, .wrongSpace) }
        do { _ = try await rd; XCTFail() } catch {}
    }

    func testDiscoveryTagDependsOnKey() {
        let k = SyncCrypto.randomKey()
        XCTAssertEqual(NearbyHandshake.discoveryTag(spaceId: "s", spaceKey: k), NearbyHandshake.discoveryTag(spaceId: "s", spaceKey: k))
        XCTAssertNotEqual(NearbyHandshake.discoveryTag(spaceId: "s", spaceKey: k), NearbyHandshake.discoveryTag(spaceId: "s", spaceKey: SyncCrypto.randomKey()))
        XCTAssertEqual(NearbyHandshake.discoveryTag(spaceId: "s", spaceKey: k).count, 16)
        XCTAssertFalse(NearbyHandshake.discoveryTag(spaceId: "space-abc", spaceKey: k).contains("space"))
    }

    // MARK: second centre

    func centerFixture(center: String) -> (Project, [FieldDefinition], [Patient], [FieldValue]) {
        let p = Project(name: "多中心合成", centerCode: center)
        let fields = [
            FieldDefinition(projectId: p.id, key: "age", fieldNumber: 1001, label: "年龄", type: .integer, unit: "岁", minValue: 18, maxValue: 100),
            FieldDefinition(projectId: p.id, key: "asa", fieldNumber: 1002, label: "ASA", type: .categorical,
                            codingTable: CodingTable(name: "asa", codes: [Code(code: "1", label: "I"), Code(code: "2", label: "II"), Code(code: "3", label: "III")])),
            FieldDefinition(projectId: p.id, key: "note", fieldNumber: 1003, label: "备注", type: .text),
            FieldDefinition(projectId: p.id, key: "op_date", fieldNumber: 1004, label: "手术日期", type: .date),
        ]
        let pts = (1...3).map { Patient(projectId: p.id, studyCode: "\(center)-000\($0)", dateShiftDays: 40 + $0) }
        var vals: [FieldValue] = []
        for (i, pt) in pts.enumerated() {
            vals.append(FieldValue(projectId: p.id, patientId: pt.id, fieldKey: "age", value: String(50 + i)))
            vals.append(FieldValue(projectId: p.id, patientId: pt.id, fieldKey: "asa", value: String(i + 1)))
            vals.append(FieldValue(projectId: p.id, patientId: pt.id, fieldKey: "note", value: "患者自述 13800138000"))
            vals.append(FieldValue(projectId: p.id, patientId: pt.id, fieldKey: "op_date", value: "2031-0\(i + 1)-15"))
        }
        vals[0].value = nil; vals[0].missing = .notRecorded
        return (p, fields, pts, vals)
    }

    func testCenterTableIsDeidentifiedAndMatchesWithReport() throws {
        let (p, fields, pts, vals) = centerFixture(center: "B02")
        let (zip, table) = try CenterExchange.export(project: p, fields: fields, patients: pts, values: vals)
        XCTAssertEqual(table.header, ["center_code", "research_id", "age", "asa", "op_date"], "free text excluded")
        XCTAssertEqual(table.rows.first?[1], "B02-0001")
        XCTAssertEqual(table.rows.first?[2], "-92")
        XCTAssertFalse(String(decoding: zip, as: UTF8.self).contains("13800138000"))
        let back = try CenterExchange.read(zip)
        XCTAssertEqual(back.rows.count, 3); XCTAssertEqual(back.manifest.centerCode, "B02")

        // Local centre: age has another Field ID, ASA lacks code 3, a local-only field, unit differs.
        let (lp, _, lpts, lvals) = centerFixture(center: "A01")
        var local = [
            FieldDefinition(projectId: lp.id, key: "age", fieldNumber: 1101, label: "年龄", type: .integer, unit: "years", minValue: 18, maxValue: 51),
            FieldDefinition(projectId: lp.id, key: "asa", fieldNumber: 1002, label: "ASA", type: .categorical,
                            codingTable: CodingTable(name: "asa", codes: [Code(code: "1", label: "I"), Code(code: "2", label: "II")])),
            FieldDefinition(projectId: lp.id, key: "op_date", fieldNumber: 1004, label: "手术日期", type: .date),
            FieldDefinition(projectId: lp.id, key: "bmi", fieldNumber: 1005, label: "BMI", type: .number),
        ]
        let rep = CenterExchange.match(back, local: local)
        let kinds = Set(rep.mismatches.map(\.kind))
        XCTAssertTrue(kinds.isSuperset(of: [.keyFieldIdDiffer, .unitDiffers, .codesDiffer, .missingInRemote, .unknownCode, .outOfRange]), "\(kinds)")
        XCTAssertEqual(rep.matchedFields, 3)
        XCTAssertEqual(rep.columnMap["age"], "age")
        local[2].key = "surgery_date"
        let rep2 = CenterExchange.match(back, local: local)
        XCTAssertTrue(rep2.mismatches.contains { $0.kind == .fieldIdKeyDiffer && $0.remoteKey == "op_date" })
        XCTAssertEqual(rep2.columnMap["op_date"], "surgery_date")

        // Merge on the local columns, centre-prefixed IDs, idempotent per centre.
        let (_, ltable) = try CenterExchange.export(project: lp, fields: local, patients: lpts, values: lvals.filter { $0.fieldKey != "op_date" })
        let merged = CSV.parse(CenterExchange.merge(local: ltable, others: [(back, rep2), (back, rep2)]), delimiter: ",")
        XCTAssertEqual(merged.count, 1 + 3 + 3)
        XCTAssertEqual(Set(merged.dropFirst().map { $0[0] }), ["A01", "B02"])
        let header = merged[0]
        let row = merged.first { $0.count > 1 && $0[1] == "B02-0002" }!
        XCTAssertEqual(row[header.firstIndex(of: "surgery_date")!], "2031-02-15")
    }

    func testCenterTableRejectsTamperingAndIdentifiers() throws {
        let (p, fields, pts, vals) = centerFixture(center: "B02")
        let (zip, _) = try CenterExchange.export(project: p, fields: fields, patients: pts, values: vals)
        var entries = try Zip.read(zip)
        let i = entries.firstIndex { $0.name == "analysis.csv" }!
        entries[i].data = Data(String(decoding: entries[i].data, as: UTF8.self).replacingOccurrences(of: "B02-0003", with: "B02-0009").utf8)
        XCTAssertThrowsError(try CenterExchange.read(Zip.write(entries))) { XCTAssertEqual($0 as? CenterExchangeError, .checksum) }
        // A table that carries a phone number in a cell (hand-made file with a matching checksum).
        let csv = Data("center_code,research_id,age\nB02,B02-0001,13800138000\n".utf8)
        var m = try JSONDecoder.iso.decode(CenterManifest.self, from: entries.first { $0.name == "manifest.json" }!.data)
        m.csvSHA256 = SyncCrypto.sha256Hex(csv)
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        XCTAssertThrowsError(try CenterExchange.read(Zip.write([ZipEntry(name: "analysis.csv", data: csv), ZipEntry(name: "manifest.json", data: try e.encode(m))]))) {
            if case .identifiersFound = $0 as? CenterExchangeError {} else { XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try CenterExchange.export(project: Project(name: "x"), fields: fields, patients: pts, values: vals)) {
            XCTAssertEqual($0 as? CenterExchangeError, .noCenterCode)
        }
    }
}

extension JSONDecoder {
    static var iso: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}
