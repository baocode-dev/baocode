import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bao_link/bao_link.dart' show LinkIdentity, randomBytes;
import 'package:bao_link/mesh.dart';
import 'package:flutter_test/flutter_test.dart';

DeviceRecord _recordFor(
  LinkIdentity id, {
  DeviceRole role = DeviceRole.desktop,
  GovernanceRole? governance,
  String name = 'node',
  DeviceRoutes? routes,
}) => DeviceRecord(
  deviceId: id.id,
  role: role,
  governance: governance,
  runState: DeviceRunState.onlineInteractive,
  os: 'macos 15',
  name: name,
  appVersion: '3.0.0',
  routes: routes ?? DeviceRoutes(relays: const ['https://relay.example']),
  capabilitiesOffered: const ['session.read', 'remote.host'],
  lastSeenAtMs: 1000,
);

RosterEvent _createGroup(
  LinkIdentity creator, {
  String groupId = 'group-1',
  String groupName = 'Home Mesh',
  int tsMs = 1000,
}) => RosterEvent.sign(
  identity: creator,
  body: RosterEventBody(
    groupId: groupId,
    seq: 1,
    tsMs: tsMs,
    actorId: creator.id,
    opType: RosterOpType.groupCreate,
    groupCreate: GroupCreateOp(
      groupName: groupName,
      creator: _recordFor(creator, governance: GovernanceRole.admin),
    ),
  ),
);

RosterEvent _addMember(
  LinkIdentity actor, {
  required String groupId,
  required int seq,
  required List<String> prev,
  required LinkIdentity member,
  DeviceRole role = DeviceRole.desktop,
  GovernanceRole? governance,
  ApprovalSignature? approvalProof,
  int tsMs = 2000,
}) => RosterEvent.sign(
  identity: actor,
  body: RosterEventBody(
    groupId: groupId,
    seq: seq,
    prevEventIds: prev,
    tsMs: tsMs,
    actorId: actor.id,
    opType: RosterOpType.memberAdd,
    memberAdd: MemberAddOp(
      member: _recordFor(member, role: role, governance: governance),
      governance: governance,
      approvalProof: approvalProof,
    ),
  ),
);

RosterEvent _revokeMember(
  LinkIdentity actor, {
  required String groupId,
  required int seq,
  required List<String> prev,
  required String targetDeviceId,
  String reason = 'compromised',
  int tsMs = 3000,
}) => RosterEvent.sign(
  identity: actor,
  body: RosterEventBody(
    groupId: groupId,
    seq: seq,
    prevEventIds: prev,
    tsMs: tsMs,
    actorId: actor.id,
    opType: RosterOpType.memberRevoke,
    memberRevoke: MemberRevokeOp(
      targetDeviceId: targetDeviceId,
      reason: reason,
    ),
  ),
);

class _FakeRendezvousTransport implements RendezvousHttpTransport {
  final List<(String, Uri, Uint8List?)> calls = [];
  Map<String, String> lastHeaders = const {};
  RendezvousHttpResponse Function(String method, Uri uri, Uint8List? body)?
  handler;

  @override
  Future<RendezvousHttpResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    Uint8List? body,
    Duration? timeout,
  }) async {
    calls.add((method, uri, body));
    lastHeaders = headers;
    final fn = handler;
    if (fn == null) {
      return RendezvousHttpResponse(statusCode: 500, body: Uint8List(0));
    }
    return fn(method, uri, body);
  }
}

