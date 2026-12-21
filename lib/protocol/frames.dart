// App <-> host protocol v1 (docs/protocol.md). Pure Dart: shared by the app,
// the tests and the mock host in tool/.

import 'dart:convert';

const int protocolVersion = 1;

/// WebSocket close codes used by the host.
abstract final class CloseCodes {
  static const int badFrame = 4400;
  static const int unauthorized = 4401;
  static const int replaced = 4409;
  static const int version = 4426;
}

class FrameFormatException implements Exception {
  FrameFormatException(this.message);
  final String message;
  @override
  String toString() => 'FrameFormatException: $message';
}

// ---------------------------------------------------------------------------
// Shared value types

class DeviceInfo {
  const DeviceInfo({required this.id, required this.name, required this.platform});
  final String id;
  final String name;

  /// "android" | "ios"
  final String platform;

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'platform': platform};

  factory DeviceInfo.fromJson(Map<String, dynamic> j) => DeviceInfo(
        id: _str(j, 'id'),
        name: _str(j, 'name'),
        platform: _str(j, 'platform'),
      );
}

class AgentInfo {
  const AgentInfo({required this.name, required this.avatarUrl});
  final String name;
  final String avatarUrl;

  Map<String, dynamic> toJson() => {'name': name, 'avatarUrl': avatarUrl};

  factory AgentInfo.fromJson(Map<String, dynamic> j) =>
      AgentInfo(name: _str(j, 'name'), avatarUrl: _optStr(j, 'avatarUrl') ?? '');
}

enum ButtonTone { primary, danger, normal }

class FrameButton {
  const FrameButton({required this.id, required this.label, this.style = ButtonTone.normal});
  final String id;
  final String label;
  final ButtonTone style;

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        if (style != ButtonTone.normal) 'style': style == ButtonTone.primary ? 'primary' : 'danger',
      };

  factory FrameButton.fromJson(Map<String, dynamic> j) => FrameButton(
        id: _str(j, 'id'),
        label: _str(j, 'label'),
        style: switch (j['style']) {
          'primary' => ButtonTone.primary,
          'danger' => ButtonTone.danger,
          _ => ButtonTone.normal,
        },
      );
}

class Attachment {
  const Attachment({required this.id, required this.kind, required this.mime, this.name, this.size});
  final String id;

  /// "image" | "voice" | "file"
  final String kind;
  final String mime;
  final String? name;
  final int? size;

  Map<String, dynamic> toJson() => {
        'id': id,
        'kind': kind,
        'mime': mime,
        if (name != null) 'name': name,
        if (size != null) 'size': size,
      };

  factory Attachment.fromJson(Map<String, dynamic> j) => Attachment(
        id: _str(j, 'id'),
        kind: _optStr(j, 'kind') ?? 'file',
        mime: _optStr(j, 'mime') ?? 'application/octet-stream',
        name: _optStr(j, 'name'),
        size: (j['size'] as num?)?.toInt(),
      );
}

// ---------------------------------------------------------------------------
// Frames

sealed class Frame {
  const Frame();
  String get type;
  Map<String, dynamic> toJson();

  String encode() => jsonEncode(toJson());

  /// Host-assigned sequence number, for frames that carry one.
  int? get seq => null;

  static Frame decode(String raw) {
    final Object? obj;
    try {
      obj = jsonDecode(raw);
    } on FormatException catch (e) {
      throw FrameFormatException('not json: ${e.message}');
    }
    if (obj is! Map<String, dynamic>) throw FrameFormatException('frame is not an object');
    return fromJson(obj);
  }

  static Frame fromJson(Map<String, dynamic> j) {
    final t = j['t'];
    if (t is! String) throw FrameFormatException('missing t');
    try {
      return switch (t) {
        'hello' => HelloFrame.fromJson(j),
        'message' => MessageFrame.fromJson(j),
        'action' => ActionFrame.fromJson(j),
        'ack' => AckFrame(_int(j, 'seq')),
        'ping' => PingFrame(j['ts']),
        'pong' => PongFrame(j['ts']),
        'welcome' => WelcomeFrame.fromJson(j),
        'error' => ErrorFrame(code: _str(j, 'code'), detail: _optStr(j, 'detail') ?? ''),
        'accepted' => AcceptedFrame(clientId: _str(j, 'clientId'), duplicate: j['duplicate'] == true),
        'deliver' => DeliverFrame.fromJson(j),
        'approval' => ApprovalFrame.fromJson(j),
        'approval-state' => ApprovalStateFrame.fromJson(j),
        'status' => StatusFrame(activity: _optStr(j, 'activity'), typing: j['typing'] == true),
        'badge' => BadgeFrame(_int(j, 'waiting')),
        _ => UnknownFrame(t, j),
      };
    } on FrameFormatException {
      rethrow;
    } on TypeError catch (e) {
      throw FrameFormatException('bad field in $t: $e');
    }
  }
}

