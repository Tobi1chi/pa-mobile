// The one continuous thread with her (NewHome / NewOffline).

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../net/connection.dart';
import '../state/pa_controller.dart';
import '../util/mime.dart';
import '../util/uuid.dart';
import 'app.dart';
import 'approval_sheet.dart';
import 'format.dart';
import 'menu_sheet.dart';
import 'share_sheet.dart';
import 'theme.dart';
import 'widgets/common.dart';
import 'widgets/messages.dart';

class ThreadScreen extends StatefulWidget {
  const ThreadScreen({super.key});
  @override
  State<ThreadScreen> createState() => _ThreadScreenState();
}

class _ThreadScreenState extends State<ThreadScreen> {
  bool? _notifOk;
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    _checkNotif();
    // Re-render relative times ("12 分钟", "还剩 N 分钟").
    _clock = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  Future<void> _checkNotif() async {
    final ok = await PaScope.read(context).notifier.enabled();
    if (mounted) setState(() => _notifOk = ok);
  }

  @override
  Widget build(BuildContext context) {
    final c = PaScope.of(context);
    final offline = c.isOffline;
    final items = c.threadItems;
    final rows = buildThreadRows(context, c, items);
    if (offline && c.offlineSince != null && items.isNotEmpty) {
      rows.add(CenterNote('${hm(c.offlineSince!)} 之后连不上'));
    }
    if (c.typing && c.isOnline) rows.add(const TypingBubble(key: ValueKey('typing')));

    return Scaffold(
      backgroundColor: Pa.bg,
      resizeToAvoidBottomInset: true,
      body: DecoratedBox(
        decoration: BoxDecoration(gradient: offline ? Pa.offlineGradient : Pa.pageGradient),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              children: [
                const _Header(),
                if (offline) _OfflineCard(c: c),
                if (_notifOk == false && !offline)
                  _PermissionCard(onAllow: () async {
                    await c.requestNotificationPermission();
                    await _checkNotif();
                  }),
                PinnedApprovals(items: c.pendingApprovals, offline: offline),
                Expanded(
                  child: rows.isEmpty
                      ? _Empty(c: c)
                      : ListView.builder(
                          reverse: true,
                          padding: const EdgeInsets.fromLTRB(4, 12, 4, 14),
                          itemCount: rows.length,
                          itemBuilder: (_, i) => rows[rows.length - 1 - i],
                        ),
                ),
                const Composer(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header();

  @override
  Widget build(BuildContext context) {
    final c = PaScope.of(context);
    final offline = c.isOffline;
    final Widget statusLine;
    if (c.connState.phase == ConnPhase.stopped) {
      statusLine = _status(
        dot: Pa.offlineGrey,
        text: switch (c.connState.stopReason) {
          StopReason.replaced => '在别处连上了',
          StopReason.version => '需要更新 App',
          _ => '连不上',
        },
      );
    } else if (offline) {
      final since = c.offlineSince;
      statusLine = _status(
        dot: Pa.offlineGrey,
        text: since == null ? '连不上主机' : '连不上主机 · ${duration(DateTime.now().difference(since))}',
      );
    } else if (!c.isOnline) {
      statusLine = _status(text: '正在连接…', dots: true);
    } else if (c.typing) {
      statusLine = _status(text: '正在输入…', dots: true);
    } else if (c.activity != null) {
      statusLine = _status(text: c.activity!, dots: true);
    } else {
      statusLine = _status(dot: Pa.green, text: '在线');
    }

    return SizedBox(
      height: 56,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          children: [
            SizedBox(
              width: 44,
              height: 44,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  AgentAvatar(path: c.avatarPath, grey: offline),
                  if (c.isOnline)
                    Positioned(
                      right: -1,
                      bottom: -1,
                      child: Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                          color: Pa.green,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 2),
                        ),
                      ),
                    ),
                  if (offline)
                    const Positioned(
                      right: -6,
                      top: -8,
                      child: Text('z', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Pa.faint)),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(c.agentName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 17, height: 22 / 17, fontWeight: FontWeight.w600)),
                      ),
                      if (c.waiting > 0) ...[
                        const SizedBox(width: 8),
                        Container(
                          height: 20,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(color: Pa.amberSoft, borderRadius: BorderRadius.circular(10)),
                          child: Text('等你 ${c.waiting}',
                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Pa.amber)),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  statusLine,
                ],
              ),
            ),
            RoundIconButton(
              icon: Icons.more_horiz_rounded,
              label: '菜单',
              onTap: () => showMenuSheet(context),
            ),
          ],
        ),
      ),
    );
  }

  Widget _status({required String text, Color? dot, bool dots = false}) => Row(
        children: [
          if (dots) ...[const TypingDots(), const SizedBox(width: 6)],
          if (dot != null) ...[
            Container(width: 7, height: 7, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
            const SizedBox(width: 6),
          ],
          Flexible(
            child: Text(text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, height: 18 / 13, color: Pa.muted)),
          ),
        ],
      );
}

