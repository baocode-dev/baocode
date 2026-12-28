/// Domain-separated Ed25519 [SignedEnvelope], decentralized causal [RosterLog]
/// DAG, and anti-replay [PresenceTracker] (#1130, docs/protocol-v3.md §8).
library;

import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:pinenacl/digests.dart';
import 'package:pinenacl/ed25519.dart' show Signature, SigningKey, VerifyKey;

import '../identity.dart';
import 'device_record.dart';

/// Frozen domain-separation prefixes for Mesh Ed25519 envelopes.
const String meshDomainRosterEvent = 'baocode/roster-event/v1';
const String meshDomainPresenceBeacon = 'baocode/presence-beacon/v1';
const String meshDomainGoingOffline = 'baocode/going-offline/v1';
const String meshDomainApprovalSig = 'baocode/approval-sig/v1';

/// Encodes lowercase hexadecimal string for [bytes].
String bytesToHex(Uint8List bytes) {
  final buffer = StringBuffer();
  for (final byte in bytes) {
    buffer.write(byte.toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

/// Decodes an even-length hex string into bytes.
///
/// Throws [FormatException] for odd lengths or invalid characters.
Uint8List hexToBytes(String hex) {
  final clean = hex.trim().toLowerCase();
  if (clean.length.isOdd) {
    throw FormatException('Hex string must have even length', hex);
  }
  final out = Uint8List(clean.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    final byte = int.tryParse(clean.substring(i * 2, i * 2 + 2), radix: 16);
    if (byte == null) {
      throw FormatException('Invalid hex character', hex);
    }
    out[i] = byte;
  }
  return out;
}

/// Builds the canonical domain-separated signing/hashing input:
/// `utf8(domain) || u32_be(len(body)) || body`.
Uint8List domainSeparatedInput(String domain, Uint8List body) {
  final domainBytes = utf8.encode(domain);
  final len = body.length;
  final out = Uint8List(domainBytes.length + 4 + len);
  out.setRange(0, domainBytes.length, domainBytes);
  final lenOffset = domainBytes.length;
  out[lenOffset] = (len >>> 24) & 0xff;
  out[lenOffset + 1] = (len >>> 16) & 0xff;
  out[lenOffset + 2] = (len >>> 8) & 0xff;
  out[lenOffset + 3] = len & 0xff;
  out.setRange(lenOffset + 4, lenOffset + 4 + len, body);
  return out;
}

/// Computes the deterministic SHA-256 `event_id` over an opaque roster body:
/// `SHA256("baocode/roster-event/v1" || u32_be(len(body)) || body)`.
Uint8List computeRosterEventIdBytes(Uint8List body) =>
    Hash.sha256(domainSeparatedInput(meshDomainRosterEvent, body));

/// Lowercase 64-character hex form of [computeRosterEventIdBytes].
String computeRosterEventId(Uint8List body) =>
    bytesToHex(computeRosterEventIdBytes(body));

/// Cross-language deterministic Ed25519 envelope wrapping opaque [body] bytes.
///
/// Receivers verify [body] verbatim without re-serialization to prevent
/// canonicalization drift across languages or serializer versions.
class SignedEnvelope {
  SignedEnvelope({
    required this.domain,
    required Uint8List signerId,
    required Uint8List body,
    required Uint8List sig,
  }) : signerId = Uint8List.fromList(signerId),
       body = Uint8List.fromList(body),
       sig = Uint8List.fromList(sig);

  /// Signs [body] under [domain] using [identity]'s Ed25519 secret key.
  factory SignedEnvelope.sign({
    required String domain,
    required LinkIdentity identity,
    required Uint8List body,
  }) {
    final signingKey = SigningKey.fromSeed(identity.privateKey);
    final input = domainSeparatedInput(domain, body);
    final signature = signingKey.sign(input).signature;
    return SignedEnvelope(
      domain: domain,
      signerId: identity.publicKey,
      body: body,
      sig: Uint8List.fromList(signature),
    );
  }

  factory SignedEnvelope.fromJson(Map<String, Object?> json) {
    final domain = json['domain'];
    final signer = json['signer_id'];
    final body = json['body'];
    final sig = json['sig'];
    if (domain is! String ||
        signer is! String ||
        body is! String ||
        sig is! String) {
      throw const FormatException('Malformed SignedEnvelope JSON');
    }
    return SignedEnvelope(
      domain: domain,
      signerId: decodeKey(signer),
      body: decodeKey(body),
      sig: decodeKey(sig),
    );
  }

  final String domain;

  /// 32-byte raw Ed25519 public key of the signer.
  final Uint8List signerId;

  /// Opaque payload bytes verified verbatim.
  final Uint8List body;

  /// 64-byte Ed25519 signature.
  final Uint8List sig;

  /// Canonical 64-character lowercase hex device ID of [signerId].
  String get signerDeviceId => deviceIdOf(signerId);

  /// Verifies that [domain] matches [expectedDomain], key/signature lengths are
  /// exact, and the Ed25519 signature is valid over the domain-separated input.
  bool verify({required String expectedDomain}) {
    if (domain != expectedDomain) return false;
    if (signerId.length != 32 || sig.length != 64) return false;
    try {
      final verifier = VerifyKey(signerId);
      final input = domainSeparatedInput(domain, body);
      return verifier.verify(signature: Signature(sig), message: input);
    } on Object {
      return false;
    }
  }

  Map<String, Object?> toJson() => {
    'domain': domain,
    'signer_id': encodeKey(signerId),
    'body': encodeKey(body),
    'sig': encodeKey(sig),
  };
}

/// Operations supported in the causal Mesh roster DAG.
enum RosterOpType {
  groupCreate('group_create'),
  memberAdd('member_add'),
  memberRevoke('member_revoke'),
  updateRoutes('update_routes');

  const RosterOpType(this.wireName);

  final String wireName;

  static RosterOpType? fromWireName(String? value) {
    for (final op in values) {
      if (op.wireName == value) return op;
    }
    return null;
  }
}

/// Reason attached to a graceful [GoingOfflineNotice].
enum OfflineReason {
  sleep('sleep'),
  quit('quit'),
  restarting('restarting'),
  networkLost('network_lost');

  const OfflineReason(this.wireName);

  final String wireName;

  static OfflineReason? fromWireName(String? value) {
    for (final reason in values) {
      if (reason.wireName == value) return reason;
    }
    return null;
  }
}

/// Decoded payload of an [ApprovalSignature] signed under
/// [meshDomainApprovalSig].
class ApprovalBody {
  ApprovalBody({
    required String approverDeviceId,
    required String targetDeviceId,
    required this.groupId,
    required this.ticketId,
    required this.sasCode,
    required this.approvedAtMs,
  }) : approverDeviceId = normalizeDeviceId(approverDeviceId),
       targetDeviceId = normalizeDeviceId(targetDeviceId);

  factory ApprovalBody.fromBytes(Uint8List bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('ApprovalBody must be a JSON object');
    }
    return ApprovalBody.fromJson(decoded);
  }

  factory ApprovalBody.fromJson(Map<String, Object?> json) => ApprovalBody(
    approverDeviceId: json['approver_device_id'] as String? ?? '',
    targetDeviceId: json['target_device_id'] as String? ?? '',
    groupId: json['group_id'] as String? ?? '',
    ticketId: json['ticket_id'] as String? ?? '',
    sasCode: json['sas_code'] as String? ?? '',
    approvedAtMs: (json['approved_at_ms'] as num?)?.toInt() ?? 0,
  );

  final String approverDeviceId;
  final String targetDeviceId;
  final String groupId;
  final String ticketId;
  final String sasCode;
  final int approvedAtMs;

  Map<String, Object?> toJson() => {
    'approver_device_id': approverDeviceId,
    'target_device_id': targetDeviceId,
    'group_id': groupId,
    'ticket_id': ticketId,
    'sas_code': sasCode,
    'approved_at_ms': approvedAtMs,
  };

  Uint8List toBytes() => Uint8List.fromList(utf8.encode(jsonEncode(toJson())));
}

/// Proof that an active group admin explicitly approved adding a device.
class ApprovalSignature {
  const ApprovalSignature(this.envelope);

  factory ApprovalSignature.sign({
    required LinkIdentity approver,
    required ApprovalBody body,
  }) {
    if (body.approverDeviceId != approver.id) {
      throw ArgumentError('ApprovalBody.approverDeviceId must match signer');
    }
    return ApprovalSignature(
      SignedEnvelope.sign(
        domain: meshDomainApprovalSig,
        identity: approver,
        body: body.toBytes(),
      ),
    );
  }

  factory ApprovalSignature.fromJson(Map<String, Object?> json) {
    final envJson = json['envelope'];
    if (envJson is! Map<String, Object?>) {
      throw const FormatException('ApprovalSignature missing envelope');
    }
    return ApprovalSignature(SignedEnvelope.fromJson(envJson));
  }

  final SignedEnvelope envelope;

  /// Verifies the domain-separated signature and parses the body.
  /// Returns `null` if invalid or malformed.
  ApprovalBody? verifyAndDecode() {
    if (!envelope.verify(expectedDomain: meshDomainApprovalSig)) return null;
    try {
      final body = ApprovalBody.fromBytes(envelope.body);
      if (body.approverDeviceId != envelope.signerDeviceId) return null;
      return body;
    } on Object {
      return null;
    }
  }

  Map<String, Object?> toJson() => {'envelope': envelope.toJson()};
}

/// Payload for [RosterOpType.groupCreate].
class GroupCreateOp {
  const GroupCreateOp({required this.groupName, required this.creator});

  factory GroupCreateOp.fromJson(Map<String, Object?> json) {
    final creatorJson = json['creator'];
    if (creatorJson is! Map<String, Object?>) {
      throw const FormatException('GroupCreateOp missing creator');
    }
    return GroupCreateOp(
      groupName: json['group_name'] as String? ?? '',
      creator: DeviceRecord.fromJson(creatorJson),
    );
  }

  final String groupName;
  final DeviceRecord creator;

  Map<String, Object?> toJson() => {
    'group_name': groupName,
    'creator': creator.toJson(),
  };
}

/// Payload for [RosterOpType.memberAdd].
class MemberAddOp {
  const MemberAddOp({
    required this.member,
    this.governance,
    this.approvalProof,
  });

  factory MemberAddOp.fromJson(Map<String, Object?> json) {
    final memberJson = json['member'];
    if (memberJson is! Map<String, Object?>) {
      throw const FormatException('MemberAddOp missing member');
    }
    final govWire = json['governance'] as String?;
    final proofJson = json['approval_proof'];
    return MemberAddOp(
      member: DeviceRecord.fromJson(memberJson),
      governance: govWire == null ? null : GovernanceRole.fromWireName(govWire),
      approvalProof: proofJson is Map<String, Object?>
          ? ApprovalSignature.fromJson(proofJson)
          : null,
    );
  }

  final DeviceRecord member;

  /// Explicit governance override. When null, [defaultGovernanceForRole]
  /// applies (headless daemons default to [GovernanceRole.member]).
  final GovernanceRole? governance;

  final ApprovalSignature? approvalProof;

  Map<String, Object?> toJson() => {
    'member': member.toJson(),
    if (governance != null) 'governance': governance!.wireName,
    if (approvalProof != null) 'approval_proof': approvalProof!.toJson(),
  };
}

/// Payload for [RosterOpType.memberRevoke].
class MemberRevokeOp {
  MemberRevokeOp({required String targetDeviceId, this.reason = ''})
    : targetDeviceId = normalizeDeviceId(targetDeviceId);

  factory MemberRevokeOp.fromJson(Map<String, Object?> json) => MemberRevokeOp(
    targetDeviceId: json['target_device_id'] as String? ?? '',
    reason: json['reason'] as String? ?? '',
  );

  final String targetDeviceId;
  final String reason;

  Map<String, Object?> toJson() => {
    'target_device_id': targetDeviceId,
    'reason': reason,
  };
}

/// Self-signed payload for [RosterOpType.updateRoutes].
class MemberUpdateRoutesOp {
  MemberUpdateRoutesOp({required String deviceId, required this.routes})
    : deviceId = normalizeDeviceId(deviceId);

  factory MemberUpdateRoutesOp.fromJson(Map<String, Object?> json) {
    final routesJson = json['routes'];
    if (routesJson is! Map<String, Object?>) {
      throw const FormatException('MemberUpdateRoutesOp missing routes');
    }
    return MemberUpdateRoutesOp(
      deviceId: json['device_id'] as String? ?? '',
      routes: DeviceRoutes.fromJson(routesJson),
    );
  }

  final String deviceId;
  final DeviceRoutes routes;

  Map<String, Object?> toJson() => {
    'device_id': deviceId,
    'routes': routes.toJson(),
  };
}

/// Decoded body inside a [RosterEvent]'s [SignedEnvelope].
class RosterEventBody {
  RosterEventBody({
    required this.groupId,
    required this.seq,
    List<String> prevEventIds = const [],
    required this.tsMs,
    required String actorId,
    required this.opType,
    this.groupCreate,
    this.memberAdd,
    this.memberRevoke,
    this.updateRoutes,
  }) : prevEventIds = List.unmodifiable(
         List<String>.of(prevEventIds.map((e) => e.toLowerCase()))..sort(),
       ),
       actorId = normalizeDeviceId(actorId);

  factory RosterEventBody.fromBytes(Uint8List bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('RosterEventBody must be a JSON object');
    }
    return RosterEventBody.fromJson(decoded);
  }

  factory RosterEventBody.fromJson(Map<String, Object?> json) {
    final opWire = json['op_type'] as String?;
    final opType = RosterOpType.fromWireName(opWire);
    if (opType == null) {
      throw FormatException('Unknown RosterOpType: $opWire');
    }
    final prevRaw = json['prev_event_ids'];
    final prev = prevRaw is List
        ? [
            for (final item in prevRaw)
              if (item is String) item,
          ]
        : const <String>[];

    GroupCreateOp? groupCreate;
    MemberAddOp? memberAdd;
    MemberRevokeOp? memberRevoke;
    MemberUpdateRoutesOp? updateRoutes;

    final payload = json['op_payload'];
    if (payload is! Map<String, Object?>) {
      throw const FormatException('RosterEventBody missing op_payload');
    }
    switch (opType) {
      case RosterOpType.groupCreate:
        groupCreate = GroupCreateOp.fromJson(payload);
      case RosterOpType.memberAdd:
        memberAdd = MemberAddOp.fromJson(payload);
      case RosterOpType.memberRevoke:
        memberRevoke = MemberRevokeOp.fromJson(payload);
      case RosterOpType.updateRoutes:
        updateRoutes = MemberUpdateRoutesOp.fromJson(payload);
    }

    return RosterEventBody(
      groupId: json['group_id'] as String? ?? '',
      seq: (json['seq'] as num?)?.toInt() ?? 0,
      prevEventIds: prev,
      tsMs: (json['ts_ms'] as num?)?.toInt() ?? 0,
      actorId: json['actor_id'] as String? ?? '',
      opType: opType,
      groupCreate: groupCreate,
      memberAdd: memberAdd,
      memberRevoke: memberRevoke,
      updateRoutes: updateRoutes,
    );
  }

  final String groupId;
  final int seq;
  final List<String> prevEventIds;
  final int tsMs;
  final String actorId;
  final RosterOpType opType;
  final GroupCreateOp? groupCreate;
  final MemberAddOp? memberAdd;
  final MemberRevokeOp? memberRevoke;
  final MemberUpdateRoutesOp? updateRoutes;

  Map<String, Object?> toJson() => {
    'group_id': groupId,
    'seq': seq,
    'prev_event_ids': prevEventIds,
    'ts_ms': tsMs,
    'actor_id': actorId,
    'op_type': opType.wireName,
    'op_payload': switch (opType) {
      RosterOpType.groupCreate => groupCreate!.toJson(),
      RosterOpType.memberAdd => memberAdd!.toJson(),
      RosterOpType.memberRevoke => memberRevoke!.toJson(),
      RosterOpType.updateRoutes => updateRoutes!.toJson(),
    },
  };

  Uint8List toBytes() => Uint8List.fromList(utf8.encode(jsonEncode(toJson())));
}

/// One immutable signed node in the decentralized causal [RosterLog] DAG.
class RosterEvent {
  RosterEvent({required String eventId, required this.envelope})
    : eventId = eventId.toLowerCase();

  /// Signs [body] under [meshDomainRosterEvent] and computes its deterministic
  /// SHA-256 [eventId].
  factory RosterEvent.sign({
    required LinkIdentity identity,
    required RosterEventBody body,
  }) {
    if (body.actorId != identity.id) {
      throw ArgumentError('RosterEventBody.actorId must match signer identity');
    }
    final bytes = body.toBytes();
    final envelope = SignedEnvelope.sign(
      domain: meshDomainRosterEvent,
      identity: identity,
      body: bytes,
    );
    return RosterEvent(
      eventId: computeRosterEventId(bytes),
      envelope: envelope,
    );
  }

  factory RosterEvent.fromJson(Map<String, Object?> json) {
    final eventId = json['event_id'];
    final envJson = json['envelope'];
    if (eventId is! String || envJson is! Map<String, Object?>) {
      throw const FormatException('Malformed RosterEvent JSON');
    }
    return RosterEvent(
      eventId: eventId,
      envelope: SignedEnvelope.fromJson(envJson),
    );
  }

  final String eventId;
  final SignedEnvelope envelope;

  /// Verifies event ID digest and Ed25519 signature over opaque body bytes,
  /// returning the decoded [RosterEventBody] or `null` if invalid.
  RosterEventBody? verifyAndDecode() {
    if (!envelope.verify(expectedDomain: meshDomainRosterEvent)) return null;
    final expectedId = computeRosterEventId(envelope.body);
    if (eventId != expectedId) return null;
    try {
      final body = RosterEventBody.fromBytes(envelope.body);
      if (body.actorId != envelope.signerDeviceId) return null;
      return body;
    } on Object {
      return null;
    }
  }

  Map<String, Object?> toJson() => {
    'event_id': eventId,
    'envelope': envelope.toJson(),
  };
}

/// Recorded when two valid administrators (or concurrent admin-sponsored
/// branches) concurrently revoke each other.
class RosterConflict {
  const RosterConflict({
    required this.conflictId,
    required this.eventAId,
    required this.actorAId,
    required this.eventBId,
    required this.actorBId,
    required this.description,
    this.targetAId,
    this.targetBId,
    this.relatedDeviceIds = const {},
  });

  final String conflictId;
  final String eventAId;
  final String actorAId;
  final String eventBId;
  final String actorBId;
  final String description;
  final String? targetAId;
  final String? targetBId;
  final Set<String> relatedDeviceIds;

  /// Canonical device IDs representing the two competing admin sides for
  /// local arbitration.
  String get sideAAdminId => targetBId ?? actorAId;
  String get sideBAdminId => targetAId ?? actorBId;

  bool involves(String deviceId) =>
      actorAId == deviceId ||
      actorBId == deviceId ||
      targetAId == deviceId ||
      targetBId == deviceId ||
      relatedDeviceIds.contains(deviceId);
}

/// Result status returned by [RosterLog.applyEvent].
enum RosterApplyStatus { applied, duplicate, missingParents, rejected }

class RosterApplyResult {
  const RosterApplyResult({
    required this.status,
    this.reason,
    this.conflictHold = false,
  });

  final RosterApplyStatus status;
  final String? reason;
  final bool conflictHold;
}

/// Summary returned by [RosterLog.merge].
class RosterMergeResult {
  const RosterMergeResult({
    required this.applied,
    required this.duplicates,
    required this.rejected,
    required this.missingParents,
    required this.conflictHold,
  });

  final List<String> applied;
  final List<String> duplicates;
  final Map<String, String> rejected;
  final List<String> missingParents;
  final bool conflictHold;
}

/// Decentralized causal DAG roster log with Revoke-Wins tombstones, role-based
/// governance, and concurrent mutual-admin-revoke `conflictHold` protection.
class RosterLog {
  RosterLog({String? expectedGroupId}) : _groupId = expectedGroupId;

  String? _groupId;
  String _groupName = '';
  String? _genesisEventId;

  final Map<String, RosterEvent> _events = {};
  final Map<String, RosterEventBody> _bodies = {};

  /// Conflicts explicitly arbitrated locally: discarded losing event IDs and
  /// permanently tombstoned losing admin device IDs.
  final Set<String> _arbitratedDiscardedEvents = {};
  final Set<String> _arbitratedRevokedDevices = {};

  /// Derived state recomputed deterministically from the DAG.
  final Map<String, DeviceRecord> _members = {};
  final Set<String> _revokedDeviceIds = {};
  final List<RosterConflict> _pendingConflicts = [];
  final Set<String> _conflictingDeviceIds = {};
  final Set<String> _conflictingEventIds = {};
  final Map<String, Set<String>> _preConflictAncestorsByDevice = {};

  String? get groupId => _groupId;
  String get groupName => _groupName;
  bool get hasGenesis => _genesisEventId != null;

  /// Current causal DAG heads (sorted lexicographically for determinism).
  List<String> get headEventIds {
    final referenced = <String>{};
    for (final body in _bodies.values) {
      referenced.addAll(body.prevEventIds);
    }
    final heads = _events.keys.where((id) => !referenced.contains(id)).toList()
      ..sort();
    return List.unmodifiable(heads);
  }

  /// Active (non-revoked) members keyed by canonical device ID.
  Map<String, DeviceRecord> get members => Map.unmodifiable(_members);

  /// Permanently revoked device IDs (Revoke-Wins tombstones).
  Set<String> get revokedDeviceIds => Set.unmodifiable(_revokedDeviceIds);

  /// `true` when concurrent mutual admin revocations require local user
  /// arbitration before trusting either side.
  bool get conflictHold => _pendingConflicts.isNotEmpty;

  /// Pending concurrent mutual admin revocation conflicts awaiting arbitration.
  List<RosterConflict> get pendingConflicts =>
      List.unmodifiable(_pendingConflicts);

  /// All accepted raw signed events keyed by event ID.
  Map<String, RosterEvent> get events => Map.unmodifiable(_events);

  bool isRevoked(String deviceId) =>
      _revokedDeviceIds.contains(deviceId.toLowerCase());

  bool isDeviceInConflict(String deviceId) =>
      _conflictingDeviceIds.contains(deviceId.toLowerCase());

  bool isActiveMember(String deviceId) {
    final id = deviceId.toLowerCase();
    return _members.containsKey(id) && !_revokedDeviceIds.contains(id);
  }

  bool isAdmin(String deviceId) {
    final id = deviceId.toLowerCase();
    final record = _members[id];
    if (record == null) return false;
    if (_revokedDeviceIds.contains(id)) return false;
    if (_conflictingDeviceIds.contains(id)) return false;
    return record.governance == GovernanceRole.admin;
  }

  /// Returns `true` if [eventId] is present in this log.
  bool containsEvent(String eventId) =>
      _events.containsKey(eventId.toLowerCase());

  /// Applies a single signed [event] into the causal DAG.
  RosterApplyResult applyEvent(RosterEvent event) {
    if (_events.containsKey(event.eventId)) {
      return RosterApplyResult(
        status: RosterApplyStatus.duplicate,
        conflictHold: conflictHold,
      );
    }

    final body = event.verifyAndDecode();
    if (body == null) {
      return RosterApplyResult(
        status: RosterApplyStatus.rejected,
        reason: 'invalid_signature_or_event_id',
        conflictHold: conflictHold,
      );
    }

    if (body.groupId.isEmpty) {
      return RosterApplyResult(
        status: RosterApplyStatus.rejected,
        reason: 'empty_group_id',
        conflictHold: conflictHold,
      );
    }

    if (_groupId != null && body.groupId != _groupId) {
      return RosterApplyResult(
        status: RosterApplyStatus.rejected,
        reason: 'group_id_mismatch',
        conflictHold: conflictHold,
      );
    }

    if (body.opType == RosterOpType.groupCreate) {
      if (_genesisEventId != null) {
        return RosterApplyResult(
          status: RosterApplyStatus.rejected,
          reason: 'duplicate_genesis',
          conflictHold: conflictHold,
        );
      }
      if (body.prevEventIds.isNotEmpty) {
        return RosterApplyResult(
          status: RosterApplyStatus.rejected,
          reason: 'genesis_must_have_no_parents',
          conflictHold: conflictHold,
        );
      }
      final create = body.groupCreate!;
      if (create.creator.deviceId != body.actorId) {
        return RosterApplyResult(
          status: RosterApplyStatus.rejected,
          reason: 'creator_must_match_actor',
          conflictHold: conflictHold,
        );
      }
      if (create.creator.role == DeviceRole.headlessDaemon) {
        return RosterApplyResult(
          status: RosterApplyStatus.rejected,
          reason: 'headless_daemon_cannot_create_admin_group',
          conflictHold: conflictHold,
        );
      }
      _groupId = body.groupId;
      _genesisEventId = event.eventId;
      _events[event.eventId] = event;
      _bodies[event.eventId] = body;
      _recomputeState();
      return RosterApplyResult(
        status: RosterApplyStatus.applied,
        conflictHold: conflictHold,
      );
    }

    // Non-genesis events require genesis and all causal parents.
    if (_genesisEventId == null || body.prevEventIds.isEmpty) {
      return RosterApplyResult(
        status: RosterApplyStatus.missingParents,
        reason: 'missing_genesis_or_parents',
        conflictHold: conflictHold,
      );
    }
    for (final parentId in body.prevEventIds) {
      if (!_events.containsKey(parentId)) {
        return RosterApplyResult(
          status: RosterApplyStatus.missingParents,
          reason: 'missing_parent:$parentId',
          conflictHold: conflictHold,
        );
      }
    }

    // Validate operation purely against its own causal ancestors so gossip
    // arrival order never diverges across peers. Transient conflict freezes
    // are enforced deterministically inside `_recomputeState()`.
    final parentState = _evaluateAncestors(
      _collectAncestors(body.prevEventIds),
      ignoreConflicts: true,
    );
    final validationError = _validateEventAtState(body, parentState);
    if (validationError != null) {
      return RosterApplyResult(
        status: RosterApplyStatus.rejected,
        reason: validationError,
        conflictHold: conflictHold,
      );
    }

    _events[event.eventId] = event;
    _bodies[event.eventId] = body;
    _recomputeState();
    return RosterApplyResult(
      status: RosterApplyStatus.applied,
      conflictHold: conflictHold,
    );
  }

  /// Merges a batch of remote events (possibly out of order) into the DAG.
  RosterMergeResult merge(Iterable<RosterEvent> remoteEvents) {
    final pending = <RosterEvent>[...remoteEvents];
    final applied = <String>[];
    final duplicates = <String>[];
    final rejected = <String, String>{};

    var progress = true;
    while (progress && pending.isNotEmpty) {
      progress = false;
      final remaining = <RosterEvent>[];
      for (final event in pending) {
        final result = applyEvent(event);
        switch (result.status) {
          case RosterApplyStatus.applied:
            applied.add(event.eventId);
            progress = true;
          case RosterApplyStatus.duplicate:
            duplicates.add(event.eventId);
          case RosterApplyStatus.rejected:
            rejected[event.eventId] = result.reason ?? 'rejected';
          case RosterApplyStatus.missingParents:
            remaining.add(event);
        }
      }
      pending
        ..clear()
        ..addAll(remaining);
    }

    return RosterMergeResult(
      applied: applied,
      duplicates: duplicates,
      rejected: rejected,
      missingParents: [for (final e in pending) e.eventId],
      conflictHold: conflictHold,
    );
  }

  /// Returns all verified events missing from the causal history reachable
  /// from [remoteHeadIds], sorted in topological order (parents before
  /// children).
  List<RosterEvent> diffSince(Iterable<String> remoteHeadIds) {
    final knownRemote = <String>{
      for (final id in remoteHeadIds)
        if (_events.containsKey(id.toLowerCase())) id.toLowerCase(),
    };
    final remoteAncestors = _collectAncestors(knownRemote);
    final ordered = _topologicalOrder(_events.keys);
    return [
      for (final id in ordered)
        if (!remoteAncestors.contains(id)) _events[id]!,
    ];
  }

  /// Locally arbitrates a pending concurrent mutual-admin-revoke conflict.
  ///
  /// The winning admin remains active; the losing admin is permanently
  /// tombstoned and its conflicting revoke event is discarded.
  bool resolveConflict({
    required String conflictId,
    required String keepAdminDeviceId,
  }) {
    final idx = _pendingConflicts.indexWhere((c) => c.conflictId == conflictId);
    if (idx < 0) return false;
    final conflict = _pendingConflicts[idx];
    final keepId = normalizeDeviceId(keepAdminDeviceId);
    if (keepId == conflict.sideAAdminId || keepId == conflict.actorAId) {
      // Side A wins: discard B's revoke of A; tombstone B's admin target and
      // any colluding actor on B's branch.
      _arbitratedDiscardedEvents.add(conflict.eventBId);
      _arbitratedRevokedDevices.add(conflict.sideBAdminId);
      if (conflict.actorBId != keepId) {
        _arbitratedRevokedDevices.add(conflict.actorBId);
      }
    } else if (keepId == conflict.sideBAdminId || keepId == conflict.actorBId) {
      // Side B wins: discard A's revoke of B; tombstone A's admin target and
      // any colluding actor on A's branch.
      _arbitratedDiscardedEvents.add(conflict.eventAId);
      _arbitratedRevokedDevices.add(conflict.sideAAdminId);
      if (conflict.actorAId != keepId) {
        _arbitratedRevokedDevices.add(conflict.actorAId);
      }
    } else {
      throw ArgumentError(
        'keepAdminDeviceId ($keepId) does not belong to conflict $conflictId',
      );
    }
    _recomputeState();
    return true;
  }

  String? _validateEventAtState(RosterEventBody body, _EvalState state) {
    final actorId = body.actorId;
    if (state.revoked.contains(actorId)) {
      return 'actor_permanently_revoked';
    }
    final actor = state.members[actorId];
    if (actor == null) {
      return 'actor_not_member';
    }

    switch (body.opType) {
      case RosterOpType.groupCreate:
        return 'duplicate_genesis';

      case RosterOpType.memberAdd:
        if (actor.governance != GovernanceRole.admin) {
          return 'actor_not_admin';
        }
        final op = body.memberAdd!;
        final targetId = op.member.deviceId;
        if (state.revoked.contains(targetId)) {
          return 'target_permanently_revoked';
        }
        final proof = op.approvalProof;
        if (proof != null) {
          final proofBody = proof.verifyAndDecode();
          if (proofBody == null) {
            return 'invalid_approval_proof';
          }
          if (proofBody.groupId != body.groupId ||
              proofBody.targetDeviceId != targetId) {
            return 'approval_proof_mismatch';
          }
          if (state.revoked.contains(proofBody.approverDeviceId)) {
            return 'approval_signer_revoked';
          }
          final approver = state.members[proofBody.approverDeviceId];
          if (approver == null || approver.governance != GovernanceRole.admin) {
            return 'approval_signer_not_admin';
          }
        }
        return null;

      case RosterOpType.memberRevoke:
        if (actor.governance != GovernanceRole.admin) {
          return 'actor_not_admin';
        }
        final targetId = body.memberRevoke!.targetDeviceId;
        if (!state.members.containsKey(targetId)) {
          return 'target_not_member';
        }
        return null;

      case RosterOpType.updateRoutes:
        final op = body.updateRoutes!;
        if (op.deviceId != actorId) {
          return 'routes_update_must_be_self_signed';
        }
        return null;
    }
  }

  /// Collects [actorId] and every transitive admin sponsor that added/promoted
  /// it inside [branchEvents] (events exclusive to one concurrent branch).
  Set<String> _branchSponsors(String actorId, Set<String> branchEvents) {
    final sponsors = <String>{actorId};
    var expanded = true;
    while (expanded) {
      expanded = false;
      for (final id in branchEvents) {
        if (_arbitratedDiscardedEvents.contains(id)) continue;
        final body = _bodies[id];
        if (body == null || body.opType != RosterOpType.memberAdd) continue;
        final addedId = body.memberAdd!.member.deviceId;
        if (sponsors.contains(addedId) && sponsors.add(body.actorId)) {
          expanded = true;
        }
      }
    }
    return sponsors;
  }

  void _recomputeState() {
    _members.clear();
    _revokedDeviceIds.clear();
    _pendingConflicts.clear();
    _conflictingDeviceIds.clear();
    _conflictingEventIds.clear();
    _preConflictAncestorsByDevice.clear();

    if (_genesisEventId == null) return;

    // 1. Pre-compute ancestor sets and local causal validity for all
    // non-discarded revoke events without relying on untrusted `tsMs`.
    final revokeEvents = <String>[
      for (final entry in _bodies.entries)
        if (entry.value.opType == RosterOpType.memberRevoke &&
            !_arbitratedDiscardedEvents.contains(entry.key))
          entry.key,
    ]..sort();

    final ancestorCache = <String, Set<String>>{};
    final validRevokes = <String>[];
    for (final id in revokeEvents) {
      final body = _bodies[id]!;
      final anc = _collectAncestors(body.prevEventIds);
      ancestorCache[id] = anc;
      final parentState = _evaluateAncestors(anc, ignoreConflicts: true);
      final actor = parentState.members[body.actorId];
      if (actor != null &&
          actor.governance == GovernanceRole.admin &&
          !parentState.revoked.contains(body.actorId) &&
          parentState.members.containsKey(body.memberRevoke!.targetDeviceId)) {
        validRevokes.add(id);
      }
    }

    // 2. Detect ALL concurrent admin-revocation conflicts, including indirect
    // colluder-branch attacks (e.g. adminB adds colluder -> colluder revokes
    // adminA concurrently with adminA revoking adminB, regardless of tsMs).
    final seenPairs = <String>{};
    for (var i = 0; i < validRevokes.length; i++) {
      final idA = validRevokes[i];
      final bodyA = _bodies[idA]!;
      final targetA = bodyA.memberRevoke!.targetDeviceId;
      final ancA = ancestorCache[idA]!;
      for (var j = i + 1; j < validRevokes.length; j++) {
        final idB = validRevokes[j];
        final bodyB = _bodies[idB]!;
        final targetB = bodyB.memberRevoke!.targetDeviceId;
        final ancB = ancestorCache[idB]!;

        // Concurrent strictly when neither descends from the other.
        final isConcurrent = !ancA.contains(idB) && !ancB.contains(idA);
        if (!isConcurrent) continue;

        final onlyA = <String>{...ancA, idA}..removeAll(ancB);
        final onlyB = <String>{...ancB, idB}..removeAll(ancA);
        final sponsorsA = _branchSponsors(bodyA.actorId, onlyA);
        final sponsorsB = _branchSponsors(bodyB.actorId, onlyB);

        final aHitsB = sponsorsB.contains(targetA);
        final bHitsA = sponsorsA.contains(targetB);
        if (!aHitsB || !bHitsA) continue;

        final pairKey = '${idA}_$idB';
        if (seenPairs.add(pairKey)) {
          final sharedAnc = ancA.intersection(ancB);
          final related = <String>{
            ...sponsorsA,
            ...sponsorsB,
            bodyA.actorId,
            bodyB.actorId,
            targetA,
            targetB,
          };
          // Intersect per-device pre-conflict ancestors so a decoy conflict
          // created on an attacker's branch can NEVER launder a post-fork
          // `memberAdd` into the shared base state.
          for (final deviceId in related) {
            final existing = _preConflictAncestorsByDevice[deviceId];
            if (existing == null) {
              _preConflictAncestorsByDevice[deviceId] = Set<String>.of(
                sharedAnc,
              );
            } else {
              existing.retainAll(sharedAnc);
            }
          }
          _conflictingEventIds
            ..add(idA)
            ..add(idB);
          _conflictingDeviceIds.addAll(related);
          _pendingConflicts.add(
            RosterConflict(
              conflictId: '$idA:$idB',
              eventAId: idA,
              actorAId: bodyA.actorId,
              eventBId: idB,
              actorBId: bodyB.actorId,
              targetAId: targetA,
              targetBId: targetB,
              relatedDeviceIds: related,
              description:
                  'Concurrent mutual/branch admin revocation between '
                  '${targetB.substring(0, 8)} and ${targetA.substring(0, 8)}',
            ),
          );
        }
      }
    }

    // 3. Collect non-conflicting tombstones purely from DAG causal ancestry
    // (never ordered by untrusted `tsMs`). A concurrent non-conflicting valid
    // revoke suppresses any revoke whose actor or unshared branch sponsor it
    // revokes (strict causal Revoke-Wins, iterated to fixpoint).
    final activeRevokes = <String>{
      for (final id in validRevokes)
        if (!_conflictingEventIds.contains(id) &&
            !_conflictingDeviceIds.contains(_bodies[id]!.actorId))
          id,
    };
    var removedAny = true;
    while (removedAny) {
      removedAny = false;
      final toSuppress = <String>[];
      for (final id in activeRevokes) {
        final body = _bodies[id]!;
        final anc = ancestorCache[id]!;
        final parentState = _evaluateAncestors(anc);
        final actor = parentState.members[body.actorId];
        if (actor == null ||
            actor.governance != GovernanceRole.admin ||
            parentState.revoked.contains(body.actorId)) {
          toSuppress.add(id);
          continue;
        }
        for (final otherId in activeRevokes) {
          if (otherId == id) continue;
          final otherBody = _bodies[otherId]!;
          final otherAnc = ancestorCache[otherId]!;
          if (anc.contains(otherId) || otherAnc.contains(id)) continue;
          final onlyThis = <String>{...anc, id}..removeAll(otherAnc);
          final sponsorsThis = _branchSponsors(body.actorId, onlyThis);
          if (sponsorsThis.contains(otherBody.memberRevoke!.targetDeviceId)) {
            toSuppress.add(id);
            break;
          }
        }
      }
      if (toSuppress.isNotEmpty) {
        activeRevokes.removeAll(toSuppress);
        removedAny = true;
      }
    }

    final tombstones = <String>{
      ..._arbitratedRevokedDevices,
      for (final id in activeRevokes) _bodies[id]!.memberRevoke!.targetDeviceId,
    };

    _revokedDeviceIds.addAll(tombstones);

    // 4. Rebuild active member state in deterministic DAG topological order
    // (tie-broken by eventId, never untrusted tsMs).
    final ordered = _topologicalOrder(_events.keys);
    for (final id in ordered) {
      if (_arbitratedDiscardedEvents.contains(id)) continue;
      final body = _bodies[id]!;
      switch (body.opType) {
        case RosterOpType.groupCreate:
          final create = body.groupCreate!;
          _groupName = create.groupName;
          if (!_revokedDeviceIds.contains(create.creator.deviceId)) {
            _members[create.creator.deviceId] = create.creator.copyWith(
              governance: GovernanceRole.admin,
            );
          }
        case RosterOpType.memberAdd:
          if (_revokedDeviceIds.contains(body.actorId)) continue;
          if (_conflictingDeviceIds.contains(body.actorId) &&
              !(_preConflictAncestorsByDevice[body.actorId]?.contains(id) ??
                  false)) {
            continue;
          }
          final actor = _members[body.actorId];
          if (actor == null || actor.governance != GovernanceRole.admin) {
            continue;
          }
          final op = body.memberAdd!;
          final targetId = op.member.deviceId;
          if (_revokedDeviceIds.contains(targetId)) continue;
          final effectiveGov =
              op.governance ?? defaultGovernanceForRole(op.member.role);
          _members.putIfAbsent(
            targetId,
            () => op.member.copyWith(governance: effectiveGov),
          );
        case RosterOpType.memberRevoke:
          if (_conflictingEventIds.contains(id)) continue;
          if (_conflictingDeviceIds.contains(body.actorId)) continue;
          if (_revokedDeviceIds.contains(body.actorId)) continue;
          final actor = _members[body.actorId];
          if (actor == null || actor.governance != GovernanceRole.admin) {
            continue;
          }
          _members.remove(body.memberRevoke!.targetDeviceId);
        case RosterOpType.updateRoutes:
          if (_revokedDeviceIds.contains(body.actorId)) continue;
          final op = body.updateRoutes!;
          if (op.deviceId != body.actorId) continue;
          final existing = _members[op.deviceId];
          if (existing != null && body.tsMs >= existing.routesUpdatedAtMs) {
            _members[op.deviceId] = existing.copyWith(
              routes: op.routes,
              routesUpdatedAtMs: body.tsMs,
            );
          }
      }
    }
    for (final revoked in _revokedDeviceIds) {
      _members.remove(revoked);
    }
  }

  _EvalState _evaluateAncestors(
    Set<String> ancestorIds, {
    bool ignoreConflicts = false,
  }) {
    final members = <String, DeviceRecord>{};
    final revoked = <String>{..._arbitratedRevokedDevices};
    final ordered = _topologicalOrder(ancestorIds);
    for (final id in ordered) {
      if (_arbitratedDiscardedEvents.contains(id)) continue;
      final body = _bodies[id]!;
      switch (body.opType) {
        case RosterOpType.groupCreate:
          final create = body.groupCreate!;
          members[create.creator.deviceId] = create.creator.copyWith(
            governance: GovernanceRole.admin,
          );
        case RosterOpType.memberAdd:
          if (revoked.contains(body.actorId)) continue;
          if (!ignoreConflicts &&
              _conflictingDeviceIds.contains(body.actorId) &&
              !(_preConflictAncestorsByDevice[body.actorId]?.contains(id) ??
                  false)) {
            continue;
          }
          final actor = members[body.actorId];
          if (actor == null || actor.governance != GovernanceRole.admin) {
            continue;
          }
          final op = body.memberAdd!;
          if (revoked.contains(op.member.deviceId)) continue;
          final effectiveGov =
              op.governance ?? defaultGovernanceForRole(op.member.role);
          members.putIfAbsent(
            op.member.deviceId,
            () => op.member.copyWith(governance: effectiveGov),
          );
        case RosterOpType.memberRevoke:
          if (!ignoreConflicts &&
              (_conflictingEventIds.contains(id) ||
                  _conflictingDeviceIds.contains(body.actorId))) {
            continue;
          }
          if (revoked.contains(body.actorId)) continue;
          final actor = members[body.actorId];
          if (actor == null || actor.governance != GovernanceRole.admin) {
            continue;
          }
          final targetId = body.memberRevoke!.targetDeviceId;
          revoked.add(targetId);
          members.remove(targetId);
        case RosterOpType.updateRoutes:
          if (revoked.contains(body.actorId)) continue;
          final op = body.updateRoutes!;
          final existing = members[op.deviceId];
          if (existing != null && body.tsMs >= existing.routesUpdatedAtMs) {
            members[op.deviceId] = existing.copyWith(
              routes: op.routes,
              routesUpdatedAtMs: body.tsMs,
            );
          }
      }
    }
    return _EvalState(members: members, revoked: revoked);
  }

  Set<String> _collectAncestors(Iterable<String> startIds) {
    final visited = <String>{};
    final queue = Queue<String>();
    for (final id in startIds) {
      if (_bodies.containsKey(id) && visited.add(id)) {
        queue.add(id);
      }
    }
    while (queue.isNotEmpty) {
      final current = queue.removeFirst();
      final body = _bodies[current];
      if (body == null) continue;
      for (final parent in body.prevEventIds) {
        if (_bodies.containsKey(parent) && visited.add(parent)) {
          queue.add(parent);
        }
      }
    }
    return visited;
  }

  List<String> _topologicalOrder(Iterable<String> ids) {
    final idSet = ids.toSet();
    final indegree = <String, int>{};
    final children = <String, List<String>>{};

    for (final id in idSet) {
      indegree[id] = 0;
    }
    for (final id in idSet) {
      final body = _bodies[id]!;
      for (final parent in body.prevEventIds) {
        if (idSet.contains(parent)) {
          indegree[id] = (indegree[id] ?? 0) + 1;
          (children[parent] ??= []).add(id);
        }
      }
    }

    final ready = <String>[
      for (final entry in indegree.entries)
        if (entry.value == 0) entry.key,
    ]..sort(_compareEventOrder);

    final result = <String>[];
    while (ready.isNotEmpty) {
      final current = ready.removeAt(0);
      result.add(current);
      final nextList = children[current];
      if (nextList != null) {
        for (final child in nextList) {
          final nextDeg = (indegree[child] ?? 0) - 1;
          indegree[child] = nextDeg;
          if (nextDeg == 0) {
            ready.add(child);
            ready.sort(_compareEventOrder);
          }
        }
      }
    }
    return result;
  }

  int _compareEventOrder(String a, String b) => a.compareTo(b);
}

class _EvalState {
  const _EvalState({required this.members, required this.revoked});

  final Map<String, DeviceRecord> members;
  final Set<String> revoked;
}

/// Decoded payload of a signed [PresenceBeacon].
class PresenceBeaconBody {
  PresenceBeaconBody({
    required String deviceId,
    required this.groupId,
    required this.runState,
    required this.seq,
    required this.ttlSeconds,
    DeviceRoutes? routes,
    required this.tsMs,
  }) : deviceId = normalizeDeviceId(deviceId),
       routes = routes ?? DeviceRoutes();

  factory PresenceBeaconBody.fromBytes(Uint8List bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('PresenceBeaconBody must be a JSON object');
    }
    return PresenceBeaconBody.fromJson(decoded);
  }

  factory PresenceBeaconBody.fromJson(Map<String, Object?> json) {
    final stateWire = json['run_state'] as String?;
    final runState = DeviceRunState.fromWireName(stateWire);
    if (runState == null) {
      throw FormatException('Unknown DeviceRunState: $stateWire');
    }
    final routesJson = json['routes'];
    return PresenceBeaconBody(
      deviceId: json['device_id'] as String? ?? '',
      groupId: json['group_id'] as String? ?? '',
      runState: runState,
      seq: (json['seq'] as num?)?.toInt() ?? 0,
      ttlSeconds: (json['ttl_seconds'] as num?)?.toInt() ?? 0,
      routes: routesJson is Map<String, Object?>
          ? DeviceRoutes.fromJson(routesJson)
          : DeviceRoutes(),
      tsMs: (json['ts_ms'] as num?)?.toInt() ?? 0,
    );
  }

  final String deviceId;
  final String groupId;
  final DeviceRunState runState;
  final int seq;
  final int ttlSeconds;
  final DeviceRoutes routes;
  final int tsMs;

  Map<String, Object?> toJson() => {
    'device_id': deviceId,
    'group_id': groupId,
    'run_state': runState.wireName,
    'seq': seq,
    'ttl_seconds': ttlSeconds,
    'routes': routes.toJson(),
    'ts_ms': tsMs,
  };

  Uint8List toBytes() => Uint8List.fromList(utf8.encode(jsonEncode(toJson())));
}

