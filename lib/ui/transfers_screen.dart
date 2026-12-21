import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:file_picker/file_picker.dart';

import '../protocol/frames.dart';
import '../state/native_runtime.dart';
import '../state/pa_controller.dart';
import '../util/mime.dart';
import 'app.dart';
import 'menu_sheet.dart';
import 'widgets/common.dart';

Future<void> downloadToHub(BuildContext context, Attachment attachment) async {
  try {
    await PaScope.read(context).native!.transfer('downloadFile', {
      'download': attachment.id,
      'name': attachment.name ?? 'file',
      'size': attachment.size,
      'mime': attachment.mime,
      'destination': 'phone',
    });
    if (context.mounted) await pushPage(context, const TransfersScreen());
  } on PlatformException catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error.message ?? '暂时无法下载')));
    }
  }
}

class TransfersScreen extends StatefulWidget {
  const TransfersScreen({super.key});
  @override
  State<TransfersScreen> createState() => _TransfersState();
}

class _TransfersState extends State<TransfersScreen> {
  late final NativeRuntime native;
  late final Timer timer;
  List jobs = const [];
  Map status = const {};
  String? problem;
  bool loading = false;
  @override
  void initState() {
    super.initState();
    native = PaScope.read(context).native!;
    timer = Timer.periodic(const Duration(seconds: 1), (_) => refresh());
    unawaited(refresh());
  }

  @override
  void dispose() {
    timer.cancel();
    super.dispose();
  }

  Future<void> refresh() async {
    if (loading) return;
    loading = true;
    try {
      final next = await native.hubStatus(diagnose: true);
      final rows =
          jsonDecode(await native.transfer('listFiles') as String) as List;
      if (mounted) {
        setState(() {
          status = next;
          jobs = rows;
          problem = null;
        });
      }
    } on PlatformException catch (e) {
      if (mounted) setState(() => problem = e.message);
    } finally {
      loading = false;
    }
  }