class _OfflineCard extends StatelessWidget {
  const _OfflineCard({required this.c});
  final PaController c;

  @override
  Widget build(BuildContext context) {
    final stop = c.connState.phase == ConnPhase.stopped ? c.connState.stopReason : null;
    final (title, body, action) = switch (stop) {
      StopReason.replaced => ('这台手机在别处又连了一次', '同一台设备只能有一条连接，新的把这里顶掉了。', '在这里重新连'),
      StopReason.version => ('主机和这个 App 的协议对不上', '更新 App 后再连。', null),
      _ => (
          '${c.agentName}在家里，你的手机找不到她',
          '这段时间她找你会改走备选通道。检查 Tailscale 是否开着，或者主机是否睡着了。',
          '重试',
        ),
    };
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(14),
      decoration: const BoxDecoration(color: Pa.card, borderRadius: Pa.r20, boxShadow: Pa.cardShadow),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: const BoxDecoration(color: Color(0xFFECECF2), shape: BoxShape.circle),
            child: const Icon(Icons.wifi_off_rounded, size: 18, color: Color(0xFF4A4B5A)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                Text(body, style: const TextStyle(fontSize: 13, height: 19 / 13, color: Pa.muted)),
                if (action != null) ...[
                  const SizedBox(height: 8),
                  Row(children: [
                    Pill(label: action, kind: PillKind.dark, height: 32, fontSize: 13, onTap: c.retry),
                    if (c.connState.phase == ConnPhase.connecting) ...[
                      const SizedBox(width: 10),
                      const Text('正在连…', style: TextStyle(fontSize: 12, color: Pa.faint)),
                    ],
                  ]),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PermissionCard extends StatelessWidget {
  const _PermissionCard({required this.onAllow});
  final VoidCallback onAllow;
  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
        decoration: const BoxDecoration(color: Pa.card, borderRadius: Pa.r20, boxShadow: Pa.cardShadow),
        child: Row(
          children: [
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('让她能叫你', style: TextStyle(fontSize: 15)),
                  Text('通知权限 · 没开的话她只能在这里等你', style: TextStyle(fontSize: 12, color: Pa.faint)),
                ],
              ),
            ),
            Pill(label: '允许', kind: PillKind.dark, height: 32, fontSize: 13, onTap: onAllow),
          ],
        ),
      );
}

class _Empty extends StatelessWidget {
  const _Empty({required this.c});
  final PaController c;
  @override
  Widget build(BuildContext context) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AgentAvatar(path: c.avatarPath, size: 72, radius: 24, grey: c.isOffline),
            const SizedBox(height: 12),
            Text(c.isOnline ? '这里只有一条对话线，她有事会先开口' : '连上之后，她说的话会出现在这里',
                style: const TextStyle(fontSize: 13, color: Pa.faint)),
          ],
        ),
      );
}

// ---------------------------------------------------------------------------

class Composer extends StatefulWidget {
  const Composer({super.key});
  @override
  State<Composer> createState() => ComposerState();
}