/// Signed ephemeral presence beacon gossiped among group members.
class PresenceBeacon {
  const PresenceBeacon(this.envelope);

  factory PresenceBeacon.sign({
    required LinkIdentity identity,
    required PresenceBeaconBody body,
  }) {
    if (body.deviceId != identity.id) {
      throw ArgumentError('PresenceBeaconBody.deviceId must match signer');
    }
    return PresenceBeacon(
      SignedEnvelope.sign(
        domain: meshDomainPresenceBeacon,
        identity: identity,
        body: body.toBytes(),
      ),
    );
  }

  final SignedEnvelope envelope;

  PresenceBeaconBody? verifyAndDecode() {
    if (!envelope.verify(expectedDomain: meshDomainPresenceBeacon)) {
      return null;
    }
    try {
      final body = PresenceBeaconBody.fromBytes(envelope.body);
      if (body.deviceId != envelope.signerDeviceId) return null;
      return body;
    } on Object {
      return null;
    }
  }
}

/// Decoded payload of a signed [GoingOfflineNotice] with anti-replay
/// `groupId` + 16-byte `nonce`.
class GoingOfflineBody {
  GoingOfflineBody({
    required String deviceId,
    required this.groupId,
    required Uint8List nonce,
    required this.reason,
    required this.atMs,
  }) : deviceId = normalizeDeviceId(deviceId),
       nonce = Uint8List.fromList(nonce);

