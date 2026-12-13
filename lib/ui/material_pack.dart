import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';

class MaterialPack {
  const MaterialPack({required this.name, required this.texture});

  final String name;
  final Uint8List texture;
  static const maxBytes = 2 * 1024 * 1024;

  static Future<MaterialPack> read(File file) async {
    if (await file.length() > maxBytes) {
      throw const FormatException('材质包超过 2 MB');
    }
    final zip = ZipDecoder().decodeBytes(
      await file.readAsBytes(),
      throwOnError: true,
    );
    const names = {'manifest.json', 'texture.png'};
    if (zip.length != names.length) throw const FormatException('材质包需要清单和纹理图片');
    for (final entry in zip) {
      if (!names.contains(entry.name) ||
          !entry.isFile ||
          entry.isSymbolicLink ||
          entry.size > maxBytes) {
        throw const FormatException('材质包包含不支持的文件');
      }
    }
    final manifest = zip.findFile('manifest.json');
    final image = zip.findFile('texture.png');
    if (manifest == null || image == null || manifest.size > 4096) {
      throw const FormatException('材质包清单无效');
    }
    final data = jsonDecode(utf8.decode(manifest.content));
    if (data is! Map || data['version'] != 1 || data['name'] is! String) {
      throw const FormatException('需要版本 1 的材质包清单');
    }
    final name = (data['name'] as String).trim();
    if (name.isEmpty || name.length > 40) {
      throw const FormatException('材质名称需要 1–40 个字符');
    }
    final texture = image.content;
    if (texture.length < 24 ||
        ByteData.sublistView(texture).getUint64(0) != 0x89504E470D0A1A0A) {
      throw const FormatException('材质图片需要使用 PNG');
    }
    final size = ByteData.sublistView(texture);
    final width = size.getUint32(16);
    final height = size.getUint32(20);
    if (width == 0 || height == 0 || width > 2048 || height > 2048) {
      throw const FormatException('材质图片最大为 2048 × 2048');
    }
    final codec = await ui.instantiateImageCodec(texture);
    try {
      final frame = await codec.getNextFrame();
      frame.image.dispose();
    } finally {
      codec.dispose();
    }
    return MaterialPack(name: name, texture: texture);
  }
}