class ComposerState extends State<Composer> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  final List<OutgoingFile> _files = [];
  (String, String)? _replyTo;
  bool _sending = false;
  AudioRecorder? _recorder;
  bool _recording = false;
  bool _recordBusy = false;

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
    ComposerFocus.target.addListener(_onFocusRequest);
    ComposerFill.target.addListener(_onFillRequest);
  }

  void _onFillRequest() {
    final t = ComposerFill.target.value;
    if (t == null) return;
    ComposerFill.target.value = null;
    fill(text: t.$1, files: t.$2);
  }

  @override
  void dispose() {
    ComposerFocus.target.removeListener(_onFocusRequest);
    ComposerFill.target.removeListener(_onFillRequest);
    _text.dispose();
    _focus.dispose();
    final recorder = _recorder;
    if (recorder != null) unawaited(recorder.dispose());
    super.dispose();
  }

  void _onFocusRequest() {
    final t = ComposerFocus.target.value;
    if (t == null) return;
    ComposerFocus.target.value = null;
    setState(() => _replyTo = t);
    _focus.requestFocus();
  }

  bool get _hasContent => _text.text.trim().isNotEmpty || _files.isNotEmpty;

  Future<void> _recordVoice() async {
    if (_recordBusy) return;
    final recorder = _recorder ??= AudioRecorder();
    setState(() => _recordBusy = true);
    try {
      if (_recording) {
        final path = await recorder.stop();
        if (!mounted) return;
        setState(() {
          _recording = false;
          if (path != null) _files.add(OutgoingFile(path: path, mime: 'audio/mp4', name: '语音消息.m4a'));
        });
      } else if (await recorder.hasPermission()) {
        final dir = await getTemporaryDirectory();
        if (!mounted) return;
        await recorder.start(const RecordConfig(encoder: AudioEncoder.aacLc, numChannels: 1), path: '${dir.path}/${uuidV4()}.m4a');
        if (mounted) setState(() => _recording = true);
      } else {
        throw StateError('microphone unavailable');
      }
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('无法录音，请检查麦克风权限')));
    } finally {
      if (mounted) setState(() => _recordBusy = false);
    }
  }

  Future<void> _send() async {
    if (!_hasContent || _sending) return;
    final c = PaScope.read(context);
    setState(() => _sending = true);
    try {
      await c.sendMessage(_text.text, files: List.of(_files), replyTo: _replyTo?.$1);
      _text.clear();
      setState(() {
        _files.clear();
        _replyTo = null;
      });
    } on SendException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _attach() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SheetHandle(),
              const SizedBox(height: 8),
              _SheetRow(icon: Icons.image_outlined, label: '图片', onTap: () => Navigator.pop(ctx, 'image')),
              const SizedBox(height: 8),
              _SheetRow(icon: Icons.insert_drive_file_outlined, label: '文件', onTap: () => Navigator.pop(ctx, 'file')),
            ],
          ),
        ),
      ),
    );
    if (choice == null) return;
    final List<PlatformFile> res;
    try {
      res = await FilePicker.pickFiles(type: choice == 'image' ? FileType.image : FileType.any);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('打不开文件选择')));
      return;
    }
    final picked = <OutgoingFile>[];
    for (final f in res) {
      var path = f.path;
      if (path == null) {
        // content:// URI: copy into the cache so it can be uploaded and previewed.
        final dir = await getTemporaryDirectory();
        final out = File('${dir.path}/pick-${DateTime.now().microsecondsSinceEpoch}-${f.name}');
        await out.writeAsBytes(await f.xFile.readAsBytes());
        path = out.path;
      }
      picked.add(OutgoingFile(path: path, mime: mimeForName(f.name), name: f.name, size: await File(path).length()));
    }
    if (mounted) setState(() => _files.addAll(picked));
  }

  /// Drops shared content into the composer (share sheet "放到输入框里").
  void fill({String? text, List<OutgoingFile> files = const []}) {
    setState(() {
      if (text != null && text.isNotEmpty) {
        _text.text = _text.text.isEmpty ? text : '${_text.text}\n$text';
      }
      _files.addAll(files);
    });
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final c = PaScope.of(context);
    final offline = c.isOffline;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_replyTo != null)
          _ContextChip(
            icon: Icons.reply_rounded,
            label: '说说「${_replyTo!.$2}」要改哪里',
            onClose: () => setState(() => _replyTo = null),
          ),
        if (_files.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final f in _files)
                  _StagedFile(file: f, onRemove: () => setState(() => _files.remove(f))),
              ],
            ),
          ),
        Container(
          constraints: const BoxConstraints(minHeight: 60),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          decoration: BoxDecoration(
            color: Pa.card,
            borderRadius: BorderRadius.circular(30),
            boxShadow: const [
              BoxShadow(color: Color(0x0A141428), blurRadius: 2, offset: Offset(0, 1)),
              BoxShadow(color: Color(0x1F28285A), blurRadius: 40, offset: Offset(0, 16)),
            ],
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              RoundIconButton(
                icon: Icons.add_rounded,
                label: '添加图片或文件',
                bg: Pa.fill,
                fg: const Color(0xFF4A4B5A),
                shadow: false,
                onTap: _attach,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: TextField(
                    controller: _text,
                    focusNode: _focus,
                    minLines: 1,
                    maxLines: 5,
                    textInputAction: TextInputAction.newline,
                    style: const TextStyle(fontSize: 16, height: 1.4, color: Pa.ink),
                    decoration: InputDecoration(
                      isCollapsed: true,
                      border: InputBorder.none,
                      hintText: offline ? '先写下，连上就发…' : '回她一句…',
                      hintStyle: const TextStyle(fontSize: 16, color: Pa.placeholder),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (_recording)
                RoundIconButton(
                  icon: Icons.stop_rounded,
                  label: '结束录音',
                  bg: Pa.ink,
                  fg: Colors.white,
                  shadow: false,
                  onTap: _recordBusy ? null : _recordVoice,
                )
              else if (_hasContent)
                RoundIconButton(
                  icon: _sending ? Icons.more_horiz_rounded : Icons.arrow_upward_rounded,
                  label: '发送',
                  bg: Pa.ink,
                  fg: Colors.white,
                  shadow: false,
                  onTap: _sending ? null : _send,
                )
              else
                RoundIconButton(
                  icon: Icons.mic_none_rounded,
                  label: '录制语音',
                  bg: Pa.fill,
                  fg: Pa.ink,
                  shadow: false,
                  onTap: _recordBusy ? null : _recordVoice,
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ContextChip extends StatelessWidget {
  const _ContextChip({required this.icon, required this.label, required this.onClose});
  final IconData icon;
  final String label;
  final VoidCallback onClose;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8, left: 4, right: 4),
        child: Row(
          children: [
            Icon(icon, size: 16, color: Pa.indigo),
            const SizedBox(width: 6),
            Expanded(
              child: Text(label,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, color: Pa.indigo)),
            ),
            GestureDetector(onTap: onClose, child: const Icon(Icons.close_rounded, size: 18, color: Pa.faint)),
          ],
        ),
      );
}

class _StagedFile extends StatelessWidget {
  const _StagedFile({required this.file, required this.onRemove});
  final OutgoingFile file;
  final VoidCallback onRemove;
  @override
  Widget build(BuildContext context) => Container(
        height: 44,
        padding: const EdgeInsets.only(left: 4, right: 6),
        decoration: BoxDecoration(color: Pa.card, borderRadius: BorderRadius.circular(14), boxShadow: Pa.cardShadow),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (file.kind == 'image')
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.file(File(file.path), width: 36, height: 36, fit: BoxFit.cover),
              )
            else
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 6),
                child: Icon(Icons.insert_drive_file_outlined, size: 18, color: Pa.muted),
              ),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 140),
              child: Text(file.name ?? '文件', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              onPressed: onRemove,
              icon: const Icon(Icons.close_rounded, size: 16, color: Pa.faint),
              tooltip: '移除',
            ),
          ],
        ),
      );
}

class _SheetRow extends StatelessWidget {
  const _SheetRow({required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(
        color: Pa.card,
        borderRadius: Pa.r20,
        child: InkWell(
          borderRadius: Pa.r20,
          onTap: onTap,
          child: SizedBox(
            height: 56,
            child: Row(children: [
              const SizedBox(width: 16),
              Icon(icon, size: 20, color: Pa.ink),
              const SizedBox(width: 12),
              Text(label, style: const TextStyle(fontSize: 15)),
            ]),
          ),
        ),
      );
}