  factory GoingOfflineBody.fromBytes(Uint8List bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('GoingOfflineBody must be a JSON object');
    }
    return GoingOfflineBody.fromJson(decoded);
  }

  factory GoingOfflineBody.fromJson(Map<String, Object?> json) {
    final reasonWire = json['reason'] as String?;
    final reason = OfflineReason.fromWireName(reasonWire);
    if (reason == null) {
      throw FormatException('Unknown OfflineReason: $reasonWire');
    }
    return GoingOfflineBody(
      deviceId: json['device_id'] as String? ?? '',
      groupId: json['group_id'] as String? ?? '',
      nonce: decodeKey(json['nonce'] as String? ?? ''),
      reason: reason,
      atMs: (json['at_ms'] as num?)?.toInt() ?? 0,
    );
  }

  static const int requiredNonceLength = 16;

  final String deviceId;
  final String groupId;
  final Uint8List nonce;
  final OfflineReason reason;
  final int atMs;

  Map<String, Object?> toJson() => {
    'device_id': deviceId,
    'group_id': groupId,
    'nonce': encodeKey(nonce),
    'reason': reason.wireName,
    'at_ms': atMs,
  };

  Uint8List toBytes() => Uint8List.fromList(utf8.encode(jsonEncode(toJson())));
}

