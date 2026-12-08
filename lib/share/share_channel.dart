// Android share target (ACTION_SEND / SEND_MULTIPLE). The native side lives in
// android/app/src/main/kotlin/.../MainActivity.kt and copies shared content
// URIs into the app cache, so Dart only sees plain file paths.

import 'dart:async';

import 'package:flutter/services.dart';

class SharedFile {
  const SharedFile({required this.path, required this.mime, this.name, this.size});
  final String path;
  final String mime;
  final String? name;
  final int? size;
  bool get isImage => mime.startsWith('image/');
}

class SharePayload {
  const SharePayload({this.text, this.subject, this.files = const []});
  final String? text;
  final String? subject;
  final List<SharedFile> files;
  bool get isEmpty => (text == null || text!.trim().isEmpty) && files.isEmpty;

  static SharePayload? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final files = <SharedFile>[];
    for (final f in (raw['files'] as List?) ?? const []) {
      if (f is Map && f['path'] is String) {
        files.add(SharedFile(
          path: f['path'] as String,
          mime: (f['mime'] as String?) ?? 'application/octet-stream',
          name: f['name'] as String?,
          size: (f['size'] as num?)?.toInt(),
        ));
      }
    }
    final p = SharePayload(text: raw['text'] as String?, subject: raw['subject'] as String?, files: files);
    return p.isEmpty ? null : p;
  }
}

class ShareChannel {
  static const _ch = MethodChannel('dev.paopen.pa_mobile/share');
  final _ctrl = StreamController<SharePayload>.broadcast();

  Stream<SharePayload> get shares => _ctrl.stream;

  void init() {
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'share') {
        final p = SharePayload.fromMap(call.arguments);
        if (p != null) _ctrl.add(p);
      }
      return null;
    });
  }

  /// Content the app was launched with (cold start from the share sheet).
  Future<SharePayload?> initial() async {
    try {
      return SharePayload.fromMap(await _ch.invokeMethod<Object?>('initial'));
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// After sending a share, go back to the app it came from.
  Future<void> backToSource() async {
    try {
      await _ch.invokeMethod<void>('moveToBack');
    } on MissingPluginException {
      // not on Android
    } on PlatformException {
      // ignore
    }
  }
}
