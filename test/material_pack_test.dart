import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_mobile/ui/material_pack.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'reads a versioned PNG pack and rejects unexpected archive paths',
    () async {
      final temp = await Directory.systemTemp.createTemp('pa_material');
      addTearDown(() => temp.delete(recursive: true));
      final source = File('${temp.path}/pack.zip');
      final manifest = utf8.encode('{"version":1,"name":"纸纹"}');
      final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==',
      );
      Archive pack(String imageName) => Archive()
        ..addFile(ArchiveFile('manifest.json', manifest.length, manifest))
        ..addFile(ArchiveFile(imageName, png.length, png));
      await source.writeAsBytes(ZipEncoder().encode(pack('texture.png')));
      final loaded = await MaterialPack.read(source);
      expect(loaded.name, '纸纹');
      expect(loaded.texture, png);
      await source.writeAsBytes(ZipEncoder().encode(pack('../texture.png')));
      await expectLater(MaterialPack.read(source), throwsFormatException);
    },
  );
}