/// Signed graceful offline notification bound to `(groupId, 16-byte nonce)`.
class GoingOfflineNotice {
  const GoingOfflineNotice(this.envelope);

  factory GoingOfflineNotice.sign({
    required LinkIdentity identity,
    required GoingOfflineBody body,
  }) {
    if (body.deviceId != identity.id) {
      throw ArgumentError('GoingOfflineBody.deviceId must match signer');
    }
    if (body.nonce.length != GoingOfflineBody.requiredNonceLength) {
      throw ArgumentError.value(
        body.nonce.length,
        'body.nonce',
        'must be 16 bytes',
      );
    }
    return GoingOfflineNotice(
      SignedEnvelope.sign(
        domain: meshDomainGoingOffline,
        identity: identity,
        body: body.toBytes(),
      ),
    );
  }

  final SignedEnvelope envelope;

  GoingOfflineBody? verifyAndDecode() {
    if (!envelope.verify(expectedDomain: meshDomainGoingOffline)) return null;
    try {
      final body = GoingOfflineBody.fromBytes(envelope.body);
      if (body.deviceId != envelope.signerDeviceId) return null;
      if (body.nonce.length != GoingOfflineBody.requiredNonceLength) {
        return null;
      }
      return body;
    } on Object {
      return null;
    }
  }
}