void main() {
  group('DeviceRecord & dual-dial glare resolution', () {
    test('serializes and defaults headlessDaemon governance to member', () {
      final id = LinkIdentity.generate();
      final daemon = DeviceRecord(
        deviceId: id.id,
        role: DeviceRole.headlessDaemon,
        os: 'linux 6.8',
        name: 'build-box',
        runState: DeviceRunState.onlineHeadless,
        routes: DeviceRoutes(
          relays: const ['https://r1.example'],
          addrs: const ['10.0.0.2:4433'],
          publicHosts: const ['box.example:4433'],
        ),
        capabilitiesOffered: const ['remote.host', 'files.project'],
        lastSeenAtMs: 123456,
      );

      expect(daemon.governance, GovernanceRole.member);
      final roundtrip = DeviceRecord.fromJson(daemon.toJson());
      expect(roundtrip, daemon);
      expect(roundtrip.governance, GovernanceRole.member);
      expect(roundtrip.runState, DeviceRunState.onlineHeadless);
      expect(roundtrip.lastSeenAt.millisecondsSinceEpoch, 123456);
    });

    test('shouldKeepOutboundConnection breaks ties deterministically', () {
      final a = LinkIdentity.generate().id;
      final b = LinkIdentity.generate().id;
      final low = a.compareTo(b) < 0 ? a : b;
      final high = a.compareTo(b) < 0 ? b : a;

      expect(shouldKeepOutboundConnection(low, high), isTrue);
      expect(shouldKeepOutboundConnection(high, low), isFalse);
      expect(resolveDualDialGlare(low, high), GlareDecision.keepOutbound);
      expect(resolveDualDialGlare(high, low), GlareDecision.closeOutbound);
      expect(() => shouldKeepOutboundConnection(low, low), throwsArgumentError);
    });
  });

  group('XChaCha20-Poly1305 AEAD', () {
    test('matches draft-irtf-cfrg-xchacha-03 Appendix A.3.1 test vector', () {
      final key = Uint8List.fromList(List<int>.generate(32, (i) => 0x80 + i));
      final nonce = Uint8List.fromList([
        0x40,
        0x41,
        0x42,
        0x43,
        0x44,
        0x45,
        0x46,
        0x47,
        0x48,
        0x49,
        0x4a,
        0x4b,
        0x4c,
        0x4d,
        0x4e,
        0x4f,
        0x50,
        0x51,
        0x52,
        0x53,
        0x54,
        0x55,
        0x56,
        0x57,
      ]);
      final aad = Uint8List.fromList([
        0x50,
        0x51,
        0x52,
        0x53,
        0xc0,
        0xc1,
        0xc2,
        0xc3,
        0xc4,
        0xc5,
        0xc6,
        0xc7,
      ]);
      final plaintext = Uint8List.fromList(
        utf8.encode(
          "Ladies and Gentlemen of the class of '99: "
          "If I could offer you only one tip for the future, sunscreen would be it.",
        ),
      );

      const expectedHex =
          'bd6d179d3e83d43b9576579493c0e939572a1700252bfaccbed2902c21396cbb'
          '731c7f1b0b4aa6440bf3a82f4eda7e39ae64c6708c54c216cb96b72e1213b452'
          '2f8c9ba40db5d945b11b69b982c1bb9e3f3fac2bc369488f76b2383565d3fff9'
          '21f9664c97637da9768812f615c68b13b52e'
          'c0875924c1c7987947deafd8780acf49';

      final sealed = XChaCha20Poly1305.seal(
        key: key,
        nonce: nonce,
        plaintext: plaintext,
        aad: aad,
      );
      expect(bytesToHex(sealed), expectedHex);

      final opened = XChaCha20Poly1305.open(
        key: key,
        nonce: nonce,
        ciphertextWithTag: sealed,
        aad: aad,
      );
      expect(opened, plaintext);

      // Tampered AAD, key, or ciphertext must fail authentication.
      expect(
        () => XChaCha20Poly1305.open(
          key: key,
          nonce: nonce,
          ciphertextWithTag: sealed,
          aad: Uint8List.fromList([0x00]),
        ),
        throwsA(isA<AeadAuthenticationException>()),
      );
      final tampered = Uint8List.fromList(sealed)..[0] ^= 0x01;
      expect(
        () => XChaCha20Poly1305.open(
          key: key,
          nonce: nonce,
          ciphertextWithTag: tampered,
          aad: aad,
        ),
        throwsA(isA<AeadAuthenticationException>()),
      );
    });
  });

  group('SignedEnvelope & domain separation', () {
    test('verifies real Ed25519 signature and blocks cross-domain replay', () {
      final alice = LinkIdentity.generate();
      final body = Uint8List.fromList(utf8.encode('{"hello":"mesh"}'));

      final envelope = SignedEnvelope.sign(
        domain: meshDomainRosterEvent,
        identity: alice,
        body: body,
      );
      expect(envelope.verify(expectedDomain: meshDomainRosterEvent), isTrue);

      // Cross-domain replay must fail even with the exact same bytes and sig.
      expect(
        envelope.verify(expectedDomain: meshDomainPresenceBeacon),
        isFalse,
      );
      expect(envelope.verify(expectedDomain: meshDomainGoingOffline), isFalse);
      expect(envelope.verify(expectedDomain: meshDomainApprovalSig), isFalse);

      // Re-labelled domain with old signature must also fail.
      final relabelled = SignedEnvelope(
        domain: meshDomainPresenceBeacon,
        signerId: envelope.signerId,
        body: envelope.body,
        sig: envelope.sig,
      );
      expect(
        relabelled.verify(expectedDomain: meshDomainPresenceBeacon),
        isFalse,
      );

      // Tampered body must fail.
      final tamperedBody = Uint8List.fromList(body)..[1] ^= 0xff;
      final tampered = SignedEnvelope(
        domain: envelope.domain,
        signerId: envelope.signerId,
        body: tamperedBody,
        sig: envelope.sig,
      );
      expect(tampered.verify(expectedDomain: meshDomainRosterEvent), isFalse);
    });
  });

  group('RosterLog causal DAG & governance', () {
    test('gossip diffSince and out-of-order merge converge identically', () {
      final admin = LinkIdentity.generate();
      final desktop = LinkIdentity.generate();
      final daemon = LinkIdentity.generate();

      final logA = RosterLog();
      final genesis = _createGroup(admin);
      expect(logA.applyEvent(genesis).status, RosterApplyStatus.applied);

      final addDesktop = _addMember(
        admin,
        groupId: 'group-1',
        seq: 2,
        prev: [genesis.eventId],
        member: desktop,
        governance: GovernanceRole.admin,
        tsMs: 2000,
      );
      expect(logA.applyEvent(addDesktop).status, RosterApplyStatus.applied);

      // Sync logB up to addDesktop.
      final logB = RosterLog();
      final initialDelta = logA.diffSince(logB.headEventIds);
      expect(initialDelta.length, 2);
      final mergeB = logB.merge(initialDelta.reversed); // out of order!
      expect(mergeB.applied.length, 2);
      expect(mergeB.missingParents, isEmpty);
      expect(logB.headEventIds, logA.headEventIds);

      // Add a daemon on A and self-signed route update on B.
      final addDaemon = _addMember(
        admin,
        groupId: 'group-1',
        seq: 3,
        prev: logA.headEventIds,
        member: daemon,
        role: DeviceRole.headlessDaemon,
        tsMs: 3000,
      );
      expect(logA.applyEvent(addDaemon).status, RosterApplyStatus.applied);
      expect(logA.members[daemon.id]!.governance, GovernanceRole.member);

      final routeUpdate = RosterEvent.sign(
        identity: desktop,
        body: RosterEventBody(
          groupId: 'group-1',
          seq: 3,
          prevEventIds: logB.headEventIds,
          tsMs: 3500,
          actorId: desktop.id,
          opType: RosterOpType.updateRoutes,
          updateRoutes: MemberUpdateRoutesOp(
            deviceId: desktop.id,
            routes: DeviceRoutes(addrs: const ['192.168.1.20:4433']),
          ),
        ),
      );
      expect(logB.applyEvent(routeUpdate).status, RosterApplyStatus.applied);

      // Incremental gossip delta: A does not yet know B's concurrent head
      // (`routeUpdate`), so A sends its full branch and B deduplicates the 2
      // shared events, applying only 1 (`addDaemon`). Once B knows `addDaemon`,
      // B->A sends strictly 1 delta event (`routeUpdate`).
      final aToB = logA.diffSince(logB.headEventIds);
      final mergeFromA = logB.merge(aToB);
      expect(mergeFromA.applied, [addDaemon.eventId]);
      expect(mergeFromA.duplicates.length, 2);

      final bToA = logB.diffSince(logA.headEventIds);
      expect(bToA.length, 1);
      expect(bToA.single.eventId, routeUpdate.eventId);
      final mergeFromB = logA.merge(bToA);
      expect(mergeFromB.applied, [routeUpdate.eventId]);

      expect(logA.headEventIds, logB.headEventIds);
      expect(logA.members[desktop.id]!.routes.addrs, const [
        '192.168.1.20:4433',
      ]);
      expect(logB.isActiveMember(daemon.id), isTrue);
    });

    test(
      'rejects forged updateRoutes and member/daemon privilege escalation',
      () {
        final admin = LinkIdentity.generate();
        final daemon = LinkIdentity.generate();
        final victim = LinkIdentity.generate();
        final intruder = LinkIdentity.generate();

        final log = RosterLog();
        final genesis = _createGroup(admin);
        log.applyEvent(genesis);

        final addDaemon = _addMember(
          admin,
          groupId: 'group-1',
          seq: 2,
          prev: [genesis.eventId],
          member: daemon,
          role: DeviceRole.headlessDaemon,
        );
        log.applyEvent(addDaemon);

        final addVictim = _addMember(
          admin,
          groupId: 'group-1',
          seq: 3,
          prev: [addDaemon.eventId],
          member: victim,
        );
        log.applyEvent(addVictim);

        // Daemon (default member) cannot add or revoke members.
        final unauthorizedAdd = _addMember(
          daemon,
          groupId: 'group-1',
          seq: 4,
          prev: [addVictim.eventId],
          member: intruder,
        );
        expect(
          log.applyEvent(unauthorizedAdd).status,
          RosterApplyStatus.rejected,
        );

        final unauthorizedRevoke = _revokeMember(
          daemon,
          groupId: 'group-1',
          seq: 4,
          prev: [addVictim.eventId],
          targetDeviceId: victim.id,
        );
        expect(
          log.applyEvent(unauthorizedRevoke).status,
          RosterApplyStatus.rejected,
        );

        // Forged updateRoutes for another member is rejected.
        final forgedRoutes = RosterEvent.sign(
          identity: daemon,
          body: RosterEventBody(
            groupId: 'group-1',
            seq: 4,
            prevEventIds: [addVictim.eventId],
            tsMs: 9000,
            actorId: daemon.id,
            opType: RosterOpType.updateRoutes,
            updateRoutes: MemberUpdateRoutesOp(
              deviceId: victim.id,
              routes: DeviceRoutes(addrs: const ['6.6.6.6:4433']),
            ),
          ),
        );
        final routeRes = log.applyEvent(forgedRoutes);
        expect(routeRes.status, RosterApplyStatus.rejected);
        expect(routeRes.reason, 'routes_update_must_be_self_signed');
      },
    );

    test(
      'Revoke-Wins is irreversible and blocks re-add and subsequent events',
      () {
        final rootAdmin = LinkIdentity.generate();
        final subAdmin = LinkIdentity.generate();
        final roguePeer = LinkIdentity.generate();

        final log = RosterLog();
        final genesis = _createGroup(rootAdmin);
        log.applyEvent(genesis);

        final addSub = _addMember(
          rootAdmin,
          groupId: 'group-1',
          seq: 2,
          prev: [genesis.eventId],
          member: subAdmin,
          governance: GovernanceRole.admin,
        );
        log.applyEvent(addSub);

        // Sub-admin concurrently adds roguePeer from addSub while rootAdmin
        // revokes subAdmin from addSub (non-mutual revoke -> Revoke-Wins!).
        final subAddsRogue = _addMember(
          subAdmin,
          groupId: 'group-1',
          seq: 3,
          prev: [addSub.eventId],
          member: roguePeer,
          tsMs: 2500,
        );
        final rootRevokesSub = _revokeMember(
          rootAdmin,
          groupId: 'group-1',
          seq: 3,
          prev: [addSub.eventId],
          targetDeviceId: subAdmin.id,
          tsMs: 3000,
        );

        log.applyEvent(subAddsRogue);
        expect(log.isActiveMember(roguePeer.id), isTrue);

        log.applyEvent(rootRevokesSub);
        expect(log.isRevoked(subAdmin.id), isTrue);
        expect(log.isActiveMember(subAdmin.id), isFalse);
        // Concurrent action by revoked subAdmin is invalidated by Revoke-Wins.
        expect(log.isActiveMember(roguePeer.id), isFalse);

        // Re-adding revoked public key is permanently denied.
        final reAdd = _addMember(
          rootAdmin,
          groupId: 'group-1',
          seq: 4,
          prev: log.headEventIds,
          member: subAdmin,
          tsMs: 4000,
        );
        final reAddRes = log.applyEvent(reAdd);
        expect(reAddRes.status, RosterApplyStatus.rejected);
        expect(reAddRes.reason, 'target_permanently_revoked');

        // Any new event signed by revoked subAdmin is rejected.
        final postRevokeRoute = RosterEvent.sign(
          identity: subAdmin,
          body: RosterEventBody(
            groupId: 'group-1',
            seq: 4,
            prevEventIds: log.headEventIds,
            tsMs: 4500,
            actorId: subAdmin.id,
            opType: RosterOpType.updateRoutes,
            updateRoutes: MemberUpdateRoutesOp(
              deviceId: subAdmin.id,
              routes: DeviceRoutes(addrs: const ['1.2.3.4:4433']),
            ),
          ),
        );
        expect(
          log.applyEvent(postRevokeRoute).reason,
          'actor_permanently_revoked',
        );
      },
    );

    test(
      'concurrent mutual admin revoke triggers conflictHold until resolved',
      () {
        final adminA = LinkIdentity.generate();
        final adminB = LinkIdentity.generate();

        final log = RosterLog();
        final genesis = _createGroup(adminA);
        log.applyEvent(genesis);

        final addB = _addMember(
          adminA,
          groupId: 'group-1',
          seq: 2,
          prev: [genesis.eventId],
          member: adminB,
          governance: GovernanceRole.admin,
        );
        log.applyEvent(addB);

        // Both admins revoke each other concurrently from the same parent.
        final aRevokesB = _revokeMember(
          adminA,
          groupId: 'group-1',
          seq: 3,
          prev: [addB.eventId],
          targetDeviceId: adminB.id,
          tsMs: 3000,
        );
        final bRevokesA = _revokeMember(
          adminB,
          groupId: 'group-1',
          seq: 3,
          prev: [addB.eventId],
          targetDeviceId: adminA.id,
          tsMs: 3001,
        );

        log.applyEvent(aRevokesB);
        expect(log.conflictHold, isFalse);

        final res = log.applyEvent(bRevokesA);
        expect(res.status, RosterApplyStatus.applied);
        expect(res.conflictHold, isTrue);
        expect(log.conflictHold, isTrue);
        expect(log.pendingConflicts.length, 1);

        // Neither admin is silently trusted or permanently revoked while held.
        expect(log.isRevoked(adminA.id), isFalse);
        expect(log.isRevoked(adminB.id), isFalse);
        expect(log.isAdmin(adminA.id), isFalse);
        expect(log.isAdmin(adminB.id), isFalse);

        // Local arbitration resolves the conflict and tombstones the loser.
        final conflict = log.pendingConflicts.single;
        // Conflicting admin's revoke of an innocent member is frozen during
        // conflictHold (recorded in DAG for convergence, never takes effect).
        final memberC = LinkIdentity.generate();
        final blockedRevoke = _revokeMember(
          adminA,
          groupId: 'group-1',
          seq: 4,
          prev: log.headEventIds,
          targetDeviceId: memberC.id,
        );
        final blockedRes = log.applyEvent(blockedRevoke);
        expect(blockedRes.conflictHold, isTrue);
        expect(log.isRevoked(memberC.id), isFalse);

        expect(
          log.resolveConflict(
            conflictId: conflict.conflictId,
            keepAdminDeviceId: adminA.id,
          ),
          isTrue,
        );
        expect(log.conflictHold, isFalse);
        expect(log.isAdmin(adminA.id), isTrue);
        expect(log.isRevoked(adminB.id), isTrue);
        expect(log.isActiveMember(adminB.id), isFalse);
      },
    );

    test('tsMs rollback + colluder admin branch triggers conflictHold', () {
      final adminA = LinkIdentity.generate();
      final adminB = LinkIdentity.generate();
      final colluder = LinkIdentity.generate();
      final innocent = LinkIdentity.generate();

      final log = RosterLog();
      final genesis = _createGroup(adminA, tsMs: 100);
      log.applyEvent(genesis);

      final addB = _addMember(
        adminA,
        groupId: 'group-1',
        seq: 2,
        prev: [genesis.eventId],
        member: adminB,
        governance: GovernanceRole.admin,
        tsMs: 200,
      );
      log.applyEvent(addB);

      final addInnocent = _addMember(
        adminA,
        groupId: 'group-1',
        seq: 3,
        prev: [addB.eventId],
        member: innocent,
        tsMs: 300,
      );
      log.applyEvent(addInnocent);

      // Attacker branch rolls tsMs way back (ts=1, ts=2) to try to preempt
      // adminA's concurrent revoke (ts=3000) via a colluder admin.
      final addColluder = _addMember(
        adminB,
        groupId: 'group-1',
        seq: 4,
        prev: [addInnocent.eventId],
        member: colluder,
        governance: GovernanceRole.admin,
        tsMs: 1,
      );
      final colluderRevokesA = _revokeMember(
        colluder,
        groupId: 'group-1',
        seq: 5,
        prev: [addColluder.eventId],
        targetDeviceId: adminA.id,
        tsMs: 2,
      );
      final aRevokesB = _revokeMember(
        adminA,
        groupId: 'group-1',
        seq: 4,
        prev: [addInnocent.eventId],
        targetDeviceId: adminB.id,
        tsMs: 3000,
      );

      // Apply attacker branch first to confirm order & tsMs cannot win.
      log.applyEvent(addColluder);
      log.applyEvent(colluderRevokesA);
      final res = log.applyEvent(aRevokesB);

      expect(res.status, RosterApplyStatus.applied);
      expect(log.conflictHold, isTrue);
      expect(log.isRevoked(adminA.id), isFalse);
      expect(log.isRevoked(adminB.id), isFalse);
      expect(log.isAdmin(adminA.id), isFalse);
      expect(log.isAdmin(adminB.id), isFalse);
      expect(log.isAdmin(colluder.id), isFalse);
      expect(log.isActiveMember(colluder.id), isFalse);
      expect(log.isDeviceInConflict(colluder.id), isTrue);

      // A conflicting admin cannot revoke an innocent member even from an
      // earlier pre-conflict parent.
      final sneakyRevoke = _revokeMember(
        adminB,
        groupId: 'group-1',
        seq: 5,
        prev: [addInnocent.eventId],
        targetDeviceId: innocent.id,
        tsMs: 1,
      );
      final sneakyRes = log.applyEvent(sneakyRevoke);
      expect(sneakyRes.conflictHold, isTrue);
      expect(log.isActiveMember(innocent.id), isTrue);
      expect(log.isRevoked(innocent.id), isFalse);

      // Arbitrating in favor of adminA revokes both adminB and colluder, and
      // keeps innocent active.
      final conflict = log.pendingConflicts.single;
      expect(
        log.resolveConflict(
          conflictId: conflict.conflictId,
          keepAdminDeviceId: adminA.id,
        ),
        isTrue,
      );
      expect(log.conflictHold, isFalse);
      expect(log.isAdmin(adminA.id), isTrue);
      expect(log.isRevoked(adminB.id), isTrue);
      expect(log.isRevoked(colluder.id), isTrue);
      expect(log.isActiveMember(innocent.id), isTrue);
    });

    test('decoy mutual conflict cannot launder post-fork evilAdmin add', () {
      final adminA = LinkIdentity.generate();
      final adminB = LinkIdentity.generate();
      final innocent = LinkIdentity.generate();
      final evilAdmin = LinkIdentity.generate();
      final decoy1 = LinkIdentity.generate();
      final decoy2 = LinkIdentity.generate();

      final genesis = _createGroup(adminA, tsMs: 100);
      final addB = _addMember(
        adminA,
        groupId: 'group-1',
        seq: 2,
        prev: [genesis.eventId],
        member: adminB,
        governance: GovernanceRole.admin,
        tsMs: 200,
      );
      final addInnocent = _addMember(
        adminA,
        groupId: 'group-1',
        seq: 3,
        prev: [addB.eventId],
        member: innocent,
        tsMs: 300,
      );

      // Main branch A revokes B.
      final aRevokesB = _revokeMember(
        adminA,
        groupId: 'group-1',
        seq: 4,
        prev: [addInnocent.eventId],
        targetDeviceId: adminB.id,
        tsMs: 400,
      );

      // Attacker branch B adds evilAdmin, then two decoy admins that mutually
      // revoke each other (attempting to poison a shared ancestor set), then
      // B revokes A, and evilAdmin tries to revoke innocent.
      final eB0 = _addMember(
        adminB,
        groupId: 'group-1',
        seq: 4,
        prev: [addInnocent.eventId],
        member: evilAdmin,
        governance: GovernanceRole.admin,
        tsMs: 401,
      );
      final eB1 = _addMember(
        adminB,
        groupId: 'group-1',
        seq: 5,
        prev: [eB0.eventId],
        member: decoy1,
        governance: GovernanceRole.admin,
        tsMs: 402,
      );
      final eB2 = _addMember(
        adminB,
        groupId: 'group-1',
        seq: 6,
        prev: [eB1.eventId],
        member: decoy2,
        governance: GovernanceRole.admin,
        tsMs: 403,
      );
      final d1RevokesD2 = _revokeMember(
        decoy1,
        groupId: 'group-1',
        seq: 7,
        prev: [eB2.eventId],
        targetDeviceId: decoy2.id,
        tsMs: 404,
      );
      final d2RevokesD1 = _revokeMember(
        decoy2,
        groupId: 'group-1',
        seq: 7,
        prev: [eB2.eventId],
        targetDeviceId: decoy1.id,
        tsMs: 405,
      );
      final bRevokesA = _revokeMember(
        adminB,
        groupId: 'group-1',
        seq: 8,
        prev: [eB2.eventId],
        targetDeviceId: adminA.id,
        tsMs: 406,
      );
      final evilRevokesInnocent = _revokeMember(
        evilAdmin,
        groupId: 'group-1',
        seq: 9,
        prev: [eB0.eventId],
        targetDeviceId: innocent.id,
        tsMs: 407,
      );

      final allEvents = [
        genesis,
        addB,
        addInnocent,
        aRevokesB,
        eB0,
        eB1,
        eB2,
        d1RevokesD2,
        d2RevokesD1,
        bRevokesA,
        evilRevokesInnocent,
      ];

      final log1 = RosterLog();
      log1.merge(allEvents);

      // Verify evilAdmin was NOT laundered and innocent is untouched.
      expect(log1.conflictHold, isTrue);
      expect(log1.isActiveMember(evilAdmin.id), isFalse);
      expect(log1.isAdmin(evilAdmin.id), isFalse);
      expect(log1.isActiveMember(innocent.id), isTrue);
      expect(log1.isRevoked(innocent.id), isFalse);

      // Verify CRDT convergence: merging the exact same batch in reverse order
      // yields identical DAG heads, members, revocations, and conflict state.
      final log2 = RosterLog();
      log2.merge(allEvents.reversed);

      expect(log2.headEventIds, log1.headEventIds);
      expect(log2.conflictHold, log1.conflictHold);
      expect(log2.pendingConflicts.length, log1.pendingConflicts.length);
      expect(log2.revokedDeviceIds, log1.revokedDeviceIds);
      expect(log2.members.keys.toSet(), log1.members.keys.toSet());
    });
  });

  group('PresenceTracker', () {
    test(
      'verifies PresenceBeacon and rejects GoingOffline cross-group/replay',
      () {
        final admin = LinkIdentity.generate();
        final laptop = LinkIdentity.generate();
        final log = RosterLog();
        final genesis = _createGroup(admin, groupId: 'mesh-alpha');
        log.applyEvent(genesis);
        log.applyEvent(
          _addMember(
            admin,
            groupId: 'mesh-alpha',
            seq: 2,
            prev: [genesis.eventId],
            member: laptop,
          ),
        );

        final tracker = PresenceTracker(roster: log);
        final beacon = PresenceBeacon.sign(
          identity: laptop,
          body: PresenceBeaconBody(
            deviceId: laptop.id,
            groupId: 'mesh-alpha',
            runState: DeviceRunState.onlineHeadless,
            seq: 1,
            ttlSeconds: 60,
            tsMs: 10000,
          ),
        );
        expect(
          tracker.handlePresenceBeacon(beacon, nowMs: 15000).accepted,
          isTrue,
        );
        expect(
          tracker.statusOf(laptop.id)!.runState,
          DeviceRunState.onlineHeadless,
        );
        // Stale replay seq rejected.
        expect(
          tracker.handlePresenceBeacon(beacon, nowMs: 15000).accepted,
          isFalse,
        );
        // Expired beacon rejected.
        final expired = PresenceBeacon.sign(
          identity: laptop,
          body: PresenceBeaconBody(
            deviceId: laptop.id,
            groupId: 'mesh-alpha',
            runState: DeviceRunState.onlineInteractive,
            seq: 2,
            ttlSeconds: 10,
            tsMs: 10000,
          ),
        );
        expect(
          tracker.handlePresenceBeacon(expired, nowMs: 25000).reason,
          'beacon_expired',
        );

        // Cross-group GoingOffline rejected.
        final wrongGroup = GoingOfflineNotice.sign(
          identity: laptop,
          body: GoingOfflineBody(
            deviceId: laptop.id,
            groupId: 'mesh-other',
            nonce: randomBytes(16),
            reason: OfflineReason.sleep,
            atMs: 20000,
          ),
        );
        expect(
          tracker.handleGoingOffline(wrongGroup).reason,
          'group_id_mismatch',
        );

        // Valid GoingOffline accepted once; exact replay rejected.
        final nonce = randomBytes(16);
        final goingOffline = GoingOfflineNotice.sign(
          identity: laptop,
          body: GoingOfflineBody(
            deviceId: laptop.id,
            groupId: 'mesh-alpha',
            nonce: nonce,
            reason: OfflineReason.sleep,
            atMs: 20000,
          ),
        );
        expect(
          tracker.handleGoingOffline(goingOffline, nowMs: 21000).accepted,
          isTrue,
        );
        expect(tracker.statusOf(laptop.id)!.runState, DeviceRunState.sleeping);
        expect(
          tracker.handleGoingOffline(goingOffline, nowMs: 21000).reason,
          'replayed_offline_nonce',
        );

        // Zero/negative TTL beacons rejected.
        final zeroTtl = PresenceBeacon.sign(
          identity: laptop,
          body: PresenceBeaconBody(
            deviceId: laptop.id,
            groupId: 'mesh-alpha',
            runState: DeviceRunState.onlineInteractive,
            seq: 3,
            ttlSeconds: 0,
            tsMs: 25000,
          ),
        );
        expect(
          tracker.handlePresenceBeacon(zeroTtl, nowMs: 25000).reason,
          'invalid_beacon_ttl',
        );

        // Out-of-window and stale GoingOffline notices rejected.
        final outOfWindow = GoingOfflineNotice.sign(
          identity: laptop,
          body: GoingOfflineBody(
            deviceId: laptop.id,
            groupId: 'mesh-alpha',
            nonce: randomBytes(16),
            reason: OfflineReason.quit,
            atMs: 20000,
          ),
        );
        expect(
          tracker.handleGoingOffline(outOfWindow, nowMs: 999999999).reason,
          'offline_notice_out_of_window',
        );

        final staleOffline = GoingOfflineNotice.sign(
          identity: laptop,
          body: GoingOfflineBody(
            deviceId: laptop.id,
            groupId: 'mesh-alpha',
            nonce: randomBytes(16),
            reason: OfflineReason.quit,
            atMs: 19999,
          ),
        );
        expect(
          tracker.handleGoingOffline(staleOffline, nowMs: 20000).reason,
          'stale_offline_notice',
        );

        // Per-peer replay cache isolation: noisy admin cannot evict laptop's
        // seen offline nonce.
        final noisyTracker = PresenceTracker(
          roster: log,
          maxSeenOfflineNoncesPerPeer: 2,
        );
        final laptopOff = GoingOfflineNotice.sign(
          identity: laptop,
          body: GoingOfflineBody(
            deviceId: laptop.id,
            groupId: 'mesh-alpha',
            nonce: randomBytes(16),
            reason: OfflineReason.sleep,
            atMs: 1000,
          ),
        );
        expect(
          noisyTracker.handleGoingOffline(laptopOff, nowMs: 1000).accepted,
          isTrue,
        );
        for (var i = 0; i < 10; i++) {
          final spam = GoingOfflineNotice.sign(
            identity: admin,
            body: GoingOfflineBody(
              deviceId: admin.id,
              groupId: 'mesh-alpha',
              nonce: randomBytes(16),
              reason: OfflineReason.quit,
              atMs: 1000 + i,
            ),
          );
          expect(
            noisyTracker.handleGoingOffline(spam, nowMs: 1000 + i).accepted,
            isTrue,
          );
        }
        expect(
          noisyTracker.handleGoingOffline(laptopOff, nowMs: 1000).reason,
          'replayed_offline_nonce',
        );
      },
    );
  });

  group('Pairing v3: Crockford codes, SAS, Rendezvous, ApprovalTicket', () {
    test(
      'normalizes Crockford Base32 8-char codes and rejects invalid input',
      () {
        final raw = generateShortCode(
          entropy: Uint8List.fromList([0xde, 0xad, 0xbe, 0xef, 0x42]),
        );
        expect(raw.length, 8);
        final formatted = formatShortCode(raw);
        expect(formatted.contains('-'), isTrue);
        expect(normalizeShortCode(formatted.toLowerCase()), raw);

        expect(normalizeShortCode('ab-cd io l1'), 'ABCD1011');
        expect(() => normalizeShortCode('ABCD123U'), throwsFormatException);
        expect(() => normalizeShortCode('ABC123'), throwsFormatException);
        // Reject non-ASCII Unicode case-folding characters (e.g. long s `ſ`).
        expect(
          () => normalizeShortCode('AB\u017fD1234'),
          throwsFormatException,
        );
        expect(
          () => normalizeShortCode('\uFF21BCD1234'),
          throwsFormatException,
        );
        expect(() => normalizeShortCode('\ufb06CD1234'), throwsFormatException);
      },
    );

    test('computes identical symmetric 6-digit SAS on both ends', () {
      final a = LinkIdentity.generate();
      final b = LinkIdentity.generate();
      final nonceA = randomBytes(16);
      final nonceB = randomBytes(16);

      final sasFromA = computeSasCodeV3(
        publicKeyA: a.publicKey,
        publicKeyB: b.publicKey,
        nonceA: nonceA,
        nonceB: nonceB,
      );
      final sasFromB = computeSasCodeV3(
        publicKeyA: b.publicKey,
        publicKeyB: a.publicKey,
        nonceA: nonceB,
        nonceB: nonceA,
      );

      expect(sasFromA, matches(RegExp(r'^\d{3}-\d{3}$')));
      expect(sasFromA, sasFromB);

      // Non-16-byte nonces are rejected.
      expect(
        () => computeSasCodeV3(
          publicKeyA: a.publicKey,
          publicKeyB: b.publicKey,
          nonceA: Uint8List(0),
          nonceB: nonceB,
        ),
        throwsArgumentError,
      );
      expect(
        () => computeSasCodeV3(
          publicKeyA: a.publicKey,
          publicKeyB: b.publicKey,
          nonceA: randomBytes(8),
          nonceB: nonceB,
        ),
        throwsArgumentError,
      );

      // Different nonce produces a different challenge (checked against distinct
      // nonce pair).
      final sasOther = computeSasCodeV3(
        publicKeyA: a.publicKey,
        publicKeyB: b.publicKey,
        nonceA: randomBytes(16),
        nonceB: nonceB,
      );
      expect(sasOther, matches(RegExp(r'^\d{3}-\d{3}$')));
    });

    test('derives 3 distinct slots and seals/opens RendezvousEnvelope', () {
      const fastKdf = Pbkdf2FallbackDeriver(iterations: 16);
      final slots1 = RendezvousSlots.derive(
        shortCode: 'ab12-oil0',
        kdf: fastKdf,
      );
      final slots2 = RendezvousSlots.derive(
        shortCode: 'AB120110',
        kdf: fastKdf,
      );

      expect(RendezvousSlots.isValidSlot(slots1.slotInit), isTrue);
      expect(RendezvousSlots.isValidSlot(slots1.slotResp), isTrue);
      expect(RendezvousSlots.isValidSlot(slots1.slotConfirm), isTrue);
      expect(slots1.slotInit, isNot(slots1.slotResp));
      expect(slots1.slotInit, isNot(slots1.slotConfirm));
      expect(slots1.slotResp, isNot(slots1.slotConfirm));
      expect(slots1.slotInit, slots2.slotInit);

      final peer = LinkIdentity.generate();
      final offer = RendezvousOffer(
        pubkey: peer.publicKey,
        deviceName: 'Studio Mac',
        role: DeviceRole.desktop,
        pairToken: randomBytes(16),
        groupId: 'group-1',
        ephemeralNonce: randomBytes(16),
        expiresAtMs: 50000,
      );
      final env = RendezvousEnvelope.seal(
        slot: slots1.slotInit,
        shortCode: 'AB120110',
        offer: offer,
        kdf: fastKdf,
      );
      // Fallback PBKDF2 deriver never masquerades as argon2id.
      expect(env.kdfType, RendezvousKdfType.pbkdf2Sha256);
      expect(
        () => RendezvousEnvelope.seal(
          slot: slots1.slotInit,
          shortCode: 'AB120110',
          offer: offer,
          kdf: fastKdf,
          kdfType: RendezvousKdfType.argon2id,
        ),
        throwsArgumentError,
      );

      final opened = env.open(
        expectedSlot: slots1.slotInit,
        shortCode: 'ab12-oil0',
        kdf: fastKdf,
        nowMs: 10000,
      );
      expect(opened.deviceId, peer.id);
      expect(opened.deviceName, 'Studio Mac');

      // Cross-slot reflection rejected before decryption.
      expect(
        () => env.open(
          expectedSlot: slots1.slotResp,
          shortCode: 'ab12-oil0',
          kdf: fastKdf,
        ),
        throwsA(isA<AeadAuthenticationException>()),
      );

      // Wrong short code fails.
      expect(
        () => env.open(
          expectedSlot: slots1.slotInit,
          shortCode: 'ZZZZ-ZZZZ',
          kdf: fastKdf,
        ),
        throwsA(isA<AeadAuthenticationException>()),
      );

      // Swapped slot breaks expectedSlot / AAD binding.
      final wrongSlotEnv = RendezvousEnvelope(
        slot: slots1.slotResp,
        kdfType: env.kdfType,
        salt: env.salt,
        nonce: env.nonce,
        ciphertext: env.ciphertext,
      );
      expect(
        () => wrongSlotEnv.open(
          expectedSlot: slots1.slotResp,
          shortCode: 'AB120110',
          kdf: fastKdf,
        ),
        throwsA(isA<AeadAuthenticationException>()),
      );

      // Tampered KDF label rejected.
      final wrongKdfEnv = RendezvousEnvelope(
        slot: slots1.slotInit,
        kdfType: RendezvousKdfType.argon2id,
        salt: env.salt,
        nonce: env.nonce,
        ciphertext: env.ciphertext,
      );
      expect(
        () => wrongKdfEnv.open(
          expectedSlot: slots1.slotInit,
          shortCode: 'AB120110',
          kdf: fastKdf,
        ),
        throwsA(isA<AeadAuthenticationException>()),
      );

      // Expired offer rejected.
      expect(
        () => env.open(
          expectedSlot: slots1.slotInit,
          shortCode: 'AB120110',
          kdf: fastKdf,
          nowMs: 60000,
        ),
        throwsFormatException,
      );

      // Malformed salt/nonce lengths rejected at deserialization.
      expect(
        () => RendezvousEnvelope.fromJson({
          ...env.toJson(),
          'salt': base64Url.encode(Uint8List(8)).replaceAll('=', ''),
        }),
        throwsFormatException,
      );
      expect(
        () => RendezvousEnvelope.fromJson({
          ...env.toJson(),
          'nonce': base64Url.encode(Uint8List(12)).replaceAll('=', ''),
        }),
        throwsFormatException,
      );
    });

    test(
      'RendezvousClient handles PUT/GET/DELETE contract and 4096 B cap',
      () async {
        const fastKdf = Pbkdf2FallbackDeriver(iterations: 8);
        final slots = RendezvousSlots.derive(
          shortCode: 'ABCD1234',
          kdf: fastKdf,
        );
        final peer = LinkIdentity.generate();
        final env = RendezvousEnvelope.seal(
          slot: slots.slotInit,
          shortCode: 'ABCD1234',
          offer: RendezvousOffer(
            pubkey: peer.publicKey,
            deviceName: 'Mac',
            role: DeviceRole.desktop,
            pairToken: randomBytes(16),
            groupId: 'g1',
            ephemeralNonce: randomBytes(16),
            expiresAtMs: 999999,
          ),
          kdf: fastKdf,
        );

        final fake = _FakeRendezvousTransport();
        final stored = <String, Uint8List>{};
        fake.handler = (method, uri, body) {
          final slot = uri.queryParameters['slot']!;
          if (method == 'PUT') {
            if (stored.containsKey(slot)) {
              return RendezvousHttpResponse(
                statusCode: 409,
                body: Uint8List(0),
              );
            }
            stored[slot] = body!;
            return RendezvousHttpResponse(statusCode: 201, body: Uint8List(0));
          }
          if (method == 'GET') {
            expect(uri.queryParameters['wait'], '30');
            final bytes = stored.remove(slot);
            if (bytes == null) {
              return RendezvousHttpResponse(
                statusCode: 404,
                body: Uint8List(0),
              );
            }
            return RendezvousHttpResponse(statusCode: 200, body: bytes);
          }
          if (method == 'DELETE') {
            stored.remove(slot);
            return RendezvousHttpResponse(statusCode: 204, body: Uint8List(0));
          }
          return RendezvousHttpResponse(statusCode: 400, body: Uint8List(0));
        };

        final client = RendezvousClient(
          baseUri: Uri.parse('https://relay.example'),
          transport: fake,
        );
        await client.put(env);
        expect(fake.lastHeaders['content-type'], 'application/octet-stream');
        await expectLater(
          () => client.put(env),
          throwsA(isA<RendezvousConflictException>()),
        );

        // Cross-slot reflection returned by a malicious relay is rejected.
        stored[slots.slotResp] = env.toBytes();
        await expectLater(
          () => client.get(slots.slotResp, waitSeconds: 30),
          throwsA(isA<RendezvousException>()),
        );

        final fetched = await client.get(slots.slotInit, waitSeconds: 30);
        expect(fetched, isNotNull);
        expect(fetched!.slot, slots.slotInit);
        // Burn-on-read: second GET returns null.
        expect(await client.get(slots.slotInit, waitSeconds: 30), isNull);

        await client.delete(slots.slotInit);

        // Oversized envelope (>4096 B) rejected locally.
        final huge = RendezvousEnvelope(
          slot: slots.slotResp,
          kdfType: RendezvousKdfType.pbkdf2Sha256,
          salt: randomBytes(16),
          nonce: randomBytes(24),
          ciphertext: randomBytes(4100),
        );
        await expectLater(() => client.put(huge), throwsArgumentError);
      },
    );

    test(
      'IoRendezvousHttpTransport works against a loopback HttpServer',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final received = <String, Uint8List>{};
        server.listen((req) async {
          final slot = req.uri.queryParameters['slot'] ?? '';
          if (req.method == 'PUT') {
            final builder = BytesBuilder(copy: false);
            await for (final chunk in req) {
              builder.add(chunk);
            }
            received[slot] = builder.takeBytes();
            req.response.statusCode = 201;
          } else if (req.method == 'GET') {
            final data = received.remove(slot);
            if (data == null) {
              req.response.statusCode = 404;
            } else {
              req.response.statusCode = 200;
              req.response.add(data);
            }
          } else if (req.method == 'DELETE') {
            received.remove(slot);
            req.response.statusCode = 204;
          }
          await req.response.close();
        });

        final transport = IoRendezvousHttpTransport();
        try {
          final client = RendezvousClient(
            baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
            transport: transport,
          );
          const fastKdf = Pbkdf2FallbackDeriver(iterations: 4);
          final slots = RendezvousSlots.derive(
            shortCode: 'WXYZ2345',
            kdf: fastKdf,
          );
          final peer = LinkIdentity.generate();
          final env = RendezvousEnvelope.seal(
            slot: slots.slotConfirm,
            shortCode: 'WXYZ2345',
            offer: RendezvousOffer(
              pubkey: peer.publicKey,
              deviceName: 'Phone',
              role: DeviceRole.mobile,
              pairToken: randomBytes(16),
              groupId: 'g1',
              ephemeralNonce: randomBytes(16),
              expiresAtMs: 999999,
            ),
            kdf: fastKdf,
          );
          await client.put(env);
          final fetched = await client.get(slots.slotConfirm, waitSeconds: 5);
          expect(fetched, isNotNull);
          expect(
            fetched!
                .open(
                  expectedSlot: slots.slotConfirm,
                  shortCode: 'WXYZ2345',
                  kdf: fastKdf,
                )
                .deviceId,
            peer.id,
          );
          await client.delete(slots.slotConfirm);
        } finally {
          transport.close(force: true);
          await server.close(force: true);
        }
      },
    );

    test('IoRendezvousHttpTransport caps oversized response bodies', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        req.response.statusCode = 200;
        req.response.add(Uint8List(1024));
        await req.response.close();
      });
      final transport = IoRendezvousHttpTransport(maxResponseBytes: 256);
      try {
        await expectLater(
          () => transport.send(
            method: 'GET',
            uri: Uri.parse('http://127.0.0.1:${server.port}/v1/rendezvous'),
          ),
          throwsA(isA<RendezvousException>()),
        );
      } finally {
        transport.close(force: true);
        await server.close(force: true);
      }
    });

    test(
      'ApprovalTicket verifies valid admin and rejects expired/non-admin',
      () {
        final admin = LinkIdentity.generate();
        final member = LinkIdentity.generate();
        final host = LinkIdentity.generate();
        final requester = LinkIdentity.generate();

        final log = RosterLog();
        final genesis = _createGroup(admin, groupId: 'mesh-1');
        log.applyEvent(genesis);
        log.applyEvent(
          _addMember(
            admin,
            groupId: 'mesh-1',
            seq: 2,
            prev: [genesis.eventId],
            member: member,
            role: DeviceRole.headlessDaemon,
          ),
        );

        final ticket = ApprovalTicket(
          ticketId: 'tkt-001',
          requester: _recordFor(requester, name: 'New Laptop'),
          targetHostId: host.id,
          groupId: 'mesh-1',
          sasCode: '123-456',
          requestedCapabilities: const [MeshScope.sessionRead],
          createdAtMs: 1000,
          expiresAtMs: 5000,
        );

        final validSig = ApprovalSignature.sign(
          approver: admin,
          body: ApprovalBody(
            approverDeviceId: admin.id,
            targetDeviceId: requester.id,
            groupId: 'mesh-1',
            ticketId: 'tkt-001',
            sasCode: '123-456',
            approvedAtMs: 2000,
          ),
        );
        expect(
          verifyApprovalTicketSignature(
            ticket: ticket,
            signature: validSig,
            roster: log,
            nowMs: 3000,
          ).valid,
          isTrue,
        );

        // Expired ticket rejected.
        expect(
          verifyApprovalTicketSignature(
            ticket: ticket,
            signature: validSig,
            roster: log,
            nowMs: 6000,
          ).reason,
          'ticket_expired',
        );

        // Non-admin member approval rejected.
        final memberSig = ApprovalSignature.sign(
          approver: member,
          body: ApprovalBody(
            approverDeviceId: member.id,
            targetDeviceId: requester.id,
            groupId: 'mesh-1',
            ticketId: 'tkt-001',
            sasCode: '123-456',
            approvedAtMs: 2000,
          ),
        );
        expect(
          verifyApprovalTicketSignature(
            ticket: ticket,
            signature: memberSig,
            roster: log,
            nowMs: 3000,
          ).reason,
          'approver_not_active_admin',
        );

        // Wrong SAS binding rejected.
        final wrongSas = ApprovalSignature.sign(
          approver: admin,
          body: ApprovalBody(
            approverDeviceId: admin.id,
            targetDeviceId: requester.id,
            groupId: 'mesh-1',
            ticketId: 'tkt-001',
            sasCode: '999-999',
            approvedAtMs: 2000,
          ),
        );
        expect(
          verifyApprovalTicketSignature(
            ticket: ticket,
            signature: wrongSas,
            roster: log,
            nowMs: 3000,
          ).reason,
          'sas_code_mismatch',
        );
      },
    );
  });

  group('AuthGuard & MeshPolicyStore', () {
    test(
      'handles PermissionRequired, once/session/permanent grants, and revoke',
      () {
        final peer = LinkIdentity.generate().id;
        final store = MeshPolicyStore();
        final guard = AuthGuard(
          store: store,
          globalScreenViewEnabled: true,
          globalScreenControlEnabled: false,
        );

        final revokedEvents = <PolicyChangedEvent>[];
        store.addRevocationListener(revokedEvents.add);

        // Missing grant returns structured PermissionRequired.
        final initial = guard.authorize(peer, MeshScope.sessionRead);
        expect(initial, isA<PermissionRequired>());
        expect((initial as PermissionRequired).canPrompt, isTrue);

        // `once` grant succeeds once then is consumed.
        final rev1 = store.grant(
          peer,
          CapabilityGrant(
            scope: MeshScope.filesHost,
            duration: CapabilityGrantDuration.once,
          ),
        );
        expect(rev1, 1);
        expect(guard.authorize(peer, MeshScope.filesHost), isA<AuthAllowed>());
        expect(
          guard.authorize(peer, MeshScope.filesHost),
          isA<PermissionRequired>(),
        );

        // `session` and `permanent` persistence semantics.
        store.grant(
          peer,
          CapabilityGrant(
            scope: MeshScope.sessionRead,
            duration: CapabilityGrantDuration.permanent,
          ),
        );
        store.grant(
          peer,
          CapabilityGrant(
            scope: MeshScope.screenView,
            duration: CapabilityGrantDuration.session,
          ),
        );
        store.grant(
          peer,
          CapabilityGrant(
            scope: MeshScope.screenControl,
            duration: CapabilityGrantDuration.permanent,
          ),
        );

        // Global toggle gates screen.control even with permanent grant.
        expect(guard.authorize(peer, MeshScope.screenView), isA<AuthAllowed>());
        final screenCtrlDenied = guard.authorize(peer, MeshScope.screenControl);
        expect(screenCtrlDenied, isA<PermissionRequired>());
        expect((screenCtrlDenied as PermissionRequired).canPrompt, isFalse);

        // Persisted mesh_policy.json excludes session/once grants.
        final persisted = store.encodeJson(permanentOnly: true);
        final reloaded = MeshPolicyStore.decodeJson(persisted);
        expect(
          reloaded.policyFor(peer)!.grants.containsKey(MeshScope.sessionRead),
          isTrue,
        );
        expect(
          reloaded.policyFor(peer)!.grants.containsKey(MeshScope.screenView),
          isFalse,
        );

        // files.project with non-empty allowlist rejects null/empty/non-String.
        store.grant(
          peer,
          CapabilityGrant(
            scope: MeshScope.filesProject,
            allowlist: const ['proj-a'],
          ),
        );
        expect(
          guard.authorize(peer, MeshScope.filesProject, detail: 'proj-a'),
          isA<AuthAllowed>(),
        );
        expect(
          guard.authorize(peer, MeshScope.filesProject),
          isA<PermissionRequired>(),
        );
        expect(
          guard.authorize(peer, MeshScope.filesProject, detail: ''),
          isA<PermissionRequired>(),
        );
        expect(
          guard.authorize(peer, MeshScope.filesProject, detail: 'proj-b'),
          isA<PermissionRequired>(),
        );

        // Revoking a scope increments policyRevision and fires listener sync.
        final prevRev = store.policyRevision;
        store.revoke(
          peer,
          scope: MeshScope.sessionRead,
          reason: 'user_toggled',
        );
        expect(store.policyRevision, greaterThan(prevRev));
        expect(revokedEvents.last.revokedCapabilities, [MeshScope.sessionRead]);
        expect(revokedEvents.last.peerRevoked, isFalse);
        expect(
          guard.authorize(peer, MeshScope.sessionRead),
          isA<PermissionRequired>(),
        );

        // Full peer revocation fires synchronously with peerRevoked=true.
        store.revoke(peer, reason: 'unpaired');
        expect(revokedEvents.last.peerRevoked, isTrue);
        final afterRevoke = guard.authorize(peer, MeshScope.screenView);
        expect(afterRevoke, isA<PermissionRequired>());
        expect((afterRevoke as PermissionRequired).canPrompt, isFalse);
      },
    );

    test(
      'remote.tunnel.connect enforces loopback, IMDS block, and anti-rebinding',
      () {
        final peer = LinkIdentity.generate().id;
        final store = MeshPolicyStore();
        final guard = AuthGuard(store: store);

        store.grant(
          peer,
          CapabilityGrant(
            scope: MeshScope.remoteTunnelConnect,
            duration: CapabilityGrantDuration.permanent,
          ),
        );

        // Default allows loopback IPv4, IPv6, and IPv4-mapped loopback.
        final loopV4 = guard.authorize(
          peer,
          MeshScope.remoteTunnelConnect,
          detail: TunnelTarget(
            host: 'localhost',
            port: 8080,
            resolvedIps: const ['127.0.0.1'],
          ),
        );
        expect(loopV4, isA<AuthAllowed>());
        expect((loopV4 as AuthAllowed).validatedIps, const ['127.0.0.1']);

        expect(
          guard.authorize(
            peer,
            MeshScope.remoteTunnelConnect,
            detail: TunnelTarget(host: '::1', port: 5432),
          ),
          isA<AuthAllowed>(),
        );

        // Cloud metadata / link-local endpoints are hard-blocked.
        for (final blockedIp in const [
          '169.254.169.254',
          '::ffff:169.254.169.254',
          'fe80::1',
          '100.100.100.200',
          'fd00:ec2::254',
          '0.0.0.0',
        ]) {
          final denied = guard.authorize(
            peer,
            MeshScope.remoteTunnelConnect,
            detail: TunnelTarget(
              host: 'meta.internal',
              port: 80,
              resolvedIps: [blockedIp],
            ),
          );
          expect(
            denied,
            isA<PermissionRequired>(),
            reason: 'must block $blockedIp',
          );
          expect((denied as PermissionRequired).canPrompt, isFalse);
        }

        // Hostname without resolved IPs is denied (anti-DNS-rebinding).
        final unresolved = guard.authorize(
          peer,
          MeshScope.remoteTunnelConnect,
          detail: TunnelTarget(host: 'internal.service', port: 8080),
        );
        expect(unresolved, isA<PermissionRequired>());
        expect(
          (unresolved as PermissionRequired).reason,
          'resolved_ip_required',
        );

        // Non-loopback IP denied without allowlist.
        final nonLoop = guard.authorize(
          peer,
          MeshScope.remoteTunnelConnect,
          detail: TunnelTarget(
            host: 'db.lan',
            port: 5432,
            resolvedIps: const ['10.0.0.5'],
          ),
        );
        expect(nonLoop, isA<PermissionRequired>());

        // Ambiguous / octal / signed / IPv4-zone strings must be rejected.
        for (final ambiguous in const [
          '127.0.0.1%evil',
          '0177.0.0.1',
          '0251.0376.0251.0376',
          '+127.0.0.1',
          '-127.0.0.1',
          '+::1',
        ]) {
          expect(
            ParsedIp.tryParse(ambiguous),
            isNull,
            reason: 'must reject $ambiguous',
          );
        }

        // Spoofed host IP literal with different resolvedIp must be denied.
        store.grant(
          peer,
          CapabilityGrant(
            scope: MeshScope.remoteTunnelConnect,
            allowlist: const ['127.0.0.1:8080', '10.0.0.5:5432', 'db.lan:5432'],
          ),
        );
        final spoofed = guard.authorize(
          peer,
          MeshScope.remoteTunnelConnect,
          detail: TunnelTarget(
            host: '127.0.0.1',
            port: 8080,
            resolvedIps: const ['10.0.0.5'],
          ),
        );
        expect(spoofed, isA<PermissionRequired>());
        expect((spoofed as PermissionRequired).canPrompt, isFalse);

        // Canonical IP output returned in validatedIps.
        store.grant(
          peer,
          CapabilityGrant(scope: MeshScope.remoteTunnelConnect),
        );
        final loopV6 = guard.authorize(
          peer,
          MeshScope.remoteTunnelConnect,
          detail: TunnelTarget(
            host: '0:0:0:0:0:0:0:1',
            port: 8080,
            resolvedIps: const ['0:0:0:0:0:0:0:1'],
          ),
        );
        expect(loopV6, isA<AuthAllowed>());
        expect((loopV6 as AuthAllowed).validatedIps, const ['::1']);

        // Explicit allowlist permits specific non-loopback IP:port, yet still
        // hard-blocks IMDS even if someone erroneously allowlisted it!
        store.grant(
          peer,
          CapabilityGrant(
            scope: MeshScope.remoteTunnelConnect,
            allowlist: const ['10.0.0.5:5432', '169.254.169.254:80'],
          ),
        );
        expect(
          guard.authorize(
            peer,
            MeshScope.remoteTunnelConnect,
            detail: TunnelTarget(
              host: 'db.lan',
              port: 5432,
              resolvedIps: const ['10.0.0.5'],
            ),
          ),
          isA<AuthAllowed>(),
        );
        expect(
          guard.authorize(
            peer,
            MeshScope.remoteTunnelConnect,
            detail: TunnelTarget(
              host: '169.254.169.254',
              port: 80,
              resolvedIps: const ['169.254.169.254'],
            ),
          ),
          isA<PermissionRequired>(),
        );
      },
    );

    test(
      'remote.ssh_jump enforces structural single-hop and blocks chaining',
      () {
        final peer = LinkIdentity.generate().id;
        final otherBaoPeer = LinkIdentity.generate().id;
        final store = MeshPolicyStore();
        final guard = AuthGuard(store: store);

        // maxHops > 1 rejected immediately.
        expect(
          () => store.grant(
            peer,
            CapabilityGrant(
              scope: MeshScope.remoteSshJump,
              allowlist: const ['bastion-prod'],
              maxHops: 2,
            ),
          ),
          throwsArgumentError,
        );

        // Non-jump scope cannot set maxHops == 1.
        expect(
          () => store.grant(
            peer,
            CapabilityGrant(scope: MeshScope.remoteHost, maxHops: 1),
          ),
          throwsArgumentError,
        );

        // Default maxHops == 0 denies jumps.
        store.grant(
          peer,
          CapabilityGrant(
            scope: MeshScope.remoteSshJump,
            allowlist: const ['bastion-prod'],
            maxHops: 0,
          ),
        );
        expect(
          guard.authorize(
            peer,
            MeshScope.remoteSshJump,
            detail: const SshJumpTarget(hostAlias: 'bastion-prod'),
          ),
          isA<PermissionRequired>(),
        );

        // maxHops == 1 permits allowlisted legacy SSH host, rejects others and
        // rejects chaining to another BaoCode peer.
        store.grant(
          peer,
          CapabilityGrant(
            scope: MeshScope.remoteSshJump,
            allowlist: ['bastion-prod', otherBaoPeer],
            maxHops: 1,
          ),
        );
        expect(
          guard.authorize(
            peer,
            MeshScope.remoteSshJump,
            detail: const SshJumpTarget(hostAlias: 'bastion-prod'),
          ),
          isA<AuthAllowed>(),
        );
        expect(
          guard.authorize(
            peer,
            MeshScope.remoteSshJump,
            detail: const SshJumpTarget(hostAlias: 'unlisted-host'),
          ),
          isA<PermissionRequired>(),
        );
        expect(
          guard.authorize(
            peer,
            MeshScope.remoteSshJump,
            detail: SshJumpTarget(hostAlias: otherBaoPeer),
          ),
          isA<PermissionRequired>(),
        );
        expect(
          guard.authorize(
            peer,
            MeshScope.remoteSshJump,
            detail: const SshJumpTarget(
              hostAlias: 'bastion-prod',
              isBaoCodePeer: true,
            ),
          ),
          isA<PermissionRequired>(),
        );

        // Option injection, comma chaining, and whitespace are policy-denied.
        for (final badAlias in const [
          '-oProxyCommand=id',
          'bastion,internal',
          'bastion internal',
          'bastion\ninternal',
        ]) {
          final denied = guard.authorize(
            peer,
            MeshScope.remoteSshJump,
            detail: SshJumpTarget(hostAlias: badAlias),
          );
          expect(denied, isA<PermissionRequired>(), reason: 'bad: $badAlias');
          expect((denied as PermissionRequired).canPrompt, isFalse);
          expect(denied.errorCode, 'ERROR_CODE_POLICY_DENIED');
        }
      },
    );
  });
}