/// A frame type this build does not know. Kept so newer hosts don't break us.
class UnknownFrame extends Frame {
  const UnknownFrame(this.type, this.raw);
  @override
  final String type;
  final Map<String, dynamic> raw;
  @override
  Map<String, dynamic> toJson() => raw;
}

// App -> host ---------------------------------------------------------------

class HelloFrame extends Frame {
  const HelloFrame({required this.token, required this.device, required this.lastSeq, this.v = protocolVersion, this.client});
  final Map<String, dynamic>? client;
  final int v;
  final String token;
  final DeviceInfo device;
  final int lastSeq;
  @override
  String get type => 'hello';
  @override
  Map<String, dynamic> toJson() =>
      {'t': type, 'v': v, 'token': token, 'device': device.toJson(), 'lastSeq': lastSeq,
        if (client != null) 'client': client};
  factory HelloFrame.fromJson(Map<String, dynamic> j) => HelloFrame(
        v: _int(j, 'v'),
        token: _str(j, 'token'),
        device: DeviceInfo.fromJson(_map(j, 'device')),
        lastSeq: (j['lastSeq'] as num?)?.toInt() ?? 0,
        client: j['client'] as Map<String, dynamic>?,
      );
}

/// Frames that need an `accepted` from the host before they count as sent.
sealed class ClientFrame extends Frame {
  const ClientFrame();
  String get clientId;
}

class MessageFrame extends ClientFrame {
  const MessageFrame({
    required this.clientId,
    required this.text,
    this.attachments = const [],
    this.replyTo,
    this.topic,
  });
  @override
  final String clientId;
  final String text;
  final List<Attachment> attachments;
  final String? replyTo;
  final String? topic;
  @override
  String get type => 'message';
  @override
  Map<String, dynamic> toJson() => {
        't': type,
        'clientId': clientId,
        'text': text,
        if (attachments.isNotEmpty)
          'attachments': [
            for (final a in attachments) {'id': a.id, 'kind': a.kind, 'mime': a.mime, if (a.name != null) 'name': a.name}
          ],
        if (replyTo != null) 'replyTo': replyTo,
        if (topic != null) 'topic': topic,
      };
  factory MessageFrame.fromJson(Map<String, dynamic> j) => MessageFrame(
        clientId: _str(j, 'clientId'),
        text: _optStr(j, 'text') ?? '',
        attachments: _list(j, 'attachments').map(Attachment.fromJson).toList(),
        replyTo: _optStr(j, 'replyTo'),
        topic: _optStr(j, 'topic'),
      );
}

class ActionFrame extends ClientFrame {
  const ActionFrame({required this.clientId, required this.key, required this.buttonId});
  @override
  final String clientId;
  final String key;
  final String buttonId;
  @override
  String get type => 'action';
  @override
  Map<String, dynamic> toJson() => {'t': type, 'clientId': clientId, 'key': key, 'buttonId': buttonId};
  factory ActionFrame.fromJson(Map<String, dynamic> j) =>
      ActionFrame(clientId: _str(j, 'clientId'), key: _str(j, 'key'), buttonId: _str(j, 'buttonId'));
}

class AckFrame extends Frame {
  const AckFrame(this.ackSeq);
  final int ackSeq;
  @override
  String get type => 'ack';
  @override
  Map<String, dynamic> toJson() => {'t': type, 'seq': ackSeq};
}

class PingFrame extends Frame {
  const PingFrame(this.ts);

  /// String or number; echoed back unchanged.
  final Object? ts;
  @override
  String get type => 'ping';
  @override
  Map<String, dynamic> toJson() => {'t': type, 'ts': ts};
}

class PongFrame extends Frame {
  const PongFrame(this.ts);

