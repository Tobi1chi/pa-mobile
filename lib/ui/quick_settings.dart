// Commands and their choices: above the input while typing "/", or as a sheet.

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:material_ui/material_ui.dart';

import '../net/host_api.dart';
import '../state/host_settings.dart';
import 'app.dart';
import 'pa_selectors.dart';
import 'theme.dart';
import 'widgets/common.dart';

String settingsProblem(Object error) => switch (error) {
      HostApiException(status: 0) => '连不上她，设置改不了',
      HostApiException(status: 404) => '电脑上的 PA 更新后才能在这里改',
      HostApiException(status: 503, detail: _?) => '用 PA Remote 配对后才能在这里改',
      _ => '没改成，稍后再试',
    };

/// Interrupts her. Returns whether the host answered.
Future<bool> stopHer(BuildContext context) async {
  final c = PaScope.read(context);
  final messenger = ScaffoldMessenger.of(context);
  try {
    showHint(messenger, stopSummary(await c.stopWork()));
    return true;
  } on Exception catch (e) {
    showHint(
      messenger,
      switch (e) {
        HostApiException(status: 0) => '连不上她，没能叫停',
        HostApiException(status: 404) => '电脑上的 PA 更新后才能在这里叫停',
        HostApiException(status: 503, detail: _?) => '用 PA Remote 配对后才能在这里叫停',
        _ => '没能叫停，再试一次',
      },
    );
    return false;
  }
}

/// Stores one choice on the host. Returns whether the host confirmed it.
Future<bool> applyQuickOption(BuildContext context, QuickOption option) async {
  final c = PaScope.read(context);
  final messenger = ScaffoldMessenger.of(context);
  try {
    await c.changeHostSetting(option.change);
    showHint(messenger, option.done);
    return true;
  } on Exception catch (e) {
    showHint(messenger, settingsProblem(e));
    return false;
  }
}

Future<void> showQuickSettings(BuildContext context, [QuickCommand? command]) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _QuickSheet(command),
    );

class _QuickSheet extends StatefulWidget {
  const _QuickSheet(this.command);
  final QuickCommand? command;
  @override
  State<_QuickSheet> createState() => _QuickSheetState();
}

class _QuickSheetState extends State<_QuickSheet> {
  late var _command = widget.command;

  @override
  Widget build(BuildContext context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SheetHandle(),
              const SizedBox(height: 8),
              PaCard(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: QuickSettingsList(
                  input: QuickInput(_command?.name ?? '', _command == null ? null : ''),
                  maxHeight: MediaQuery.sizeOf(context).height * .6,
                  onCommand: (c) => setState(() => _command = c),
                  onDone: () => Navigator.of(context).pop(),
                ),
              ),
            ],
          ),
        ),
      );
}

class QuickSettingsList extends StatefulWidget {
  const QuickSettingsList({
    super.key,
    required this.input,
    required this.onCommand,
    required this.onDone,
    this.maxHeight = 260,
  });
  final QuickInput input;
  final ValueChanged<QuickCommand> onCommand;
  final VoidCallback onDone;
  final double maxHeight;

  @override
  State<QuickSettingsList> createState() => _QuickSettingsListState();
}

class _QuickSettingsListState extends State<QuickSettingsList> {
  String? _problem;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      await PaScope.read(context).loadHostSettings();
    } on Exception catch (e) {
      if (mounted) setState(() => _problem = settingsProblem(e));
    }
  }

  Future<void> _pick(QuickOption option) async {
    if (_busy) return;
    // The text may change while this runs, and the callback with it.
    final onDone = widget.onDone;
    setState(() => _busy = true);
    final done = await applyQuickOption(context, option);
    if (!mounted) return;
    setState(() => _busy = false);
    if (done) onDone();
  }

  Future<void> _stop() async {
    if (_busy) return;
    final onDone = widget.onDone;
    setState(() => _busy = true);
    final done = await stopHer(context);
    if (!mounted) return;
    setState(() => _busy = false);
    if (done) onDone();
  }

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return PaSelector<String?>(
      selector: (c) => c.store.meta(hostSettingsKey),
      builder: (context, raw, _) {
        final now = clock.now();
        final settings = HostSettings.parse(raw);
        final command = widget.input.arg == null ? null : widget.input.command;
        final note = Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: Text(_problem ?? (settings == null ? '正在读取…' : ''), style: PaText.caption.copyWith(color: t.muted)),
        );
        final List<Widget> rows;
        if (command == null || command == QuickCommand.stop) {
          rows = [
            for (final c in widget.input.matches)
              _row(t,
                  title: '/${c.name}',
                  detail: c.title,
                  value: settings == null
                      ? null
                      : switch (c) {
                          QuickCommand.stop => null,
                          QuickCommand.model => settings.modelName,
                          QuickCommand.quiet => settings.quietLabel(now),
                          QuickCommand.proactive => settings.notifyLabel,
                        },
                  onTap: c == QuickCommand.stop ? _stop : () => widget.onCommand(c)),
            if (_problem != null) note,
          ];
        } else if (settings == null || _problem != null) {
          rows = [note];
        } else {
          final options = matchOptions(command, settings, now, widget.input.arg!);
          rows = [
            for (final o in options)
              _row(t,
                  title: o.title,
                  detail: o.detail,
                  value: command == QuickCommand.model || o.arg.isEmpty ? null : o.arg,
                  selected: o.selected,
                  onTap: _busy ? null : () => _pick(o)),
            if (options.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Text(noMatch(command, widget.input.arg!), style: PaText.caption.copyWith(color: t.muted)),
              ),
          ];
        }
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: widget.maxHeight),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              for (final (i, row) in rows.indexed) ...[
                if (i > 0) Divider(height: 1, thickness: 1, color: t.divider),
                row,
              ],
            ]),
          ),
        );
      },
    );
  }

  Widget _row(PaTokens t, {required String title, String? detail, String? value, bool selected = false, VoidCallback? onTap}) =>
      Semantics(
        selected: selected,
        child: PaRow(
          title: title,
          subtitle: detail,
          value: value,
          trailing: selected ? PaIcon(PaIcons.check, size: 16, color: t.accent) : null,
          chevron: false,
          minHeight: 48,
          onTap: onTap,
        ),
      );
}