/// Result of verifying a [PresenceBeacon] or [GoingOfflineNotice].
class PresenceUpdateResult {
  const PresenceUpdateResult({required this.accepted, this.reason});

  final bool accepted;
  final String? reason;
}

/// Live presence state entry maintained by [PresenceTracker].
class PeerPresence {
  const PeerPresence({
    required this.deviceId,
    required this.runState,
    required this.seq,
    required this.routes,
    required this.updatedAtMs,
    this.offlineReason,
  });

  final String deviceId;
  final DeviceRunState runState;
  final int seq;
  final DeviceRoutes routes;
  final int updatedAtMs;
  final OfflineReason? offlineReason;
}

/// Verifies [PresenceBeacon] and anti-replay [GoingOfflineNotice] messages
/// against a group's authoritative [RosterLog].
class PresenceTracker {
  PresenceTracker({
    required this.roster,
    this.maxSeenOfflineNoncesPerPeer = 128,
    this.maxOfflineClockSkewMs = 5 * 60 * 1000,
  });

  final RosterLog roster;

  /// Maximum retained offline nonces per peer device so one noisy peer cannot
  /// evict another peer's anti-replay cache.
  final int maxSeenOfflineNoncesPerPeer;

  /// Maximum allowed clock skew between [GoingOfflineBody.atMs] and `nowMs`.
  final int maxOfflineClockSkewMs;