  /// String or number; echoed back unchanged.
  final Object? ts;
  @override
  String get type => 'pong';
  @override
  Map<String, dynamic> toJson() => {'t': type, 'ts': ts};
}

// Host -> app ---------------------------------------------------------------

class WelcomeFrame extends Frame {
  const WelcomeFrame({required this.agent, required this.hostSeq, this.v = protocolVersion});
  final int v;
  final AgentInfo agent;

  /// Highest seq the host has assigned so far.
  final int hostSeq;
  @override
  String get type => 'welcome';
  @override
  Map<String, dynamic> toJson() => {'t': type, 'v': v, 'agent': agent.toJson(), 'seq': hostSeq};
  factory WelcomeFrame.fromJson(Map<String, dynamic> j) => WelcomeFrame(
        v: _int(j, 'v'),
        agent: AgentInfo.fromJson(_map(j, 'agent')),
        hostSeq: (j['seq'] as num?)?.toInt() ?? 0,
      );
}

class ErrorFrame extends Frame {
  const ErrorFrame({required this.code, required this.detail});

  /// "unauthorized" | "bad-frame" | "version"
  final String code;
  final String detail;
  @override
  String get type => 'error';
  @override
  Map<String, dynamic> toJson() => {'t': type, 'code': code, 'detail': detail};
}

class AcceptedFrame extends Frame {
  const AcceptedFrame({required this.clientId, this.duplicate = false});
  final String clientId;
  final bool duplicate;
  @override
  String get type => 'accepted';
  @override
  Map<String, dynamic> toJson() => {'t': type, 'clientId': clientId, 'duplicate': duplicate};
}

/// Frames that carry a host `seq` and must be stored then acked.
sealed class SeqFrame extends Frame {
  const SeqFrame();
  @override
  int get seq;
  String get key;
}

enum DeliverKind { reply, notice, briefing }

class DeliverFrame extends SeqFrame {
  const DeliverFrame({
    required this.seq,
    required this.key,
    required this.text,
    required this.kind,
    required this.tier,
    required this.at,
    this.buttons = const [],
    this.attachments = const [],
    this.replyTo,
    this.topic,
    this.callExpiresAt,
    this.callTone,
    this.opener,
    this.questions = const [],
  });
  @override
  final int seq;
  @override
  final String key;
  final String text;
  final DeliverKind kind;
  final int tier;
  final List<FrameButton> buttons;
  final List<Attachment> attachments;
  final String? replyTo;
  final String? topic;
  final String at;
  final String? callExpiresAt;
  final String? callTone;
  final String? opener;
  final List<String> questions;
  @override
  String get type => 'deliver';
  @override
  Map<String, dynamic> toJson() => {
        't': type,
        'seq': seq,
        'key': key,
        'text': text,
        'kind': kind.name,
        'tier': tier,
        if (buttons.isNotEmpty) 'buttons': buttons.map((b) => b.toJson()).toList(),
        if (attachments.isNotEmpty) 'attachments': attachments.map((a) => a.toJson()).toList(),
        if (replyTo != null) 'replyTo': replyTo,
        if (topic != null) 'topic': topic,
        if (callExpiresAt != null) 'callExpiresAt': callExpiresAt,
        if (callTone != null) 'callTone': callTone,
        if (opener != null) 'opener': opener,
        if (questions.isNotEmpty) 'questions': questions,
        'at': at,
      };
  factory DeliverFrame.fromJson(Map<String, dynamic> j) => DeliverFrame(
        seq: _int(j, 'seq'),
        key: _str(j, 'key'),
        text: _optStr(j, 'text') ?? '',
        kind: switch (j['kind']) {
          'notice' => DeliverKind.notice,
          'briefing' => DeliverKind.briefing,
          _ => DeliverKind.reply,
        },
        tier: ((j['tier'] as num?)?.toInt() ?? 2).clamp(0, 4),
        buttons: _list(j, 'buttons').map(FrameButton.fromJson).toList(),
        attachments: _list(j, 'attachments').map(Attachment.fromJson).toList(),
        replyTo: _optStr(j, 'replyTo'),
        topic: _optStr(j, 'topic'),
        callExpiresAt: _optStr(j, 'callExpiresAt'),
        callTone: _optStr(j, 'callTone'),
        opener: _optStr(j, 'opener'),
        questions: switch (j['questions']) {
          final List<dynamic> l => l.whereType<String>().take(2).toList(),
          _ => const [],
        },
        at: _optStr(j, 'at') ?? '',
      );
}

