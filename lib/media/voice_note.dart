// Short voice messages: 16 kHz mono AAC, small to send and what speech
// recognition expects.

import 'dart:io';

import 'package:clock/clock.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

const voiceNoteMime = 'audio/mp4';
const voiceNoteLimit = Duration(seconds: 60);

/// The length travels in the file name, so both sides can show it.
String voiceNoteName(Duration length) => '语音${length.inSeconds}秒.m4a';

/// "语音7秒.m4a" → 7. Null for audio that was not recorded here.
int? voiceNoteSeconds(String? name) =>
    int.tryParse(RegExp(r'^语音(\d+)秒\.').firstMatch(name ?? '')?.group(1) ?? '');

abstract class VoiceNoteRecorder {
  /// Tests replace this.
  static VoiceNoteRecorder Function() create = _DeviceRecorder.new;

  Future<bool> hasPermission({required bool request});
  Future<void> start();

  /// Path of the finished recording.
  Future<String?> stop();

  /// Stops and deletes the recording.
  Future<void> cancel();

  /// Loudness 0–1.
  Stream<double> get levels;
  Future<void> dispose();
}

class _DeviceRecorder implements VoiceNoteRecorder {
  final _recorder = AudioRecorder();

  @override
  Future<bool> hasPermission({required bool request}) => _recorder.hasPermission(request: request);

  @override
  Future<void> start() async {
    final dir = Directory('${(await getApplicationSupportDirectory()).path}/voice');
    await dir.create(recursive: true);
    await _recorder.start(
      const RecordConfig(encoder: AudioEncoder.aacLc, sampleRate: 16000, numChannels: 1, bitRate: 32000, noiseSuppress: true),
      path: '${dir.path}/${clock.now().millisecondsSinceEpoch}.m4a',
    );
  }

  @override
  Future<String?> stop() => _recorder.stop();

  @override
  Future<void> cancel() => _recorder.cancel();

  @override
  Stream<double> get levels => _recorder
      .onAmplitudeChanged(const Duration(milliseconds: 100))
      .map((a) => ((a.current + 50) / 50).clamp(0.0, 1.0));

  @override
  Future<void> dispose() => _recorder.dispose();
}
