import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';

const maxPackBytes = 16 * 1024 * 1024;
const maxExpanded = 32 * 1024 * 1024;

String resourcePath(Object? path) {
  if (path is! String ||
      path.length > 180 ||
      path.contains(RegExp(r'[\\:%?#\x00-\x1f]')) ||
      path.split('/').any((p) => p.isEmpty || p == '.' || p == '..' || p.trim() != p)) {
    throw FormatException('无效的本地素材路径 · $path');
  }
  return path;
}

/// Read the central directory before inflation. Archive's high-level decoder
/// merges duplicate names, so validate each original entry instead.
Future<void> extractPack((Uint8List, String) input) async {
  final (bytes, folder) = input;
  final names = <String>{};
  var total = 0;
  try {
    for (final h in ZipDirectory().headers(InputMemoryStream(bytes), verify: true)) {
      final directory = h.filename.endsWith('/');
      final name = resourcePath(directory ? h.filename.substring(0, h.filename.length - 1) : h.filename);
      final mode = h.externalFileAttributes >> 16 & 0xf000;
      if (!names.add(name.toLowerCase()) ||
          names.length > 128 ||
          (mode != 0 && mode != (directory ? 0x4000 : 0x8000)) ||
          h.generalPurposeBitFlag & 1 != 0 ||
          ![0, 8].contains(h.compressionMethod)) {
        throw FormatException('条目重复、超限或类型不受支持 · $name');
      }
      if (directory) continue;
      final extension = name.split('.').last.toLowerCase();
      final limit = switch (extension) {
        'json' => 64 * 1024,
        'png' || 'otf' || 'ttf' => 8 * 1024 * 1024,
        'wav' => 2 * 1024 * 1024,
        _ => throw FormatException('不支持的文件 · $name'),
      };
      total += h.uncompressedSize;
      if (h.uncompressedSize <= 0 || h.uncompressedSize > limit || total > maxExpanded) {
        throw FormatException('素材超过大小限制 · $name');
      }
      final file = h.file!;
      if (file.filename != name || file.uncompressedSize != h.uncompressedSize) {
        throw FormatException('文件信息不一致 · $name');
      }
      file.verify = true;
      file.throwOnError = true;
      final output = OutputMemoryStream();
      file.decompress(output);
      if (output.length != h.uncompressedSize) throw FormatException('素材损坏 · $name');
      final target = File('$folder/$name');
      await target.parent.create(recursive: true);
      await target.writeAsBytes(output.getBytes(), flush: true);
    }
  } on ArchiveException {
    throw const FormatException('ZIP 已损坏或格式不受支持');
  }
  if (!names.contains('manifest.json')) throw const FormatException('缺少 manifest.json');
}

Future<Uint8List> encodePack(String directory) async {
  final archive = Archive();
  await for (final file in Directory(directory).list(recursive: true, followLinks: false)) {
    if (file is! File) continue;
    final bytes = await file.readAsBytes();
    archive.addFile(ArchiveFile(file.path.substring(directory.length + 1), bytes.length, bytes));
  }
  final bytes = ZipEncoder().encode(archive);
  if (bytes.length > maxPackBytes) throw const FormatException('导出文件超过 16 MB');
  return Uint8List.fromList(bytes);
}