  Future<void> perform(Future<void> Function() task) async {
    try {
      await task();
      await refresh();
    } on Exception catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e is SendException ? e.message : '操作未完成，请检查文件和连接'),
          ),
        );
      }
    }
  }

  Future<void> pick() async {
    final c = PaScope.read(context);
    final res = await FilePicker.pickFiles(type: FileType.any);
    if (!mounted) return;
    final files = [
      for (final f in res)
        if (f.path != null)
          OutgoingFile(path: f.path!, mime: mimeForName(f.name), name: f.name),
    ];
    if (files.isNotEmpty) await c.queueFiles(files);
  }

  Future<void> actions(Map job) async {
    final state = job['state'];
    final choices = <String, String>{
      if (state == 'committed' && job['download'] == true) ...{
        'open': '打开',
        'save': '保存到设备',
        'share': '分享',
      },
      if (['sending', 'queued', 'waiting'].contains(state)) 'pause': '暂停',
      if (['paused', 'failed'].contains(state)) 'resume': '继续传输',
      if (Platform.isAndroid &&
          ['committed', 'cancelled'].contains(state) &&
          job['owner'] == '')
        'clear': job['download'] == true ? '移除本机下载和记录' : '清除本机传输记录',
      if (![
        'committed',
        'cancelled',
        'cancelling',
        'cancel_pending',
      ].contains(state))
        'cancel': '取消传输',
    };
    if (choices.isEmpty) return;
    final op = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final e in choices.entries)
              PaRow(title: e.value, onTap: () => Navigator.pop(ctx, e.key)),
          ],
        ),
      ),
    );
    if (op == null || !mounted) return;
    await perform(() async {
      await native.transfer('fileAction', {
        'id': job['id'],
        'action': op,
        'name': job['name'],
      });
      if (mounted && op == 'save') {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已提交保存')));
      }
    });
  }

  Widget row(Map j) {
    final label =
        status['hub'] != true &&
            ['queued', 'waiting', 'sending'].contains(j['state'])
        ? '等待支持续传的版本或连接'
        : switch (j['state']) {
            'committed' =>
              j['download'] == true
                  ? '已下载'
                  : j['destination'] == 'pa.chat'
                  ? '已上传'
                  : '电脑已保存',
            'queued' => '排队中',
            'sending' => '传输中',
            'paused' => '已暂停',
            'waiting' => switch (j['error']) {
              'relay' => '等待直连',
              'metered' => '等待非计费网络',
              'foreground' => '等待 PA 返回前台',
              _ => '等待允许的网络',
            },
            'cancelling' || 'cancel_pending' => '取消中',
            'cancelled' => '已取消',
            'failed' => '失败 · ${j['error']}',
            _ => '等待连接',
          };
    final done = ['committed', 'cancelled'].contains(j['state']);
    return PaRow(
      title: j['name'] as String,
      subtitle:
          '$label · ${humanSize(j['progress'])} / ${humanSize(j['size'])}',
      onTap:
          !Platform.isAndroid &&
              done &&
              !(j['download'] == true && j['state'] == 'committed')
          ? null
          : () => actions(j),
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = status['media'] is Map ? status['media'] as Map : const {};
    final path = switch (status['path']) {
      'lan' => '局域网直连',
      'relay' => '中继',
      'iroh-direct' => 'Iroh 直连',
      'iroh-relay' => 'Iroh 中继',
      _ => '离线',
    };
    final enabled = status['enabled'] != false;
    return PaSubPage(
      title: '文件传输',
      subtitle: problem ?? path,
      children: [
        RowGroup(
          children: [
            PaRow(
              title: '发送文件到电脑',
              subtitle: '保存到收件箱，不发给 PA',
              disc: (PaIcons.file, Disc.indigo),
              onTap: () => perform(pick),
            ),
            PaRow(
              title: '统一通信 Hub',
              subtitle: status['hub'] == true
                  ? '$path · 第 ${status['epoch']} 条路径'
                  : '等待支持 Hub 的连接',
              trailing: Switch(
                value: enabled,
                onChanged: (v) => perform(() async {
                  await native.transfer('hubEnabled', {'enabled': v});
                }),
              ),
            ),
          ],
        ),
        if (status['hub'] == true)
          RowGroup(
            children: [
              PaRow(
                title: '数据路径',
                subtitle: status['reason'] ?? path,
                value: (media['hub'] ?? path).toString(),
              ),
              for (final e in {'voice': '语音', 'browser': '浏览器'}.entries)
                PaRow(title: e.value, value: media[e.key] ?? '暂无路径数据'),
              PaRow(
                title: '已接收 / 已发送',
                value: '${status["rx"] ?? 0} / ${status["tx"] ?? 0}',
              ),
            ],
          ),
        if (jobs.isEmpty) const SectionLabel('这里会显示上传和下载记录'),
        if (jobs.isNotEmpty)
          RowGroup(children: [for (final job in jobs) row(job as Map)]),
        if (Platform.isAndroid && status['allowRelay'] != null)
          RowGroup(
            children: [
              for (final policy in {
                'allowRelay': '允许经中继传文件',
                'allowMetered': '允许在计费网络传文件',
              }.entries)
                PaRow(
                  title: policy.value,
                  trailing: Switch(
                    value: status[policy.key] == true,
                    onChanged: (v) => perform(() async {
                      await native.transfer('filePolicy', {
                        'key': policy.key,
                        'enabled': v,
                      });
                    }),
                  ),
                ),
            ],
          ),
        if (Platform.isAndroid && status['extensions'] is List) ...[
          const SectionLabel('扩展授权'),
          RowGroup(
            children: [
              for (final e in status['extensions'])
                PaRow(
                  title: e['app'],
                  subtitle: e['once'] == true ? '仅一次文件发送' : e['permissions'],
                  value: e['allowed'] == true ? '撤销' : '待确认',
                  onTap: () => grant(e),
                ),
            ],
          ),
        ],
        if (status['bytes'] is Map) ...[
          const SectionLabel('本次连接的业务流量'),
          RowGroup(
            children: [
              for (final e in (status['bytes'] as Map).entries)
                PaRow(title: e.key.toString(), value: humanSize(e.value)),
            ],
          ),
        ],
      ],
    );
  }

  Future<void> grant(Map item) async {
    final allow = item['allowed'] != true;
    var ttl = 0;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(allow ? '允许扩展访问当前电脑？' : '撤销扩展授权？'),
        content: Text(
          '${item["app"]}\n${item["permissions"]}\n${item["description"]}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          if (allow &&
              item['permissions'].toString().split(', ').contains('file.send'))
            TextButton(
              onPressed: () {
                ttl = -1;
                Navigator.pop(ctx, true);
              },
              child: const Text('仅发送一个文件'),
            ),
          if (allow)
            TextButton(
              onPressed: () {
                ttl = 3600000;
                Navigator.pop(ctx, true);
              },
              child: const Text('允许一小时'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(allow ? '允许' : '撤销'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      await perform(() async {
        await native.transfer('extensionGrant', {
          'id': item['id'],
          'allowed': allow,
          'ttl': ttl,
        });
      });
    }
  }
}