  final Map<String, PeerPresence> _peers = {};
  final Map<String, LinkedHashSet<String>> _seenOfflineNoncesByPeer = {};

  Map<String, PeerPresence> get peers => Map.unmodifiable(_peers);

  PeerPresence? statusOf(String deviceId) => _peers[deviceId.toLowerCase()];

  /// Verifies and records a signed [beacon].
  PresenceUpdateResult handlePresenceBeacon(
    PresenceBeacon beacon, {
    int? nowMs,
  }) {
    final body = beacon.verifyAndDecode();
    if (body == null) {
      return const PresenceUpdateResult(
        accepted: false,
        reason: 'invalid_beacon_signature',
      );
    }
    if (roster.groupId == null || body.groupId != roster.groupId) {
      return const PresenceUpdateResult(
        accepted: false,
        reason: 'group_id_mismatch',
      );
    }
    if (!roster.isActiveMember(body.deviceId)) {
      return const PresenceUpdateResult(
        accepted: false,
        reason: 'sender_not_active_member',
      );
    }
    if (body.ttlSeconds <= 0) {
      return const PresenceUpdateResult(
        accepted: false,
        reason: 'invalid_beacon_ttl',
      );
    }
    if (nowMs != null) {
      final expiresAtMs = body.tsMs + body.ttlSeconds * 1000;
      if (nowMs > expiresAtMs) {
        return const PresenceUpdateResult(
          accepted: false,
          reason: 'beacon_expired',
        );
      }
    }
    final existing = _peers[body.deviceId];
    if (existing != null && body.seq <= existing.seq) {
      return const PresenceUpdateResult(
        accepted: false,
        reason: 'stale_beacon_seq',
      );
    }
    _peers[body.deviceId] = PeerPresence(
      deviceId: body.deviceId,
      runState: body.runState,
      seq: body.seq,
      routes: body.routes,
      updatedAtMs: body.tsMs,
    );
    return const PresenceUpdateResult(accepted: true);
  }

