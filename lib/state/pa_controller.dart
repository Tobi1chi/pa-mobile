// App state: pairing, the connection, the local store, notifications and
// shares, glued together for the UI. The app is a channel: it renders what
// the host sends and returns the user's words and choices.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:material_ui/material_ui.dart';

import '../net/connection.dart';
import '../net/host_api.dart';
import '../net/openrayneo.dart';
import '../net/ws_channel.dart';
import '../notify/notifier.dart';
import '../notify/tier_policy.dart';
import '../protocol/frames.dart';
import '../protocol/pair_uri.dart';
import '../share/share_channel.dart';
import '../store/thread_store.dart';
import '../util/uuid.dart';
import 'credentials.dart';

enum AppPhase { loading, unpaired, paired }

sealed class UiEvent {
  const UiEvent();
}

class OpenApproval extends UiEvent {
  const OpenApproval(this.key);
  final String key;
}

class OpenCall extends UiEvent {
  const OpenCall(this.key);
  final String key;
}

class ShowShare extends UiEvent {
  const ShowShare(this.payload, {this.external = true});
  final SharePayload payload;
  final bool external;
}

class Toast extends UiEvent {
  const Toast(this.message);
  final String message;
}

/// A local file the user is about to send.
class OutgoingFile {
  const OutgoingFile({required this.path, required this.mime, this.name, this.size});
  final String path;
  final String mime;
  final String? name;
  final int? size;
  String get kind => mime.startsWith('image/') ? 'image' : (mime.startsWith('audio/') ? 'voice' : 'file');
}

class SendException implements Exception {
  SendException(this.message);
  final String message;
}

class PaController extends ChangeNotifier with WidgetsBindingObserver implements ConnectionDelegate {
  PaController({
    required this.credentials,
    required this.openStore,
    required this.api,
    required this.notifier,
    this.share,
    this.connector,
    this.supportDir,
    this.platform = 'android',
    this.connectionFactory,
  });

  final CredentialStore credentials;
  final Future<ThreadStore> Function() openStore;
  final HostApi api;
  final Notifier notifier;
  final ShareChannel? share;
  final WsConnector? connector;

  /// Directory for the cached avatar (null: don't cache).
  final Future<Directory> Function()? supportDir;
  final String platform;

  /// Tests can tune timers.
  final Connection Function(ConnectionConfig config, ConnectionDelegate delegate)? connectionFactory;

  AppPhase phase = AppPhase.loading;
  Pairing? pairing;
  late ThreadStore store;
  Connection? _conn;
  ConnSnapshot connState = const ConnSnapshot(phase: ConnPhase.idle);

  /// Set while we can't reach the host; cleared on welcome.
  DateTime? offlineSince;
  bool _everOnline = false;

  String? activity;
  bool typing = false;
  int waiting = 0;
  bool foreground = true;
  bool welcomePending = false;
  NotifyPrefs prefs = const NotifyPrefs();
  final openRayneo = OpenRayneo();

  /// Why we're back on the pairing screen (4401 etc.).
  String? unpairedReason;

  String? avatarPath;
  final _events = StreamController<UiEvent>.broadcast();
  Stream<UiEvent> get events => _events.stream;

  /// Share that arrived before the UI was ready.
  ShowShare? pendingShare;
  NotificationTap? _pendingTap;

  String get agentName => store.meta('ui.agentName') ?? store.meta('agent.name') ?? '她';
  String? get avatarUrl => store.meta('agent.avatarUrl');
  bool get isOnline => connState.phase == ConnPhase.online;
  bool get isOffline => offlineSince != null || connState.phase == ConnPhase.stopped;
  bool get isConnecting => !isOnline && !isOffline;

  List<ThreadItem> get threadItems => store.threadItems;
  List<ThreadItem> get pendingApprovals => store.pendingApprovals;

  // ---- lifecycle ---------------------------------------------------------

  Future<void> init() async {
    store = await openStore();
    final p = store.meta('notify.prefs');
    if (p != null) prefs = NotifyPrefs.fromJson(jsonDecode(p) as Map<String, dynamic>);
    refreshSoundPreferences();
    await notifier.init(_onNotificationTap);
    WidgetsBinding.instance.addObserver(this);
    final path = store.meta('agent.avatarPath');
    if (path != null && File(path).existsSync()) avatarPath = path;

    pairing = await credentials.load();
    phase = pairing == null ? AppPhase.unpaired : AppPhase.paired;
    notifyListeners();
    if (pairing != null) _startConnection();

    final tap = await notifier.launchTap();
    if (tap != null) _onNotificationTap(tap);

    final s = share;
    if (s != null) {
      s.init();
      s.shares.listen(_onShare);
      final first = await s.initial();
      if (first != null) _onShare(first);
    }
  }

