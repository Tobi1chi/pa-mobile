// App state: pairing, the connection, the local store, notifications and
// shares, glued together for the UI. The app is a channel: it renders what
// the host sends and returns the user's words and choices.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';

import '../media/voice_note.dart';
import '../net/connection.dart';
import '../net/host_api.dart';
import '../net/openrayneo.dart';
import '../net/remote_transport.dart';
import '../net/ws_channel.dart';
import '../notify/android_sync.dart';
import '../notify/notifier.dart';
import '../notify/tier_policy.dart';
import '../protocol/frames.dart';
import '../protocol/pair_uri.dart';
import '../share/share_channel.dart';
import '../store/thread_store.dart';
import '../ui/resource_pack.dart';
import '../util/uuid.dart';
import 'credentials.dart';
import 'edge_sync.dart';
import 'host_settings.dart';
import 'native_runtime.dart';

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

class ActivityDetached extends UiEvent {
  const ActivityDetached();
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
    this.androidSync,
    this.native,
  });

  final CredentialStore credentials;
  final Future<ThreadStore> Function() openStore;
  final HostApi api;
  final Notifier notifier;
  final AndroidSync? androidSync;
  final NativeRuntime? native;
  bool get nativeActive => native != null && pairing?.remote != null;
  bool _binding = false;
  late final EdgeSync? edge = androidSync == null ? null : EdgeSync(
    (batch) => mobileData('/pa-app/mobile/edge/sync', values: batch),
    nativeRefresh: native == null ? null : () {
      if (nativeActive) unawaited(native!.refreshEdge());
    },
  );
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
  late final packs = ResourcePackManager(store, refreshSoundPreferences, supportDir: supportDir);
  Connection? _conn;
  RemoteTunnel? _tunnel;
  Future<RemoteTunnel>? _openingTunnel;
  int _routeGeneration = 0;
  bool _hasRoute = true;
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
  bool _ready = false;
  final _submittingApprovals = <String>{};

  /// Days since this phone was paired (1-based), falling back to the oldest
  /// item for installs paired before the date was recorded.
  int? get daysTogether {
    final since = DateTime.tryParse(store.meta('pair.since') ?? '') ?? store.items.firstOrNull?.time;
    if (since == null) return null;
    final now = DateTime.now();
    final a = DateTime(since.toLocal().year, since.toLocal().month, since.toLocal().day);
    return DateTime(now.year, now.month, now.day).difference(a).inDays + 1;
  }

  String get agentName => store.meta('ui.agentName') ?? store.meta('agent.name') ?? '她';
  String? get avatarUrl => store.meta('agent.avatarUrl');
  bool get isOnline => connState.phase == ConnPhase.online;
  bool get isOffline => offlineSince != null || connState.phase == ConnPhase.stopped;
  bool get isConnecting => !isOnline && !isOffline;

  List<ThreadItem> get threadItems => store.threadItems;
  List<ThreadItem> get pendingApprovals => store.pendingApprovals;

  // ---- lifecycle ---------------------------------------------------------

  Future<void> init() async {
    androidSync?.init(
      activityReady: () {
        if (_ready) unawaited(_readActivityInputs());
      },
      activityDetached: () {
        _events.add(const ActivityDetached());
      },
      networkChanged: (available) {
        _hasRoute = available;
        if (_disposed || pairing == null) return;
        if (!available) {
          _routeGeneration++;
          _openingTunnel = null;
        }
        _conn?.networkChanged(available);
      },
    );
    if (androidSync != null || native != null) {
      foreground = WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    }
    WidgetsBinding.instance.addObserver(this);
    store = await openStore();
    try {
      await packs.init();
    } on Exception {
      packs.warning = '本机材质包读取失败，使用默认外观';
    }
    final p = store.meta('notify.prefs');
    if (p != null) prefs = NotifyPrefs.fromJson(jsonDecode(p) as Map<String, dynamic>);
    refreshSoundPreferences();
    await notifier.init(_onNotificationTap);
    final path = store.meta('agent.avatarPath');
    if (path != null && File(path).existsSync()) avatarPath = path;

    pairing = await credentials.load();
    final revoked = store.meta('native.revoked');
    if (pairing != null && revoked != null && revoked == store.meta('edge.scope')) {
      await unpair(reason: '配对已被主机撤销，请重新扫码');
    }
    if (!nativeActive) await native?.unbind();
    await _bindEdge();
    phase = pairing == null ? AppPhase.unpaired : AppPhase.paired;
    notifyListeners();
    if (pairing != null) {
      await _startConnection();
    } else {
      _syncService();
    }

    final s = share;
    if (s != null) {
      s.init();
      s.shares.listen(_onShare);
    }
    if (nativeActive && rayHubEnabled) _startRayHub();
    _ready = true;
    await _readActivityInputs();
  }

  Future<void> _readActivityInputs() async {
    final sync = androidSync;
    if (sync != null) {
      await sync.consumeNotification();
    } else {
      final tap = await notifier.launchTap();
      if (tap != null) _onNotificationTap(tap);
    }
    final first = await share?.initial();
    if (first != null) _onShare(first);
  }

  void _syncService() {
    if (nativeActive) return;
    final p = pairing;
    edge?.connection(p?.remote != null && isOnline);
    unawaited(androidSync?.connection(p?.baseUrl.host, connState.phase,
        offline: connState.lastError == 'offline'));
  }

  Future<void> _bindEdge() async {
    if (pairing?.remote == null) return edge?.bind(null);
    // The local store is cleared on every pairing change. Never reuse the
    // device ID or credentials as a program namespace.
    var scope = store.meta('edge.scope');
    if (scope == null) {
      scope = uuidV4();
      await store.setMeta('edge.scope', scope);
    }
    if (!nativeActive) await edge?.bind(scope);
  }

  void refreshSoundPreferences() {
    final local = notifier;
    if (local is LocalNotifier) {
      local.packSound = {
        for (final key in ['4', 'gentle', '3']) key: store.meta('pack.sound.$key'),
      };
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
    _rayTimer?.cancel();
    _disposed = true;
    native?.dispose();
    edge?.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _conn?.stop();
    unawaited(_tunnel?.close());
    _events.close();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final fg = state == AppLifecycleState.resumed;
    if (fg == foreground) return;
    foreground = fg;
    if (nativeActive) {
      if (!_binding && connState.lastError != 'native-bind') unawaited(native!.visibility(fg));
      if (fg && connState.lastError == 'native-bind') {
        unawaited(_startConnection());
      } else if (fg) {
        unawaited(_reloadNative());
      }
    } else if (fg) {
      _conn?.checkConnection();
    }
    notifyListeners();
  }

  Future<void> _reloadNative([String? key]) async {
    final scope = store.meta('edge.scope');
    if (scope == null || !nativeActive) return;
    await store.refreshNative(scope, id: key);
    notifyListeners();
  }

  Future<void> _receiveNative(Frame frame, bool isNew) async {
    final bound = pairing;
    switch (frame) {
      case SeqFrame():
        await _reloadNative(frame.key);
        if (!identical(bound, pairing)) return;
        final item = store.item(frame.key);
        if (item != null) await _present(frame, ApplyResult(item: item, isNew: isNew));
      case AcceptedFrame():
        await _reloadNative('out:${frame.clientId}');
      case WelcomeFrame():
        await welcome(frame);
        await _reloadNative();
      default:
        ephemeral(frame);
    }
  }

  Future<void> _startConnection() async {
    final p = pairing!;
    _everOnline = false;
    if (nativeActive) {
      if (_binding) return;
      _binding = true;
      try {
        final keys = await credentials.clientNoiseKeypair();
        if (!identical(p, pairing)) return;
        final initialForeground = foreground;
        await native!.bind(
          pairing: p,
          keys: keys,
          scope: store.meta('edge.scope')!,
          dbPath: store.path,
          foreground: foreground,
          onState: (s, path) {
            if (!identical(p, pairing)) return;
            if (s.phase == ConnPhase.online) {
              if (remoteTunnel == null) _tunnel = native!.tunnel(path ?? 'relay');
              if (path != null) _tunnel!.transportPath = path;
            } else {
              unawaited(_tunnel?.close());
              _tunnel = null;
            }
            stateChanged(s);
          },
          onFrame: _receiveNative,
          onCallHandled: () => _reloadNative(),
        );
        if (!identical(p, pairing)) return;
        if (initialForeground != foreground) await native!.visibility(foreground);
        await _reloadNative();
      } on PlatformException {
        if (identical(p, pairing)) {
          stateChanged(const ConnSnapshot(phase: ConnPhase.waiting, lastError: 'native-bind'));
        }
      } finally {
        _binding = false;
      }
      return;
    }
    final version = await androidSync?.clientVersion();
    if (!identical(p, pairing) || _disposed) return;
    final cfg = ConnectionConfig(baseUrl: p.baseUrl, token: p.token, device: p.device,
        client: {'runtime': 'dart', ...?version});
    final effectiveConnector = connector ?? (p.remote == null ? null : _remoteWsConnector(p));
    _conn = connectionFactory?.call(cfg, this) ??
        Connection(config: cfg, delegate: this, connector: effectiveConnector, log: (s) => debugPrint('[conn] $s'));
    if (!_hasRoute) _conn!.networkChanged(false);
    _conn!.start();
  }

  /// Active encrypted Noise IK control tunnel when paired via pa-remote.
  RemoteTunnel? get remoteTunnel => _tunnel != null && !_tunnel!.isClosed ? _tunnel : null;

  /// Ensures a live Noise IK tunnel exists for on-demand Iroh media sessions.
  Future<RemoteTunnel> ensureRemoteTunnel() async {
    final existing = remoteTunnel;
    if (existing != null) return existing;
    final p = pairing;
    if (_disposed || p == null || p.remote == null) {
      throw StateError('当前设备未通过 pa-remote 配对');
    }
    if (nativeActive) throw const SocketException('等待主机连接');
    final generation = _routeGeneration;
    return _openingTunnel ??= _connectTunnel(p, generation).whenComplete(() {
      if (identical(pairing, p) && generation == _routeGeneration) _openingTunnel = null;
    });
  }

  Future<RemoteTunnel> _connectTunnel(Pairing p, int generation) async {
    final kp = await credentials.clientNoiseKeypair();
    final tunnel = await RemoteTunnel.connect(
      endpoint: p.remote!,
      deviceId: p.device.id,
      clientKeypair: kp,
    );
    if (_disposed || !identical(pairing, p) || generation != _routeGeneration) {
      await tunnel.close();
      throw StateError('配对已变更');
    }
    _tunnel = tunnel;
    return tunnel;
  }

  WsConnector _remoteWsConnector(Pairing p) => (Uri _) async {
        if (!identical(pairing, p)) throw StateError('配对已变更');
        final tunnel = await ensureRemoteTunnel();
        return tunnel.openWebSocket('/pa-app/ws');
      };

  Future<void> retry() async {
    if (nativeActive) {
      if (connState.lastError == 'native-bind') return _startConnection();
      return native!.retry();
    }
    if (connState.phase == ConnPhase.stopped && connState.stopReason == StopReason.replaced) {
      _startConnection();
    } else {
      _conn?.retryNow();
    }
  }

  // ---- pairing -----------------------------------------------------------

  Future<void> pairWithTarget(PairTarget target, {String? deviceName}) async {
    if (target.remote != null) {
      await pairWithRemote(target.remote!, target.code, deviceName: deviceName);
    } else {
      await pairWith(target.baseUrl, target.code, deviceName: deviceName);
    }
  }

  Future<void> pairWithRemote(RemoteEndpoint remote, String code, {String? deviceName}) async {
    final device = DeviceInfo(
      id: await credentials.deviceId(),
      name: (deviceName == null || deviceName.trim().isEmpty) ? defaultDeviceName : deviceName.trim(),
      platform: platform,
    );
    final kp = await credentials.clientNoiseKeypair();
    final res = await api.pairRemote(remote, code, device, clientKeypair: kp);
    await _finishPairing(Pairing(baseUrl: remote.preferredBaseUrl, token: res.token, device: device, remote: remote), res);
  }

  Future<void> pairWith(Uri base, String code, {String? deviceName}) async {
    final device = DeviceInfo(
      id: await credentials.deviceId(),
      name: (deviceName == null || deviceName.trim().isEmpty) ? defaultDeviceName : deviceName.trim(),
      platform: platform,
    );
    final res = await api.pair(base, code, device);
    await _finishPairing(Pairing(baseUrl: base, token: res.token, device: device), res);
  }

  Future<void> _finishPairing(Pairing p, PairResult res) async {
    await native?.unbind();
    pairing = null;
    await edge?.bind(null);
    _openingTunnel = null;
    await _conn?.stop();
    await _conn?.idle;
    _conn = null;
    await _tunnel?.close();
    _tunnel = null;
    await credentials.clear();
    await store.clear(keepAppearance: true);
    await _clearVoiceNotes();
    await notifier.cancelAll();
    _pendingTap = null;
    avatarPath = null;
    _everOnline = false;
    connState = const ConnSnapshot(phase: ConnPhase.idle);
    await credentials.save(p);
    await store.setMeta('agent.name', res.agent.name);
    await store.setMeta('agent.avatarUrl', res.agent.avatarUrl);
    await store.setMeta('notify.prefs', jsonEncode(prefs.toJson()));
    await store.setMeta('pair.since', DateTime.now().toUtc().toIso8601String());
    pairing = p;
    await _bindEdge();
    welcomePending = true;
    unpairedReason = null;
    phase = AppPhase.paired;
    activity = null;
    typing = false;
    waiting = 0;
    offlineSince = null;
    notifyListeners();
    await _startConnection();
    if (!nativeActive) unawaited(_refreshAvatar());
  }

  String get defaultDeviceName => platform == 'ios' ? '我的 iPhone' : '我的 Android 手机';

  void finishWelcome() {
    welcomePending = false;
    notifyListeners();
  }

  /// Recordings belong to the pairing they were made for (media/voice_note.dart).
  Future<void> _clearVoiceNotes() async {
    final root = await supportDir?.call();
    if (root == null) return;
    try {
      final notes = Directory('${root.path}/voice');
      if (await notes.exists()) await notes.delete(recursive: true);
    } on FileSystemException {
      // A file still in use goes with the next pairing change.
    }
  }

  /// Forget the pairing on this phone. The host keeps its side until it is
  /// removed there (protocol v1 has no app-initiated unpair).
  Future<void> unpair({String? reason}) async {
    if (pairing == null) return;
    _rayTimer?.cancel();
    await native?.unbind();
    pairing = null;
    _openingTunnel = null;
    _syncService();
    await edge?.bind(null);
    await androidSync?.clearSignals();
    final connection = _conn;
    _conn = null;
    await _tunnel?.close();
    _tunnel = null;
    await connection?.stop();
    await connection?.idle;
    await credentials.clear();
    await store.clear(keepAppearance: true);
    await _clearVoiceNotes();
    await notifier.cancelAll();
    avatarPath = null;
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

  Future<void> queueFiles(List<OutgoingFile> files, {MessageFrame? message}) async {
    try {
      await native!.transfer('queueFiles', {
        'destination': message == null ? 'device.inbox' : 'pa.chat',
        if (message != null) 'message': message.toJson(),
        'parts': [for (final f in files) {'path': f.path, 'name': f.name ?? 'file', 'mime': f.mime}],
      });
    } on PlatformException catch (e) {
      throw SendException(e.message ?? '文件无法加入传输队列');
    }
  }

  Future<void> sendMessage(String text, {List<OutgoingFile> files = const [], String? replyTo, String? topic}) async {
    final p = pairing;
    if (p == null) throw SendException('还没配对');
    if (text.trim().isEmpty && files.isEmpty) return;
    if (files.isNotEmpty && nativeActive && (!isOnline || (await native!.hubStatus())['hub'] == true)) {
      if (!identical(p, pairing)) throw SendException('配对已变更');
      await queueFiles(files, message: MessageFrame(clientId: uuidV4(), text: text.trim(), replyTo: replyTo, topic: topic));
      // A voice message sent while online already shows in the thread.
      if (!isOnline || files.any((f) => f.mime != voiceNoteMime)) _events.add(const Toast('文件已加入传输队列'));
      return;
    }
    if (files.isNotEmpty && !isOnline) {
      throw SendException('附件需要连接主机后发送，草稿已保留');
    }
    final attachments = <Attachment>[];
    final local = <String, String>{};
    for (final f in files) {
      final File file = File(f.path);
      final String id;
      try {
        final bytes = await file.readAsBytes();
        id = p.remote != null
            ? await api.uploadFileViaTunnel(await ensureRemoteTunnel(), p.token, bytes, mime: f.mime, name: f.name)
            : await api.uploadFile(p.baseUrl, p.token, bytes, mime: f.mime, name: f.name);
        attachments.add(Attachment(id: id, kind: f.kind, mime: f.mime, name: f.name, size: f.size ?? bytes.length));
      } on HostApiException catch (e) {
        throw SendException(e.unauthorized ? '配对失效了' : '附件传不上去，连上主机再试');
      } on FileSystemException {
        throw SendException('读不了这个文件');
      } on IOException {
        throw SendException('附件传不上去，连上主机再试');
      } on TimeoutException {
        throw SendException('附件发送超时，稍后再试');
      }
      local[id] = f.path;
    }
    if (!identical(pairing, p)) throw SendException('配对已变更，请重新发送');
    final m = MessageFrame(clientId: uuidV4(), text: text.trim(), attachments: attachments, replyTo: replyTo, topic: topic);
    if (nativeActive) {
      try {
        await native!.enqueue(m, local);
      } on PlatformException {
        throw SendException('未能保存消息，草稿已保留');
      }
      return _reloadNative('out:${m.clientId}');
    }
    await store.addOutgoing(m, localPaths: local);
    _conn?.sendClientFrame(m);
    notifyListeners();
  }

  /// A button on a deliver / approval was pressed (in the app or on a notification).
  Future<void> pressButton(String key, String buttonId) async {
    if (pairing == null) return;
    final item = store.item(key);
    final approval = item?.type == ItemType.approval;
    if (approval) {
      final expiry = DateTime.tryParse(item!.approval.expiresAt ?? '');
      if (!item.isPendingApproval) return;
      if (expiry != null && !clock.now().isBefore(expiry)) {
        if (foreground) _events.add(const Toast('审批已过期'));
        notifyListeners();
        return;
      }
      if (item.chosenButton != null || !_submittingApprovals.add(key)) return;
    }
    final a = ActionFrame(clientId: uuidV4(), key: key, buttonId: buttonId);
    try {
      if (nativeActive) {
        try {
          await native!.enqueue(a);
        } on PlatformException {
          _events.add(const Toast('未能提交，请确认审批是否仍有效'));
        }
        await _reloadNative(key);
        return;
      }
      await store.addAction(a);
    } finally {
      if (approval) _submittingApprovals.remove(key);
    }
    _conn?.sendClientFrame(a);
    notifyListeners();
  }

  /// Put a pinned approval away by hand (answered elsewhere, no state came).
  Future<void> dismissApproval(String key) async {
    if (nativeActive) {
      await native!.dismiss(key);
      await _reloadNative(key);
    } else {
      await store.dismissApproval(key);
    }
    unawaited(notifier.cancel(key));
    notifyListeners();
  }

  bool isQueued(ThreadItem outgoing) => !outgoing.accepted;

  Uri fileUrl(String id) => api.fileUrl(pairing!.baseUrl, id);
  Map<String, String> get authHeaders => pairing == null ? const {} : api.authHeaders(pairing!.token);

  Future<Uri?> respondToCall(String key, {required bool answer}) async {
    final paired = pairing;
    if (paired == null) return null;
    final url = paired.remote == null
        ? await api.respondToCall(paired.baseUrl, paired.token, key, answer: answer)
        : await api.respondToCallViaTunnel(await ensureRemoteTunnel(), paired.token, key, answer: answer);
    await notifier.cancel(key);
    return url;
  }

  Future<String> callTicket(String? callKey) async {
    final p = pairing;
    if (p?.remote == null) throw const HostApiException(503);
    final uri = callKey == null
        ? await api.startCallViaTunnel(await ensureRemoteTunnel(), p!.token)
        : await respondToCall(callKey, answer: true);
    final ticket = uri == null ? null : Uri.splitQueryString(uri.fragment)['token'];
    if (ticket == null || ticket.isEmpty || !identical(pairing, p)) throw const HostApiException(409);
    if (callKey != null) {
      await store.setMeta('call.handled.$callKey', 'answered');
      if (!_disposed) notifyListeners();
    }
    return ticket;
  }

  Future<Uint8List> downloadAttachment(String id) async {
    final paired = pairing!;
    if (paired.remote != null) {
      return api.downloadViaTunnel(await ensureRemoteTunnel(), '/pa-app/files/${Uri.encodeComponent(id)}', paired.token);
    }
    return api.download(api.fileUrl(paired.baseUrl, id), paired.token);
  }

  Future<Map<String, dynamic>> loadMobileDashboard() async {
    return mobileData('/pa-app/mobile/dashboard', cacheKey: 'host.dashboard');
  }

  Future<Map<String, dynamic>> mobileData(
    String path, {
    Map<String, Object?>? values,
    String? cacheKey,
  }) async {
    final bytes = await mobileRequest(path, bytes: values == null ? null : Uint8List.fromList(utf8.encode(jsonEncode(values))));
    final raw = utf8.decode(bytes);
    final data = jsonDecode(raw) as Map<String, dynamic>;
    if (cacheKey != null) await store.setMeta(cacheKey, raw);
    return data;
  }

  Future<Uint8List> mobileRequest(String path, {Uint8List? bytes}) async {
    final p = pairing;
    if (p == null || p.remote == null) throw const HostApiException(503, '需要 pa-remote 配对');
    if (!isOnline) throw const HostApiException(0);
    final response = await (await ensureRemoteTunnel()).request(
      bytes == null ? 'GET' : 'POST', path,
      headers: {...api.authHeaders(p.token), if (bytes != null) 'content-type': 'application/json'}, body: bytes,
    );
    if (!identical(pairing, p)) throw const HostApiException(401);
    if (response.status != 200) throw HostApiException(response.status);
    return response.body;
  }

  Map<String, dynamic>? get cachedMobileDashboard {
    return cachedMobileData('host.dashboard');
  }

  Map<String, dynamic>? cachedMobileData(String key) {
    final raw = store.meta(key);
    return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
  }

  HostSettings? get hostSettings => HostSettings.parse(store.meta(hostSettingsKey));

  Future<HostSettings> loadHostSettings() => _hostSettings(null);

  /// Asks the host to store one setting. The host answers with what now applies.
  Future<HostSettings> changeHostSetting(Map<String, Object?> change) => _hostSettings(change);

  /// Whether this pairing can interrupt her.
  bool get canStop => pairing?.remote != null;
  Future<Map<String, dynamic>>? _stopping;
  bool get stopping => _stopping != null;

  /// Ends what she is doing. A second request while one is under way joins it.
  Future<Map<String, dynamic>> stopWork() {
    if (_stopping case final running?) return running;
    final connected = pairing;
    final request = _stopping = mobileData('/pa-app/mobile/stop', values: const {});
    notifyListeners();
    return request.then((result) {
      if (identical(connected, pairing) && result['settled'] == true) typing = false;
      return result;
    }).whenComplete(() {
      _stopping = null;
      if (!_disposed) notifyListeners();
    });
  }

  Future<HostSettings> _hostSettings(Map<String, Object?>? change) async {
    final connected = pairing;
    final raw = utf8.decode(await mobileRequest(
      '/pa-app/mobile/settings',
      bytes: change == null ? null : Uint8List.fromList(utf8.encode(jsonEncode(change))),
    ));
    final settings = HostSettings.parse(raw);
    if (settings == null) throw const HostApiException(502);
    if (identical(connected, pairing)) {
      await store.setMeta(hostSettingsKey, raw);
      notifyListeners();
    }
    return settings;
  }

  Future<void> syncMobileIdentity({String? name, Uint8List? image}) async {
    final connected = pairing;
    final old = store.meta('identity.avatar');
    final Map<String, dynamic> identity;
    if (image != null) {
      final data = await mobileRequest('/pa-app/mobile/avatar', bytes: image);
      identity = jsonDecode(utf8.decode(data)) as Map<String, dynamic>;
    } else {
      identity = await mobileData('/pa-app/mobile/identity', values: name == null ? null : {'name': name});
    }
    if (!identical(connected, pairing)) return;
    final remoteName = identity['name'] as String;
    await store.setMeta('ui.agentName', remoteName);
    final url = identity['avatarUrl'] as String?;
    await store.setMeta('identity.avatar', url);
    if (url != null && (old != url || avatarPath == null)) await _refreshAvatar(url: url);
    notifyListeners();
  }

  Future<void> setPrefs(NotifyPrefs p) async {
    prefs = p;
    await store.setMeta('notify.prefs', jsonEncode(p.toJson()));
    notifyListeners();
  }

  @override
  void didChangePlatformBrightness() {
    if (_ready) unawaited(packs.refreshMode());
  }

  Future<void> setUiPreference(String key, String? value) async {
    await store.setMeta('ui.$key', value);
    if (key == 'display') await packs.refreshMode();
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
      if (phase == AppPhase.loading) _pendingTap = t;
      if (t.isCall && phase != AppPhase.loading) unawaited(androidSync?.clearCallWindow());
      return;
    }
    final item = store.item(t.key);
    if (item == null) {
      if (t.isCall) unawaited(androidSync?.clearCallWindow());
      return;
    }
    if (t.buttonId != null) {
      final buttons = item.type == ItemType.approval
          ? item.approval.buttons
          : item.type == ItemType.deliver ? item.deliver.buttons : const <FrameButton>[];
      if (!buttons.any((button) => button.id == t.buttonId)) return;
      unawaited(pressButton(t.key, t.buttonId!));
      if (item.type != ItemType.approval) unawaited(notifier.cancel(t.key));
    } else if (t.isCall || (item.type == ItemType.deliver && item.deliver.callExpiresAt != null)) {
      openCall(t.key);
    } else if (item.type == ItemType.approval) {
      _events.add(OpenApproval(t.key));
    }
  }

  void openCall(String key) {
    final item = store.item(key);
    if (item == null || item.type != ItemType.deliver || store.meta('call.handled.$key') != null) {
      unawaited(androidSync?.clearCallWindow());
      return;
    }
    final expiry = DateTime.tryParse(item.deliver.callExpiresAt ?? '');
    if (expiry == null || clock.now().isBefore(expiry)) {
      _events.add(OpenCall(key));
    } else {
      unawaited(androidSync?.clearCallWindow());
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
    await _present(frame, await store.applySeqFrame(frame));
  }

  Future<void> _present(SeqFrame frame, ApplyResult res) async {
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
      } else if (form != NotifyForm.none && !nativeActive) {
        unawaited(notifier.show(res.item, form, agentName: agentName, avatarPath: avatarPath));
      }
    }
    if (frame is DeliverFrame) typing = false;
    notifyListeners();
  }

  Timer? _rayTimer;
  bool _polling = false;
  bool get rayHubEnabled => (store.meta('rayneo.hub') ?? '').isNotEmpty;
  Future<void> enableRayHub(bool value) async {
    _rayTimer?.cancel();
    await store.setMeta('rayneo.hub', value ? uuidV4() : '');
    if (value) _startRayHub();
    notifyListeners();
  }

  void _startRayHub() {
    _rayTimer?.cancel();
    _rayTimer = Timer.periodic(const Duration(seconds: 4), (_) => _pollGlasses());
  }

  Future<void> _pollGlasses() async {
    if (_polling || !foreground || !isOnline || !nativeActive || _disposed) return;
    final owner = store.meta('rayneo.hub');
    if (owner == null || owner.isEmpty) return;
    final paired = pairing;
    bool current() => !_disposed && identical(paired, pairing) && foreground &&
        store.meta('rayneo.hub') == owner && openRayneo.port != null;
    Future<Map> post(String op, String id, [Map? data]) =>
        mobileData('/pa-app/mobile/extension', values: {
          'owner': owner, 'app': 'dev.paopen.pa_mobile.openrayneo',
          'op': op, 'id': id, 'method': 'notify', 'data': ?data,
        });
    _polling = true;
    try {
      await openRayneo.load();
      if (!current() || (await native!.hubStatus())['hub'] != true) return;
      final msg = await post('poll', uuidV4());
      if (msg['request'] is! String || !current() ||
          msg['expires'] <= DateTime.now().millisecondsSinceEpoch) {
        return;
      }
      final data = msg['data'];
      final queued = data is Map && data['title'] is String && data['text'] is String &&
          const [1,2,3].contains(data['tier']) &&
          await openRayneo.push(data['title'], data['text'], data['tier']);
      if (!current()) return;
      await post('reply', msg['request'], {'queued': queued});
      if (current()) await post('event.publish', msg['request'], {'queued': queued});
    } on Exception {
      // Host deadlines settle an interrupted call. Never repeat a notification.
    } finally {
      _polling = false;
    }
  }

  Future<void> _pushToGlasses(String title, String text, int tier, DateTime at) async {
    if (!await openRayneo.push(title, text, tier)) return;
    if (phase != AppPhase.paired) return;
    final encoded = store.meta('rayneo.activity');
    final entries = encoded == null ? <Object?>[] : jsonDecode(encoded) as List<dynamic>;
    await store.setMeta('rayneo.activity', jsonEncode([
      {'title': '眼镜应用已排队 · $title', 'at': at.toIso8601String()},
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
  Future<void> welcome(WelcomeFrame frame) async {
    final oldUrl = avatarUrl;
    final current = pairing;
    await store.updateMeta({'agent.name': frame.agent.name, 'agent.avatarUrl': frame.agent.avatarUrl});
    if (_disposed || !identical(current, pairing)) return;
    if (store.meta('identity.avatar') == null && (oldUrl != frame.agent.avatarUrl || avatarPath == null)) {
      unawaited(_refreshAvatar(url: frame.agent.avatarUrl));
    }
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
    final previous = connState;
    connState = s;
    if (previous.phase != s.phase || (previous.lastError == 'offline') != (s.lastError == 'offline')) {
      _syncService();
    }
    switch (s.phase) {
      case ConnPhase.online:
        _everOnline = true;
        offlineSince = null;
      case ConnPhase.waiting:
        unawaited(_tunnel?.close());
        offlineSince ??= clock.now();
        typing = false;
      case ConnPhase.stopped:
        unawaited(_tunnel?.close());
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
      final Uint8List bytes;
      if (p.remote != null) {
        if (target.path != '/pa-app/avatar' && target.path != '/pa-app/mobile/avatar') return;
        bytes = await api.downloadViaTunnel(
          await ensureRemoteTunnel(), '${target.path}${target.hasQuery ? '?${target.query}' : ''}', p.token,
        );
      } else {
        bytes = await api.download(target, p.token, sendAuth: sameOrigin(target, p.baseUrl));
      }
      if (!identical(pairing, p)) return;
      final dir = await dirFn();
      final file = File('${dir.path}/avatar-${notificationIdFor(target.toString())}.png');
      await file.writeAsBytes(bytes, flush: true);
      if (!identical(pairing, p)) return;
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