  /// Verifies and applies a signed [notice], rejecting cross-group notices,
  /// stale timestamps, out-of-window timestamps, and replayed nonces using a
  /// per-peer bounded replay cache.
  PresenceUpdateResult handleGoingOffline(
    GoingOfflineNotice notice, {
    int? nowMs,
  }) {
    final body = notice.verifyAndDecode();
    if (body == null) {
      return const PresenceUpdateResult(
        accepted: false,
        reason: 'invalid_going_offline_signature',
      );
    }
    if (roster.groupId == null || body.groupId != roster.groupId) {
      return const PresenceUpdateResult(
        accepted: false,
        reason: 'group_id_mismatch',
      );
    }
    if (!roster.isActiveMember(body.deviceId)) {
      return const PresenceUpdateResult(
        accepted: false,
        reason: 'sender_not_active_member',
      );
    }
    if (nowMs != null && (body.atMs - nowMs).abs() > maxOfflineClockSkewMs) {
      return const PresenceUpdateResult(
        accepted: false,
        reason: 'offline_notice_out_of_window',
      );
    }
    final existing = _peers[body.deviceId];
    if (existing != null && body.atMs < existing.updatedAtMs) {
      return const PresenceUpdateResult(
        accepted: false,
        reason: 'stale_offline_notice',
      );
    }
    final replayKey = '${body.groupId}:${bytesToHex(body.nonce)}';
    final seenForPeer = _seenOfflineNoncesByPeer.putIfAbsent(
      body.deviceId,
      LinkedHashSet<String>.new,
    );
    if (seenForPeer.contains(replayKey)) {
      return const PresenceUpdateResult(
        accepted: false,
        reason: 'replayed_offline_nonce',
      );
    }
    seenForPeer.add(replayKey);
    while (seenForPeer.length > maxSeenOfflineNoncesPerPeer) {
      seenForPeer.remove(seenForPeer.first);
    }

    _peers[body.deviceId] = PeerPresence(
      deviceId: body.deviceId,
      runState: body.reason == OfflineReason.sleep
          ? DeviceRunState.sleeping
          : DeviceRunState.offline,
      seq: existing?.seq ?? 0,
      routes: existing?.routes ?? DeviceRoutes(),
      updatedAtMs: body.atMs,
      offlineReason: body.reason,
    );
    return const PresenceUpdateResult(accepted: true);
  }
}
