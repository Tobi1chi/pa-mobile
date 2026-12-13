import 'dart:async';

import 'package:material_ui/material_ui.dart';

/// Fires once a minute, aligned to the wall clock, and only while something
/// listens. Countdown labels ("28 分钟内") subscribe to this instead of the
/// whole screen rebuilding on a periodic timer.
class MinuteTicker extends ChangeNotifier {
  MinuteTicker._();
  static final instance = MinuteTicker._();

  Timer? _timer;
  int _listeners = 0;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    if (_listeners++ == 0) _arm();
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (--_listeners == 0) {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _arm() {
    final now = DateTime.now();
    final next = DateTime(now.year, now.month, now.day, now.hour, now.minute + 1);
    _timer = Timer(next.difference(now), () {
      notifyListeners();
      if (_listeners > 0) _arm();
    });
  }
}

/// Rebuilds [builder] every minute.
class EveryMinute extends StatelessWidget {
  const EveryMinute({super.key, required this.builder});
  final WidgetBuilder builder;
  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: MinuteTicker.instance, builder: (context, _) => builder(context));
}
