// Fine-grained state selection over PaController so high-frequency updates
// (RTT pongs, typing indicators, activity text) never force full-tree or
// thread-list rebuilds.

import 'package:material_ui/material_ui.dart';

import '../state/pa_controller.dart';
import 'app.dart';
import 'resource_pack.dart';

class PaSelector<T> extends StatefulWidget {
  const PaSelector({
    super.key,
    required this.selector,
    required this.builder,
    this.child,
  });

  final T Function(PaController controller) selector;
  final Widget Function(BuildContext context, T value, Widget? child) builder;
  final Widget? child;

  @override
  State<PaSelector<T>> createState() => _PaSelectorState<T>();
}

class _PaSelectorState<T> extends State<PaSelector<T>> {
  PaController? _controller;
  late T _value;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = PaScope.read(context);
    if (!identical(_controller, next)) {
      _controller?.removeListener(_onChanged);
      _controller = next;
      _value = widget.selector(next);
      next.addListener(_onChanged);
    }
  }

  @override
  void didUpdateWidget(covariant PaSelector<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final c = _controller;
    if (c != null) _value = widget.selector(c);
  }

  void _onChanged() {
    final c = _controller;
    if (c == null || !mounted) return;
    final next = widget.selector(c);
    if (next != _value) {
      setState(() => _value = next);
    }
  }

  @override
  void dispose() {
    _controller?.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _value, widget.child);
}

@immutable
class PaAppearance {
  const PaAppearance({required this.accentIndex, required this.themeMode, this.pack, this.manualAccent = false});
  final PackPreview? pack;
  final bool manualAccent;
  final int accentIndex;
  final ThemeMode themeMode;

  static PaAppearance from(PaController c) {
    if (c.phase == AppPhase.loading) {
      return const PaAppearance(accentIndex: 0, themeMode: ThemeMode.system);
    }
    final accent = (int.tryParse(c.store.meta('ui.theme') ?? '') ?? 0).clamp(0, 4);
    final mode = switch (c.store.meta('ui.display') ?? '2') {
      '0' => ThemeMode.light,
      '1' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    return PaAppearance(accentIndex: accent, themeMode: mode,
        pack: c.packs.selection, manualAccent: c.store.meta('ui.theme') != null);
  }

  @override
  bool operator ==(Object other) =>
      other is PaAppearance && other.accentIndex == accentIndex && other.themeMode == themeMode &&
      other.pack == pack && other.manualAccent == manualAccent;

  @override
  int get hashCode => Object.hash(accentIndex, themeMode, pack, manualAccent);
}