class ApprovalFrame extends SeqFrame {
  const ApprovalFrame({
    required this.seq,
    required this.key,
    required this.title,
    required this.body,
    required this.buttons,
    required this.at,
    this.expiresAt,
  });
  @override
  final int seq;
  @override
  final String key;
  final String title;
  final String body;
  final List<FrameButton> buttons;
  final String? expiresAt;
  final String at;
  @override
  String get type => 'approval';
  @override
  Map<String, dynamic> toJson() => {
        't': type,
        'seq': seq,
        'key': key,
        'title': title,
        'body': body,
        'buttons': buttons.map((b) => b.toJson()).toList(),
        if (expiresAt != null) 'expiresAt': expiresAt,
        'at': at,
      };
  factory ApprovalFrame.fromJson(Map<String, dynamic> j) => ApprovalFrame(
        seq: _int(j, 'seq'),
        key: _str(j, 'key'),
        title: _optStr(j, 'title') ?? '',
        body: _optStr(j, 'body') ?? '',
        buttons: _list(j, 'buttons').map(FrameButton.fromJson).toList(),
        expiresAt: _optStr(j, 'expiresAt'),
        at: _optStr(j, 'at') ?? '',
      );
}

enum ApprovalState { approved, rejected, handledElsewhere, expired }

ApprovalState? approvalStateFromWire(String? s) => switch (s) {
      'approved' => ApprovalState.approved,
      'rejected' => ApprovalState.rejected,
      'handled-elsewhere' => ApprovalState.handledElsewhere,
      'expired' => ApprovalState.expired,
      _ => null,
    };

String approvalStateToWire(ApprovalState s) => switch (s) {
      ApprovalState.approved => 'approved',
      ApprovalState.rejected => 'rejected',
      ApprovalState.handledElsewhere => 'handled-elsewhere',
      ApprovalState.expired => 'expired',
    };

class ApprovalStateFrame extends SeqFrame {
  const ApprovalStateFrame({required this.seq, required this.key, required this.state});
  @override
  final int seq;
  @override
  final String key;
  final ApprovalState state;
  @override
  String get type => 'approval-state';
  @override
  Map<String, dynamic> toJson() => {'t': type, 'seq': seq, 'key': key, 'state': approvalStateToWire(state)};
  factory ApprovalStateFrame.fromJson(Map<String, dynamic> j) {
    final s = approvalStateFromWire(_optStr(j, 'state'));
    if (s == null) throw FrameFormatException('bad approval state ${j['state']}');
    return ApprovalStateFrame(seq: _int(j, 'seq'), key: _str(j, 'key'), state: s);
  }
}

class StatusFrame extends Frame {
  const StatusFrame({this.activity, this.typing = false});
  final String? activity;
  final bool typing;
  @override
  String get type => 'status';
  @override
  Map<String, dynamic> toJson() => {'t': type, if (activity != null) 'activity': activity, 'typing': typing};
}

class BadgeFrame extends Frame {
  const BadgeFrame(this.waiting);
  final int waiting;
  @override
  String get type => 'badge';
  @override
  Map<String, dynamic> toJson() => {'t': type, 'waiting': waiting};
}

// ---------------------------------------------------------------------------
// helpers

String _str(Map<String, dynamic> j, String k) {
  final v = j[k];
  if (v is String) return v;
  throw FrameFormatException('missing string field "$k"');
}

String? _optStr(Map<String, dynamic> j, String k) {
  final v = j[k];
  return v is String ? v : null;
}

int _int(Map<String, dynamic> j, String k) {
  final v = j[k];
  if (v is num) return v.toInt();
  throw FrameFormatException('missing int field "$k"');
}

Map<String, dynamic> _map(Map<String, dynamic> j, String k) {
  final v = j[k];
  if (v is Map<String, dynamic>) return v;
  throw FrameFormatException('missing object field "$k"');
}

List<Map<String, dynamic>> _list(Map<String, dynamic> j, String k) {
  final v = j[k];
  if (v == null) return const [];
  if (v is! List) throw FrameFormatException('field "$k" is not a list');
  return v.whereType<Map<String, dynamic>>().toList();
}
