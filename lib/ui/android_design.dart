// Android presentation for the December 9 artboards. The WebView renders
// bundled, inert markup. Flutter owns navigation, credentials and host actions.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../protocol/frames.dart';
import '../net/openrayneo.dart';
import '../share/share_channel.dart';
import '../state/pa_controller.dart';
import '../store/thread_store.dart';
import '../util/mime.dart';
import '../util/uuid.dart';
import 'app.dart';
import 'approval_sheet.dart' show inlineButtons, waitLabel;
import 'format.dart';
import 'pair_screen.dart';
import 'settings_screen.dart';
import 'share_sheet.dart' show ComposerFill;
import 'theme.dart';

const _assets = 'assets/android_design';
const androidPanels = [
  'Home', 'Lock', 'Urgent', 'MissYou', 'Meet', 'Call', 'Approval', 'Share',
  'Menu', 'Log', 'Settings', 'Pair', 'Offline', 'Board', 'Events', 'Missed',
  'SetHome', 'SetLook', 'SetSound', 'SetExt', 'SetRayneo',
];

Future<String>? _document;

Future<String> loadAndroidDesignDocument() => _document ??= _loadDesignDocument();

Future<String> _loadDesignDocument() async {
  final results = await Future.wait([
    rootBundle.loadString('$_assets/runtime.css'),
    rootBundle.loadString('$_assets/runtime.js'),
    ...androidPanels.map((name) => rootBundle.loadString('$_assets/${name.toLowerCase()}.html')),
  ]);
  final artwork = await rootBundle.load('$_assets/illustration-1.png');
  final font = await rootBundle.load('$_assets/inter.woff2');
  String dataUrl(String mime, ByteData data) => 'data:$mime;base64,${base64Encode(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes))}';
  final imageUrl = dataUrl('image/png', artwork);
  final css = results[0].replaceAll('__PA_INTER__', dataUrl('font/woff2', font));
  final templates = [
    for (var i = 0; i < androidPanels.length; i++)
      '<template id="panel-${androidPanels[i]}">${results[i + 2].replaceAll('illustration-1.png', imageUrl)}</template>',
  ].join('\n');
  return '''
<!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:">
<style>html,body{margin:0;background:#F6F6FA}#surface{width:390px}*{box-sizing:border-box}</style>
</head><body><div id="surface"></div><style id="shared-css">$css</style>
$templates<script>${results[1]}</script></body></html>
''';
}

class AndroidDesignScreen extends StatefulWidget {
  const AndroidDesignScreen({
    super.key,
    required this.panel,
    this.itemKey,
    this.share,
    this.externalShare = true,
  });

  final String panel;
  final String? itemKey;
  final SharePayload? share;
  final bool externalShare;

  @override
  State<AndroidDesignScreen> createState() => _AndroidDesignScreenState();
}

class _AndroidDesignScreenState extends State<AndroidDesignScreen> {
  late final WebViewController _view;
  bool _ready = false;
  bool _sending = false;
  bool _recording = false;
  bool _callActionPending = false;
  bool _refreshPending = false;
  bool _browserLoadingFailed = false;
  bool _extensionBusy = false;
  int? _textZoom;
  int _draftNonce = 0;
  String _draft = '';
  String _shareIntent = '';
  String? _avatarPath;
  String? _avatar;
  String? _playing;
  final _files = <OutgoingFile>[];
  AudioRecorder? _recorder;
  AudioPlayer? _player;
  String? _missedDismissed;
  Timer? _minute;

