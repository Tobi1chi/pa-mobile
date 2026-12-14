import 'dart:typed_data' show Endian;
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';

import 'pa_skin.dart';
import 'pack_archive.dart';

typedef Json = Map<String, dynamic>;

Json _map(Object? v, String label) {
  if (v is! Json) throw FormatException('$label 应为对象');
  return v;
}

Json _merge(Json base, Json variant) => {
  ...base,
  for (final entry in variant.entries)
    entry.key: base[entry.key] is Json && entry.value is Json ? _merge(base[entry.key], entry.value) : entry.value,
};

ui.Color _color(Object? value) {
  if (value is! String || !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value)) {
    throw FormatException('需要 #RRGGBB 颜色 · $value');
  }
  return ui.Color(0xff000000 | int.parse(value.substring(1), radix: 16));
}

double _range(Object? v, num min, num max, String field) {
  if (v is! num || !v.isFinite || v < min || v > max) throw FormatException('$field 应在 $min–$max 之间');
  return v.toDouble();
}

class ResourceResolver {
  ResourceResolver(this.root, this.uid);
  final Directory root;
  final String uid;
  final warnings = <String>{};
  final _sizes = <String, ui.Size>{};
  final _fonts = <String, String>{};
  int _pixels = 0;

  File _file(Object? path, List<String> extensions) {
    final name = resourcePath(path);
    if (!extensions.contains(name.split('.').last.toLowerCase())) throw FormatException('素材格式错误 · $name');
    final file = File('${root.path}/$name');
    if (!file.existsSync()) throw FormatException('缺少素材 · $name');
    return file;
  }

  Future<Json> json(Object path) async {
    final file = _file(path, ['json']);
    try {
      return _map(jsonDecode(await file.readAsString()), '$path');
    } on FormatException {
      throw FormatException('无法解析 · $path');
    }
  }

