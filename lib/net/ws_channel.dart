import 'dart:async';
import 'dart:io';

/// The bits of a WebSocket the connection needs. Lets tests swap in a fake.
abstract class WsChannel {
  Stream<String> get messages;
  void send(String text);
  Future<void> close([int? code, String? reason]);

  /// Close code once [messages] is done.
  int? get closeCode;
  String? get closeReason;
}

typedef WsConnector = Future<WsChannel> Function(Uri url);

/// dart:io implementation (Android, iOS, desktop, tests).
class IoWsChannel implements WsChannel {
  IoWsChannel._(this._ws);
  final WebSocket _ws;

  static Future<WsChannel> connect(Uri url) async {
    final ws = await WebSocket.connect(url.toString()).timeout(const Duration(seconds: 15));
    return IoWsChannel._(ws);
  }

  @override
  Stream<String> get messages => _ws.where((e) => e is String).cast<String>();

  @override
  void send(String text) {
    if (_ws.readyState == WebSocket.open) _ws.add(text);
  }

  @override
  Future<void> close([int? code, String? reason]) => _ws.close(code, reason);

  @override
  int? get closeCode => _ws.closeCode;

  @override
  String? get closeReason => _ws.closeReason;
}