  void refreshSoundPreferences() {
    final local = notifier;
    if (local is LocalNotifier) {
      local.sound = {
        for (final key in ['4', 'gentle', '3', '2', 'vibrate']) key: store.meta('ui.sound.$key'),
      };
    }
    notifyListeners();
  }

  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _conn?.stop();
    _events.close();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final fg = state == AppLifecycleState.resumed;
    if (fg == foreground) return;
    foreground = fg;
    if (fg) _conn?.retryNow();
    notifyListeners();
  }

  void _startConnection() {
    final p = pairing!;
    final cfg = ConnectionConfig(baseUrl: p.baseUrl, token: p.token, device: p.device);
    _conn = connectionFactory?.call(cfg, this) ??
        Connection(config: cfg, delegate: this, connector: connector, log: (s) => debugPrint('[conn] $s'));
    _everOnline = false;
    _conn!.start();
  }

  Future<void> retry() async {
    if (connState.phase == ConnPhase.stopped && connState.stopReason == StopReason.replaced) {
      _startConnection();
    } else {
      _conn?.retryNow();
    }
  }

  // ---- pairing -----------------------------------------------------------

  Future<void> pairWith(Uri base, String code, {String? deviceName}) async {
    final device = DeviceInfo(
      id: await credentials.deviceId(),
      name: (deviceName == null || deviceName.trim().isEmpty) ? defaultDeviceName : deviceName.trim(),
      platform: platform,
    );
    final res = await api.pair(base, code, device);
    await _conn?.stop();
    await store.clear();
    await notifier.cancelAll();
    final p = Pairing(baseUrl: base, token: res.token, device: device);
    await credentials.save(p);
    await store.setMeta('agent.name', res.agent.name);
    await store.setMeta('agent.avatarUrl', res.agent.avatarUrl);
    await store.setMeta('notify.prefs', jsonEncode(prefs.toJson()));
    pairing = p;
    welcomePending = true;
    unpairedReason = null;
    phase = AppPhase.paired;
    activity = null;
    typing = false;
    waiting = 0;
    offlineSince = null;
    notifyListeners();
    unawaited(_refreshAvatar());
    _startConnection();
  }

  String get defaultDeviceName => platform == 'ios' ? '我的 iPhone' : '我的 Android 手机';

  void finishWelcome() {
    welcomePending = false;
    notifyListeners();
  }

  /// Forget the pairing on this phone. The host keeps its side until it is
  /// removed there (protocol v1 has no app-initiated unpair).
  Future<void> unpair({String? reason}) async {
    await _conn?.stop();
    _conn = null;
    await credentials.clear();
    await store.clear();
    await notifier.cancelAll();
    avatarPath = null;
    pairing = null;
    unpairedReason = reason;
    activity = null;
    typing = false;
    waiting = 0;
    offlineSince = null;
    connState = const ConnSnapshot(phase: ConnPhase.idle);
    phase = AppPhase.unpaired;
    notifyListeners();
  }

  // ---- sending -----------------------------------------------------------

  Future<void> sendMessage(String text, {List<OutgoingFile> files = const [], String? replyTo, String? topic}) async {
    final p = pairing;
    if (p == null) throw SendException('还没配对');
    if (text.trim().isEmpty && files.isEmpty) return;
    final attachments = <Attachment>[];
    final local = <String, String>{};
    for (final f in files) {
      final File file = File(f.path);
      final String id;
      try {
        final bytes = await file.readAsBytes();
        id = await api.uploadFile(p.baseUrl, p.token, bytes, mime: f.mime, name: f.name);
        attachments.add(Attachment(id: id, kind: f.kind, mime: f.mime, name: f.name, size: f.size ?? bytes.length));
      } on HostApiException catch (e) {
        throw SendException(e.unauthorized ? '配对失效了' : '附件传不上去，连上主机再试');
      } on FileSystemException {
        throw SendException('读不了这个文件');
      }
      local[id] = f.path;
    }
    final m = MessageFrame(clientId: uuidV4(), text: text.trim(), attachments: attachments, replyTo: replyTo, topic: topic);
    await store.addOutgoing(m, localPaths: local);
    _conn?.sendClientFrame(m);
    notifyListeners();
  }

  /// A button on a deliver / approval was pressed (in the app or on a notification).
  Future<void> pressButton(String key, String buttonId) async {
    final a = ActionFrame(clientId: uuidV4(), key: key, buttonId: buttonId);
    await store.addAction(a);
    _conn?.sendClientFrame(a);
    notifyListeners();
  }

  /// Put a pinned approval away by hand (answered elsewhere, no state came).
  Future<void> dismissApproval(String key) async {
    await store.dismissApproval(key);
    unawaited(notifier.cancel(key));
    notifyListeners();
  }

  bool isQueued(ThreadItem outgoing) => !outgoing.accepted;

  Uri fileUrl(String id) => api.fileUrl(pairing!.baseUrl, id);
  Map<String, String> get authHeaders => pairing == null ? const {} : api.authHeaders(pairing!.token);

  Future<Uri?> respondToCall(String key, {required bool answer}) async {
    final paired = pairing;
    if (paired == null) return null;
    final url = await api.respondToCall(paired.baseUrl, paired.token, key, answer: answer);
    await notifier.cancel(key);
    return url;
  }

  Future<Uri?> startVoiceCall() async {
    final paired = pairing;
    return paired == null ? null : api.startCall(paired.baseUrl, paired.token);
  }

  Future<void> declineDesignedCall(String key, {required bool remind}) async {
    final item = store.item(key);
    if (item?.type != ItemType.deliver || item == null) return;
    if (remind) {
      await notifier.show(item, NotifyForm.ring, agentName: agentName, avatarPath: avatarPath);
      return;
    }
    if (item.deliver.callExpiresAt == null) return;
    await respondToCall(key, answer: false);
    await store.setMeta('call.handled.$key', 'dismissed');
  }

  Future<Uint8List> downloadAttachment(String id) {
    final paired = pairing!;
    return api.download(api.fileUrl(paired.baseUrl, id), paired.token);
  }

  Future<void> setPrefs(NotifyPrefs p) async {
    prefs = p;
    await store.setMeta('notify.prefs', jsonEncode(p.toJson()));
    notifyListeners();
  }

  Future<void> setUiPreference(String key, String? value) async {
    await store.setMeta('ui.$key', value);
    notifyListeners();
  }

  bool get gentleCallsPaused {
    final until = DateTime.tryParse(store.meta('ui.pause-gentle-until') ?? '');
    return until != null && clock.now().isBefore(until);
  }

  // ---- shares & notification taps ----------------------------------------

  void _onShare(SharePayload p) {
    final ev = ShowShare(p);
    if (phase != AppPhase.paired) {
      pendingShare = ev;
      _events.add(const Toast('先配对，再分享给她'));
      return;
    }
    pendingShare = ev;
    _events.add(ev);
    notifyListeners();
  }

  ShowShare? takePendingShare() {
    final s = pendingShare;
    pendingShare = null;
    return s;
  }

  Future<void> backToShareSource() async => share?.backToSource();

  void _onNotificationTap(NotificationTap t) {
    if (phase != AppPhase.paired) {
      _pendingTap = t;
      return;
    }
    final item = store.item(t.key);
    if (t.buttonId != null) {
      unawaited(pressButton(t.key, t.buttonId!));
      unawaited(notifier.cancel(t.key));
    } else if (t.isCall || (item?.type == ItemType.deliver && item?.deliver.callExpiresAt != null)) {
      openCall(t.key);
    } else if (t.isApproval || store.item(t.key)?.isPendingApproval == true) {
      _events.add(OpenApproval(t.key));
    }
  }

  void openCall(String key) {
    final item = store.item(key);
    if (item == null || item.type != ItemType.deliver) return;
    final expiry = DateTime.tryParse(item.deliver.callExpiresAt ?? '');
    if (expiry == null || clock.now().isBefore(expiry)) {
      _events.add(OpenCall(key));
    } else {
      _events.add(const Toast('来电已结束'));
    }
  }

  /// UI calls this once it listens to [events].
  void flushPending() {
    final t = _pendingTap;
    _pendingTap = null;
    if (t != null) _onNotificationTap(t);
  }

  Future<void> requestNotificationPermission() async {
    await notifier.requestPermission();
    notifyListeners();
  }

  Future<void> requestFullScreenPermission() async {
    await notifier.requestFullScreenPermission();
    notifyListeners();
  }

  // ---- ConnectionDelegate ------------------------------------------------

  @override
  int get lastSeq => store.lastSeq;

  @override
  Future<void> storeSeqFrame(SeqFrame frame) async {
    final res = await store.applySeqFrame(frame);
    if (frame is ApprovalStateFrame) unawaited(notifier.cancel(frame.key));
    if (res.isNew && frame is! ApprovalStateFrame) {
      final at = DateTime.tryParse(res.item.at);
      final now = clock.now();
      final age = at == null ? Duration.zero : now.difference(at);
      final expiresAt = frame is DeliverFrame ? DateTime.tryParse(frame.callExpiresAt ?? '') : null;
      final gentle = frame is DeliverFrame && expiresAt != null && frame.callTone != 'urgent';
      final mutedGentle = gentle && (gentleCallsPaused || store.meta('ui.call-frequency') == '0');
      if (mutedGentle) await store.setMeta('call.handled.${res.item.id}', 'quiet');
      final form = mutedGentle || (expiresAt != null && !now.isBefore(expiresAt))
          ? NotifyForm.none
          : decideNotification(item: res.item, foreground: foreground, age: age, prefs: prefs);
      if (Platform.isAndroid && !gentle && age < const Duration(minutes: 5) &&
          (expiresAt == null || now.isBefore(expiresAt))) {
        if (frame is ApprovalFrame) unawaited(_pushToGlasses(frame.title, frame.body, 3, now));
        if (frame is DeliverFrame && frame.kind != DeliverKind.reply && frame.tier > 0) {
          unawaited(_pushToGlasses(agentName, frame.text, frame.tier, now));
        }
      }
      if (form == NotifyForm.callInApp) {
        _events.add(OpenCall(res.item.id));
      } else if (form != NotifyForm.none) {
        unawaited(notifier.show(res.item, form, agentName: agentName, avatarPath: avatarPath));
      }
    }
    if (frame is DeliverFrame) typing = false;
    notifyListeners();
  }

  Future<void> _pushToGlasses(String title, String text, int tier, DateTime at) async {
    if (!await openRayneo.push(title, text, tier)) return;
    if (phase != AppPhase.paired) return;
    final encoded = store.meta('rayneo.activity');
    final entries = encoded == null ? <Object?>[] : jsonDecode(encoded) as List<dynamic>;
    await store.setMeta('rayneo.activity', jsonEncode([
      {'title': '已发往眼镜 · $title', 'at': at.toIso8601String()},
      ...entries.take(49),
    ]));
    notifyListeners();
  }

  @override
  Future<void> hostSeqBehind(int hostSeq) => store.resetLastSeq(hostSeq);

  @override
  List<ClientFrame> pendingClientFrames() => store.outbox;

  @override
  Future<void> accepted(AcceptedFrame frame) async {
    await store.markAccepted(frame.clientId);
    notifyListeners();
  }

  @override
  void welcome(WelcomeFrame frame) {
    final oldUrl = avatarUrl;
    unawaited(store.setMeta('agent.name', frame.agent.name));
    unawaited(store.setMeta('agent.avatarUrl', frame.agent.avatarUrl));
    if (oldUrl != frame.agent.avatarUrl || avatarPath == null) unawaited(_refreshAvatar(url: frame.agent.avatarUrl));
  }

  @override
  void ephemeral(Frame frame) {
    switch (frame) {
      case StatusFrame():
        activity = (frame.activity?.trim().isEmpty ?? true) ? null : frame.activity!.trim();
        typing = frame.typing;
      case BadgeFrame():
        waiting = frame.waiting < 0 ? 0 : frame.waiting;
      default:
        return;
    }
    notifyListeners();
  }

  @override
  void stateChanged(ConnSnapshot s) {
    connState = s;
    switch (s.phase) {
      case ConnPhase.online:
        _everOnline = true;
        offlineSince = null;
      case ConnPhase.waiting:
        offlineSince ??= clock.now();
        typing = false;
      case ConnPhase.stopped:
        offlineSince ??= clock.now();
        typing = false;
        if (s.stopReason == StopReason.unauthorized) {
          unawaited(unpair(reason: '配对失效了，再扫一次码就好'));
          return;
        }
      default:
        break;
    }
    notifyListeners();
  }

  bool get everOnline => _everOnline;

  Future<void> _refreshAvatar({String? url}) async {
    final p = pairing;
    final dirFn = supportDir;
    if (p == null || dirFn == null) return;
    final target = resolveAvatarUrl(p.baseUrl, url ?? avatarUrl ?? '');
    try {
      final bytes = await api.download(target, p.token, sendAuth: sameOrigin(target, p.baseUrl));
      final dir = await dirFn();
      final file = File('${dir.path}/avatar-${notificationIdFor(target.toString())}.png');
      await file.writeAsBytes(bytes, flush: true);
      final old = avatarPath;
      avatarPath = file.path;
      await store.setMeta('agent.avatarPath', file.path);
      if (old != null && old != file.path) {
        try {
          File(old).deleteSync();
        } catch (_) {}
      }
      notifyListeners();
    } catch (e) {
      debugPrint('[avatar] ${e.runtimeType}');
    }
  }
}