  @override
  void initState() {
    super.initState();
    _view = WebViewController()
      ..setBackgroundColor(Pa.bg)
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (request) => request.url == 'about:blank' || request.url.startsWith('data:text/html')
            ? NavigationDecision.navigate
            : NavigationDecision.prevent,
        onPageFinished: (_) {
          if (!mounted) return;
          _ready = true;
          _scheduleRender();
        },
      ))
      ..addJavaScriptChannel('PaMobile', onMessageReceived: (message) => unawaited(_handle(message.message)));
    unawaited(_load());
    if (widget.panel == 'Home') {
      ComposerFill.target.addListener(_receiveDraft);
      _minute = Timer.periodic(const Duration(seconds: 30), (_) => _scheduleRender());
    }
    if (widget.panel == 'SetExt' || widget.panel == 'SetRayneo') {
      WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_refreshExtension()));
      _minute = Timer.periodic(const Duration(seconds: 15), (_) => unawaited(_refreshExtension()));
    }
  }

  Future<void> _refreshExtension() async {
    if (!mounted || _extensionBusy) return;
    await PaScope.read(context).openRayneo.refresh();
    _scheduleRender();
  }

  Future<void> _load() async {
    try {
      final html = await loadAndroidDesignDocument();
      if (mounted) await _view.loadHtmlString(html);
    } catch (_) {
      if (mounted) setState(() => _browserLoadingFailed = true);
    }
  }

  void _receiveDraft() {
    final draft = ComposerFill.target.value;
    if (draft == null) return;
    ComposerFill.target.value = null;
    _draft = draft.$1 ?? '';
    _draftNonce++;
    _files.addAll(draft.$2);
    _scheduleRender();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    PaScope.of(context);
    _scheduleRender();
  }

  @override
  void dispose() {
    ComposerFill.target.removeListener(_receiveDraft);
    _minute?.cancel();
    final recorder = _recorder;
    final player = _player;
    if (recorder != null) unawaited(recorder.dispose());
    if (player != null) unawaited(player.dispose());
    super.dispose();
  }

  void _scheduleRender() {
    if (!_ready || _refreshPending || !mounted) return;
    _refreshPending = true;
    scheduleMicrotask(() async {
      _refreshPending = false;
      if (!mounted) return;
      final c = PaScope.read(context);
      final currentAvatar = c.store.meta('ui.avatarPath') ?? c.avatarPath;
      if (currentAvatar != _avatarPath) {
        _avatarPath = currentAvatar;
        _avatar = null;
        if (currentAvatar != null) {
          unawaited(File(currentAvatar).readAsBytes().then((bytes) {
            if (!mounted || currentAvatar != _avatarPath) return;
            _avatar = 'data:image/png;base64,${base64Encode(bytes)}';
            _scheduleRender();
          }, onError: (Object _) {}));
        }
      }
      final state = _state(c);
      final panel = widget.panel == 'Home'
          ? c.welcomePending ? 'Meet' : c.isOffline ? 'Offline' : state['missed'] == null ? 'Home' : 'Missed'
          : widget.panel;
      state['fontScale'] = MediaQuery.textScalerOf(context).scale(16) / 16;
      state['systemDark'] = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
      final zoom = ((state['fontScale'] as double) * 100).round();
      final engine = _view.platform;
      if (engine is AndroidWebViewController && _textZoom != zoom) {
        _textZoom = zoom;
        await engine.setTextZoom(zoom);
      }
      await _view.runJavaScript('window.paRender(${jsonEncode(panel)},${jsonEncode(state)});');
    });
  }

  Map<String, Object?> _state(PaController c) {
    if (c.phase == AppPhase.loading) return {};
    final now = DateTime.now();
    final today = c.store.items.where((item) {
      final at = item.time;
      return at != null && at.year == now.year && at.month == now.month && at.day == now.day;
    }).toList();
    final latestMissed = c.threadItems.reversed.where((item) {
      if (item.type != ItemType.deliver || item.id == _missedDismissed) return false;
      final until = DateTime.tryParse(item.deliver.callExpiresAt ?? '');
      final handled = c.store.meta('call.handled.${item.id}') != null;
      return until != null && !now.isBefore(until) && now.difference(until) < const Duration(hours: 24) && !handled;
    }).firstOrNull;
    final item = widget.itemKey == null ? null : c.store.item(widget.itemKey!);
    final share = widget.share;
    final glasses = c.openRayneo;
    final rayneoActivity = c.store.meta('rayneo.activity');
    final glassesLog = rayneoActivity == null ? [] : (jsonDecode(rayneoActivity) as List<dynamic>)
        .where((entry) {
          final at = DateTime.parse(entry['at'] as String).toLocal();
          return at.year == now.year && at.month == now.month && at.day == now.day;
        })
        .map((entry) => {'title': entry['title'], 'detail': hm(DateTime.parse(entry['at'] as String).toLocal()), 'kind': '扩展'}).toList();
    return {
      'agent': c.agentName,
      'avatar': _avatar,
      'status': c.isOffline ? '连不上家里的主机' : c.activity ?? (c.typing ? '正在输入…' : c.isOnline ? '在线' : '正在连接…'),
      'offlineTime': c.offlineSince == null ? '离线' : '离线 · ${hm(c.offlineSince!.toLocal())} 起',
      'greeting': now.hour < 11 ? '早上好' : now.hour < 14 ? '中午好' : now.hour < 19 ? '下午好' : '晚上好',
      'greetingDetail': c.pendingApprovals.isEmpty ? '今天没别的要你定' : '${c.pendingApprovals.length} 件事等你点头',
      'connection': c.isOnline ? ['已连接', if (c.connState.rtt != null) '${c.connState.rtt!.inMilliseconds} ms'].join(' · ') : '未连接',
      'messages': c.threadItems.map((item) => _message(item, now)).toList(),
      'approvals': c.pendingApprovals.map(_approval).toList(),
      'approval': item?.type == ItemType.approval ? _approval(item!) : null,
      'lockApproval': c.pendingApprovals.firstOrNull == null ? null : _approval(c.pendingApprovals.first),
      'lockNotice': today.reversed.where((item) => item.type == ItemType.deliver && item.deliver.tier == 2).map(_event).firstOrNull,
      'time': hm(now),
      'date': '${now.month}月${now.day}日 周${['一', '二', '三', '四', '五', '六', '日'][now.weekday - 1]}',
      'call': item?.type == ItemType.deliver ? _call(item!) : null,
      'missed': latestMissed == null ? null : _call(latestMissed),
      'events': today.reversed.where((item) => item.type == ItemType.deliver && item.deliver.kind != DeliverKind.reply)
          .map(_event).toList(),
      'log': [...glassesLog, ...today.reversed.where((item) => item.type == ItemType.approval && item.approvalState != null ||
          item.type == ItemType.deliver && item.deliver.kind == DeliverKind.briefing).map(_event)],
      'completedCount': today.where((item) => item.approvalState != null).length,
      'settings': {
        'call': c.prefs.call,
        'frequency': int.tryParse(c.store.meta('ui.call-frequency') ?? '') ?? 2,
        'paused': c.gentleCallsPaused,
      },
      'look': {
        'theme': c.store.meta('ui.theme') ?? '0',
        'display': c.store.meta('ui.display') ?? '2',
        'avatar': c.store.meta('ui.avatar'),
        'icon': c.store.meta('ui.icon') ?? '0',
      },
      'sound': {
        for (final key in ['4', 'gentle', '3', '2', 'vibrate', 'quietVibrate'])
          key: c.store.meta('ui.sound.$key'),
      },
      'extension': {'port': glasses.port, 'status': glasses.status},
      if (share != null) 'share': {
        'title': share.subject ?? share.text ?? share.files.firstOrNull?.name ?? '分享的内容',
        'source': share.files.firstOrNull?.name ?? Uri.tryParse(share.text ?? '')?.host ?? '',
      },
      'pairError': c.unpairedReason,
      'draft': _draft,
      'draftNonce': _draftNonce,
      'files': _files.map((file) => file.name ?? file.path.split('/').last).toList(),
      'sending': _sending,
      'recording': _recording,
      'playing': _playing,
    };
  }

  Map<String, Object?> _button(FrameButton button) =>
      {'id': button.id, 'label': button.label, 'primary': button.style == ButtonTone.primary};

  Map<String, Object?> _approval(ThreadItem item) {
    final value = item.approval;
    return {
      'key': item.id, 'title': value.title, 'summary': value.body.split('\n').first, 'body': value.body,
      'wait': waitLabel(value), 'answered': item.chosenButton != null || item.approvalState != null,
      'buttons': inlineButtons(value.buttons).map(_button).toList(),
      'allButtons': value.buttons.map(_button).toList(),
    };
  }

  Map<String, Object?> _call(ThreadItem item) {
    final value = item.deliver;
    final lines = value.text.split('\n');
    return {
      'key': item.id, 'title': lines.first, 'summary': lines.skip(1).firstOrNull ?? '',
      'details': lines.skip(1).join('\n'), 'urgentDetail': lines.skip(2).join('\n'),
      'time': item.time == null ? '' : hm(item.time!),
      'buttons': value.buttons.map(_button).toList(),
      'opener': value.opener, 'questions': value.questions,
    };
  }

  Map<String, Object?> _message(ThreadItem item, DateTime now) {
    final deliver = item.type == ItemType.deliver ? item.deliver : null;
    final outgoing = item.type == ItemType.outgoing ? item.outgoing : null;
    final approvalState = item.approvalState;
    final text = deliver?.text ?? outgoing?.text ?? switch (approvalState) {
      ApprovalState.approved => '已同意 · ${item.approval.title}',
      ApprovalState.rejected => '已拒绝 · ${item.approval.title}',
      ApprovalState.handledElsewhere => '已在别处处理 · ${item.approval.title}',
      ApprovalState.expired => '已过期 · ${item.approval.title}',
      null => item.approval.title,
    };
    final expires = DateTime.tryParse(deliver?.callExpiresAt ?? '');
    return {
      'key': item.id, 'text': text, 'mine': outgoing != null, 'queued': outgoing != null && !item.accepted,
      'kind': deliver?.kind.name,
      'approvalState': approvalState?.name,
      'time': item.time == null ? null : hm(item.time!),
      'attachments': (deliver?.attachments ?? outgoing?.attachments ?? const <Attachment>[]).map((file) =>
          {'id': file.id, 'kind': file.kind, 'name': file.name}).toList(),
      'buttons': item.chosenButton == null ? deliver?.buttons.map(_button).toList() : null,
      'call': expires != null && now.isBefore(expires),
    };
  }

  Map<String, Object?> _event(ThreadItem item) {
    final text = item.type == ItemType.deliver ? item.deliver.text : item.approval.title;
    return {
      'key': item.id, 'title': text.split('\n').first,
      'detail': item.time == null ? '' : hm(item.time!),
      'kind': item.type == ItemType.approval ? '审批' : '消息',
      'tier': item.type == ItemType.approval ? 3 : item.deliver.tier,
    };
  }

  Future<void> _handle(String raw) async {
    if (!mounted) return;
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final c = PaScope.read(context);
    final name = data['name'] as String;
    if (name == 'draft') {
      _draft = data['text'] as String;
      return;
    }
    final key = data['key'] as String? ?? widget.itemKey;
    final callAction = name == 'acceptCall' || name == 'declineCall' || name == 'startCall';
    if (callAction) {
      if (_callActionPending) return;
      _callActionPending = true;
    }
    try {
      switch (name) {
        case 'navigate':
          final target = data['screen'] as String;
          if (target == 'back' || target == 'Home') {
            Navigator.maybePop(context);
          } else if (androidPanels.contains(target) && !{'Approval', 'Call', 'Meet'}.contains(target)) {
            await _open(target);
          }
        case 'back':
          Navigator.maybePop(context);
        case 'send':
          await _send(c, (data['text'] as String?) ?? _draft);
        case 'retry':
          await c.retry();
        case 'tailscale':
          await launchUrl(Uri.parse('tailscale://'), mode: LaunchMode.externalApplication);
        case 'attach':
          await _pickFiles();
        case 'removeFile':
          final index = data['index'] as int;
          if (index >= 0 && index < _files.length) _files.removeAt(index);
        case 'record':
          await _record();
        case 'answer':
          if (key != null) {
            await c.pressButton(key, data['button'] as String);
            if (mounted && widget.panel == 'Approval') Navigator.pop(context);
          }
        case 'openApproval':
          if (key != null) await _open('Approval', key: key);
        case 'revise':
          final item = c.store.item(key ?? '');
          if (item != null) ComposerFill.target.value = ('这件事想改一下：${item.approval.title}\n', const []);
          if (mounted) Navigator.pop(context);
        case 'openCall':
          if (key != null) c.openCall(key);
        case 'acceptCall':
          if (key != null) await _accept(c, key);
        case 'declineCall':
          if (key != null) await _decline(c, key);
        case 'clearMissed':
          _missedDismissed = key;
          if (key != null) await c.store.setMeta('call.handled.$key', 'dismissed');
        case 'callReply':
          await c.sendMessage(data['text'] as String);
          if (key != null && widget.panel == 'MissYou') await _decline(c, key);
          if (key != null && widget.panel == 'Home') {
            _missedDismissed = key;
            await c.store.setMeta('call.handled.$key', 'replied');
          }
        case 'startCall':
          await _startCall(c);
        case 'attachment':
          await _attachment(c, data['item'] as String, data['id'] as String);
        case 'scan':
        case 'pairManual':
          await Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => PairScreen(initialMode: name == 'scan' ? PairMode.scanner : PairMode.manual, returnOnPaired: true),
          ));
        case 'device':
          await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const DeviceScreen()));
        case 'editName':
          final name = await _extensionInput('改名字', '名字', initial: c.agentName, confirm: '保存');
          if (name != null && name.isNotEmpty) await c.setUiPreference('agentName', name);
        case 'editAvatar':
          final picked = await FilePicker.pickFiles(type: FileType.image);
          final file = picked.firstOrNull;
          if (file?.path != null) {
            final directory = await getApplicationSupportDirectory();
            final path = '${directory.path}/appearance-avatar.${file!.extension ?? 'png'}';
            await File(file.path!).copy(path);
            _avatarPath = null;
            await c.store.setMeta('ui.avatarPath', path);
            await c.setUiPreference('avatar', 'upload');
          }
        case 'lookPreference':
          final key = data['key'] as String;
          final value = data['value'] as String;
          if (key == 'avatar') await c.store.setMeta('ui.avatarPath', null);
          if (key == 'icon') await _deviceSettings.invokeMethod<void>('icon', int.parse(value));
          await c.setUiPreference(key, value);
        case 'soundPreference':
          await c.store.setMeta('ui.sound.${data['key']}', data['value'] as String);
          c.refreshSoundPreferences();
        case 'previewTone':
          await _deviceSettings.invokeMethod<void>('previewTone', data['tone']);
        case 'systemSound':
          _notice('自定义铃声裁剪界面待确认');
        case 'aboutApp':
          if (mounted) showAboutDialog(context: context, applicationName: 'PA');
        case 'rayneoScan':
        case 'rayneoAddress':
        case 'rayneoToggle':
        case 'rayneoPermission':
        case 'rayneoTier':
        case 'rayneoDisconnect':
          await _handleExtension(c.openRayneo, name, data);
        case 'notificationPermission':
          await c.requestNotificationPermission();
        case 'callPermission':
          await c.requestFullScreenPermission();
        case 'batterySettings':
          await const MethodChannel('dev.paopen.pa_mobile/settings').invokeMethod<void>('battery');
        case 'finishMeet':
          c.finishWelcome();
        case 'toggleCall':
          await c.setPrefs(c.prefs.copyWith(call: !c.prefs.call));
        case 'frequency':
          await c.setUiPreference('call-frequency', '${data['index']}');
        case 'pauseCalls':
          await c.setUiPreference('pause-gentle-until', c.gentleCallsPaused ? null : DateTime.now().add(const Duration(days: 3)).toIso8601String());
        case 'quietHours':
        case 'meetingQuiet':
        case 'briefingSettings':
        case 'backupSettings':
        case 'openWeb':
          final address = c.pairing?.baseUrl;
          if (address != null) await launchUrl(address, mode: LaunchMode.externalApplication);
        case 'detail':
          final item = c.store.item(key ?? '');
          if (item?.type == ItemType.approval) {
            await _open('Approval', key: key);
          } else if (mounted && item != null) {
            await showDialog<void>(context: context, builder: (context) => AlertDialog(
              title: const Text('消息详情'), content: Text(item.deliver.text),
              actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭'))],
            ));
          }
        case 'shareIntent':
          _shareIntent = data['text'] as String;
          return;
        case 'shareSend':
          await _sendShare(c, data['note'] as String? ?? '');
      }
    } on SendException catch (error) {
      _notice(error.message);
    } catch (_) {
      _notice(switch (name) {
        'acceptCall' => '来电已结束或暂时无法接通',
        'record' => '无法录音，请检查麦克风权限',
        'attachment' => '暂时无法打开附件',
        _ => '暂时无法完成，请稍后再试',
      });
    } finally {
      if (callAction) _callActionPending = false;
      if (name != 'shareIntent') _scheduleRender();
    }
  }

  static const _deviceSettings = MethodChannel('dev.paopen.pa_mobile/settings');

  void _notice(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<String?> _extensionInput(String title, String label, {String initial = '', String confirm = '连接'}) async {
    final input = TextEditingController(text: initial);
    final result = await showDialog<String>(context: context, builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(controller: input, autofocus: true, decoration: InputDecoration(labelText: label),
          onSubmitted: (value) => Navigator.pop(context, value.trim())),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('返回')),
        FilledButton(onPressed: () => Navigator.pop(context, input.text.trim()), child: Text(confirm)),
      ],
    ));
    WidgetsBinding.instance.addPostFrameCallback((_) => input.dispose());
    return result;
  }

  Future<void> _handleExtension(OpenRayneo extension, String action, Map<String, dynamic> data) async {
    if (_extensionBusy) return;
    _extensionBusy = true;
    try {
      switch (action) {
        case 'rayneoScan':
        case 'rayneoAddress':
          var port = OpenRayneo.defaultPort;
          if (action == 'rayneoAddress') {
            final address = await _extensionInput('手动连接 OpenRayneo', '本机地址或端口', initial: '127.0.0.1:$port');
            if (address == null || !mounted) return;
            port = int.tryParse(address.replaceFirst(RegExp(r'^(?:http://)?127\.0\.0\.1:'), '')) ?? 0;
            if (port < 1 || port > 65535) {
              _notice('请输入本机端口');
              return;
            }
          }
          if (!await extension.discover(port)) {
            _notice('未找到 OpenRayneo，请确认手机上的扩展服务已启动');
            return;
          }
          if (!mounted) return;
          final code = await _extensionInput('配对 OpenRayneo', 'OpenRayneo 显示的配对码');
          if (code == null || code.isEmpty || !mounted) return;
          await extension.pair(port, code);
        case 'rayneoToggle':
          await extension.update({'enabled': extension.status?['enabled'] != true});
        case 'rayneoPermission':
          final key = data['permission'] as String;
          if (extension.status?['capabilities']?[key] != true) return;
          await extension.update({'permissions': {key: extension.status?['permissions']?[key] != true}});
        case 'rayneoTier':
          final tier = data['tier'] as int;
          final tiers = (extension.status?['tiers'] as List<dynamic>? ?? []).cast<int>().toSet();
          if (!tiers.remove(tier)) tiers.add(tier);
          await extension.update({'tiers': tiers.toList()..sort((a, b) => b.compareTo(a))});
        case 'rayneoDisconnect':
          await extension.disconnect();
          if (mounted) Navigator.pop(context);
      }
    } on OpenRayneoException catch (error) {
      _notice(switch (error.status) {
        401 => 'OpenRayneo 的配对已失效，请重新配对',
        403 => '配对码无效或该权限未开启',
        429 => '尝试次数过多，请重新获取配对码',
        _ => 'OpenRayneo 暂时无法处理此操作',
      });
    } finally {
      _extensionBusy = false;
    }
  }

  Future<void> _open(String panel, {String? key}) => Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => AndroidDesignScreen(panel: panel, itemKey: key),
  ));

  Future<void> _send(PaController c, String value) async {
    if (_sending || value.trim().isEmpty && _files.isEmpty) return;
    _sending = true;
    _scheduleRender();
    try {
      await c.sendMessage(value, files: List.of(_files));
      _draft = '';
      _draftNonce++;
      _files.clear();
    } finally {
      _sending = false;
    }
  }

  Future<void> _pickFiles() async {
    final result = await FilePicker.pickFiles();
    _files.addAll(result.where((file) => file.path != null).map((file) =>
        OutgoingFile(path: file.path!, mime: mimeForName(file.name), name: file.name)));
  }

  Future<void> _record() async {
    final recorder = _recorder ??= AudioRecorder();
    if (_recording) {
      final path = await recorder.stop();
      _recording = false;
      if (path != null) _files.add(OutgoingFile(path: path, mime: 'audio/mp4', name: '语音消息.m4a'));
      return;
    }
    if (!await recorder.hasPermission()) throw StateError('microphone denied');
    final dir = await getTemporaryDirectory();
    if (!mounted) return;
    await recorder.start(const RecordConfig(encoder: AudioEncoder.aacLc, numChannels: 1), path: '${dir.path}/${uuidV4()}.m4a');
    _recording = true;
  }

  Future<void> _attachment(PaController c, String key, String id) async {
    final item = c.store.item(key);
    if (item == null || item.type == ItemType.approval) return;
    final attachment = (item.type == ItemType.deliver ? item.deliver.attachments : item.outgoing.attachments)
        .where((file) => file.id == id).firstOrNull;
    if (attachment == null) return;
    final path = item.localPaths[id];
    final bytes = path == null ? await c.downloadAttachment(id) : await File(path).readAsBytes();
    if (!mounted) return;
    if (attachment.kind == 'voice') {
      final player = _player ??= AudioPlayer();
      if (_playing == id && player.state == PlayerState.playing) {
        await player.pause();
        _playing = null;
      } else {
        await player.play(BytesSource(bytes, mimeType: attachment.mime));
        _playing = id;
      }
    } else if (attachment.kind == 'image') {
      await showDialog<void>(context: context, builder: (_) => Dialog(child: Image.memory(bytes)));
    } else {
      _notice(attachment.name ?? '已收到附件');
    }
  }

  Future<void> _sendShare(PaController c, String note) async {
    final shared = widget.share;
    if (shared == null || _sending) return;
    _sending = true;
    try {
      final text = [if (_shareIntent.isNotEmpty || note.trim().isNotEmpty) '$_shareIntent${note.trim()}', shared.subject, shared.text]
          .whereType<String>().where((value) => value.trim().isNotEmpty).join('\n\n');
      await c.sendMessage(text, files: shared.files.map((file) =>
          OutgoingFile(path: file.path, mime: file.mime, name: file.name, size: file.size)).toList());
      if (!mounted) return;
      Navigator.pop(context);
      if (widget.externalShare) await c.backToShareSource();
    } finally {
      _sending = false;
    }
  }

  Future<void> _accept(PaController c, String key) async {
    final item = c.store.item(key);
    if (item == null || item.type != ItemType.deliver) return;
    if (item.deliver.callExpiresAt == null) {
      await c.notifier.cancel(key);
      if (mounted) Navigator.pop(context);
      return;
    }
    final address = await c.respondToCall(key, answer: true);
    if (!mounted || address == null) return;
    await c.store.setMeta('call.handled.$key', 'accepted');
    if (!mounted) return;
    PaScope.showVoiceCall(context, address);
    Navigator.pop(context);
  }

  Future<void> _decline(PaController c, String key) async {
    await c.declineDesignedCall(key, remind: widget.panel == 'Urgent');
    if (mounted) Navigator.pop(context);
  }

  Future<void> _startCall(PaController c) async {
    final address = await c.startVoiceCall();
    if (address == null || !mounted) return;
    PaScope.showVoiceCall(context, address);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Pa.bg,
    body: SafeArea(
      child: _browserLoadingFailed
          ? const Center(child: Text('界面加载失败，请重新打开 App'))
          : WebViewWidget(controller: _view),
    ),
  );
}