  Future<File> image(Object? path) async {
    final file = _file(path, ['png']);
    if (_sizes.containsKey(file.path)) return file;
    final bytes = await file.readAsBytes();
    final data = ByteData.sublistView(bytes);
    if (bytes.length < 24 || data.getUint64(0) != 0x89504e470d0a1a0a) throw FormatException('无效 PNG · $path');
    final w = data.getUint32(16), h = data.getUint32(20);
    _pixels += w * h;
    if (w < 1 || h < 1 || w > 2048 || h > 2048 || _pixels > 12 * 1024 * 1024) {
      throw FormatException('图片尺寸或总像素超限 · $path');
    }
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      try {
        if (codec.frameCount != 1) throw const FormatException();
        (await codec.getNextFrame()).image.dispose();
      } finally {
        codec.dispose();
      }
    } catch (_) {
      throw FormatException('无法解码静态 PNG · $path');
    }
    _sizes[file.path] = ui.Size(w.toDouble(), h.toDouble());
    return file;
  }

  Future<String> _font(Object path) async {
    final file = _file(path, ['ttf', 'otf']);
    if (_fonts.containsKey(file.path)) return _fonts[file.path]!;
    final data = ByteData.sublistView(await file.readAsBytes());
    if (data.lengthInBytes < 12 || ![0x10000, 0x4f54544f].contains(data.getUint32(0))) {
      throw FormatException('字体格式错误 · $path');
    }
    final count = data.getUint16(4);
    if (count < 1 || count * 16 + 12 > data.lengthInBytes) throw FormatException('字体目录损坏 · $path');
    final tables = <int>{};
    for (int i = 12; i < count * 16 + 12; i += 16) {
      tables.add(data.getUint32(i));
      if (data.getUint32(i + 8) + data.getUint32(i + 12) > data.lengthInBytes) {
        throw FormatException('字体数据损坏 · $path');
      }
    }
    if (!tables.containsAll([0x636d6170, 0x68656164, 0x6d617870])) throw FormatException('缺少字体表 · $path');
    final family = 'pa-$uid-${_fonts.length}';
    final loader = FontLoader(family)..addFont(Future.value(data));
    await loader.load();
    return _fonts[file.path] = family;
  }

  Future<File> _sound(Object? path) async {
    final file = _file(path, ['wav']);
    final data = ByteData.sublistView(await file.readAsBytes());
    const le = Endian.little;
    int align = 0, rate = 0, samples = 0;
    if (data.lengthInBytes >= 44 && data.getUint32(0) == 0x52494646 && data.getUint32(8) == 0x57415645) {
      for (int i = 12; i + 8 <= data.lengthInBytes;) {
        final tag = data.getUint32(i), n = data.getUint32(i + 4, le);
        if (i + 8 + n > data.lengthInBytes) throw FormatException('WAV 数据损坏 · $path');
        if (tag == 0x666d7420 && n >= 16 && data.getUint16(i + 8, le) == 1 && data.getUint16(i + 22, le) == 16) {
          align = data.getUint16(i + 10, le) * 2;
          rate = data.getUint32(i + 12, le);
        } else if (tag == 0x64617461) {
          samples += n;
        }
        i += 8 + n + (n & 1);
      }
    }
    if (![2, 4].contains(align) || rate < 8000 || rate > 48000 || samples < align || samples > 10 * rate * align) {
      throw FormatException('需要 10 秒内的 16 位 PCM WAV · $path');
    }
    return file;
  }

  Future<PaSkin> resolve(Json theme, {required bool dark, bool legacy = false}) async {
    final mode = dark ? 'dark' : 'light';
    final config = _merge(theme, _map(theme[mode] ?? <String, dynamic>{}, mode));
    Json section(String key, List<String> allowed) {
      final values = _map(config[key] ?? <String, dynamic>{}, key);
      for (final name in values.keys.where((k) => !allowed.contains(k))) {
        warnings.add('暂不支持 $key.$name，使用默认效果');
      }
      return Map.fromEntries(values.entries.where((e) => allowed.contains(e.key)));
    }

    final colors = section('colors', [
      'accent',
      'ink',
      'text2',
      'muted',
      'bg',
      'card',
      'fill',
      'sheet',
      'divider',
    ]).map((k, v) => MapEntry(k, _color(v)));
    final type = section('typography', ['family']);
    final backgrounds = <String, SkinBackground>{};
    for (final e in section('backgrounds', ['home', 'settings', 'dashboard', 'default']).entries) {
      final b = _map(e.value, e.key);
      backgrounds[e.key] = SkinBackground(
        await image(b['image']),
        _range(b['opacity'] ?? .14, 0, 1, 'opacity'),
        hideOffline: legacy,
      );
    }
    final components = <String, SkinSurface>{};
    for (final e in section('components', [
      'card',
      'bubble.user',
      'bubble.agent',
      'button.primary',
      'input',
      'avatar',
    ]).entries) {
      final b = _map(e.value, e.key);
      final file = b['texture'] == null ? null : await image(b['texture']);
      final size = _sizes[file?.path];
      ui.Rect? rect;
      final slice = b['slice'];
      if (slice != null) {
        if (size == null || slice is! List || slice.length != 4 || slice.any((n) => n is! int || n < 0)) {
          throw FormatException('九宫格需要图片和四个非负整数 · ${e.key}');
        }
        rect = ui.Rect.fromLTRB(
          slice[0].toDouble(),
          slice[1].toDouble(),
          size.width - slice[2],
          size.height - slice[3],
        );
        if (rect.isEmpty) throw FormatException('九宫格中心没有面积 · ${b['texture']}');
      }
      components[e.key] = SkinSurface(
        texture: file,
        sourceSize: size,
        centerSlice: rect,
        color: b['color'] == null ? null : _color(b['color']),
        radius: b['radius'] == null ? null : _range(b['radius'], 0, 80, 'radius'),
      );
    }
    final icons = <String, File>{};
    for (final e in section('icons', ['send', 'add', 'voice', 'board', 'settings']).entries) {
      icons[e.key] = await image(e.value);
    }
    final sounds = <String, File>{};
    for (final e in section('sounds', ['message', 'call', 'gentle']).entries) {
      sounds[e.key] = await _sound(e.value);
    }
    SkinAnimation? thinking;
    final animation = section('animations', ['thinking'])['thinking'];
    if (animation != null) {
      final spec = await json(animation);
      final frames = spec['frames'];
      if (frames is! List || frames.isEmpty || frames.length > 24) throw FormatException('动画需要 1–24 帧 · $animation');
      final files = <File>[];
      for (final path in frames) {
        final file = await image(path);
        if (_sizes[file.path]!.longestSide > 512) throw FormatException('动效帧超过 512 像素 · $path');
        files.add(file);
      }
      thinking = SkinAnimation(files, _range(spec['frameMs'] ?? 180, 60, 2000, 'frameMs').round());
    }
    return PaSkin(
      colors: colors,
      components: components,
      backgrounds: backgrounds,
      icons: icons,
      sounds: sounds,
      thinking: thinking,
      fontFamily: type['family'] == null ? null : await _font(type['family']),
    );
  }
}
