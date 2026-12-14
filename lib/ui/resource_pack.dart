import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import '../store/thread_store.dart';
import '../util/uuid.dart';
import 'pa_skin.dart';
import 'pack_archive.dart';
import 'resource_resolver.dart';

class PackInfo {
  PackInfo(this.uid, this.root, this.manifest);
  final String uid;
  final Directory root;
  final Json manifest;
  String get name => manifest['name'];
  String get author => manifest['author'] ?? '本地导入';
  String get id => manifest['id'] ?? uid;
  String get version => manifest['version'].toString();
  int get format => manifest['format'] ?? 1;
  File? get preview => manifest['preview'] == null ? null : File('${root.path}/${manifest['preview']}');
}

class PackPreview {
  PackPreview(this.info, this._light, this._dark, this.warnings, this._store);
  final PackInfo info;
  final PaSkin _light, _dark;
  final List<String> warnings;
  final ThreadStore _store;

  PaSkin get light => _store.meta('ui.theme') == null ? _light : _light.manualAccent;
  PaSkin get dark => _store.meta('ui.theme') == null ? _dark : _dark.manualAccent;
}

/// The filesystem holds immutable versions. SQLite is the commit point for
/// selection, sound references and the catalog, including on cold recovery.
class ResourcePackManager {
  ResourcePackManager(this._store, this._changed, {Future<Directory> Function()? supportDir})
    : _support = supportDir ?? getApplicationSupportDirectory;
  final Future<Directory> Function() _support;
  final ThreadStore _store;
  final VoidCallback _changed;
  late final Future<Directory> _root = _support().then((d) => Directory('${d.path}/pa_packs'));
  List<PackInfo> installed = const [];
  PackPreview? selection;
  PackInfo? get active => selection?.info;
  String? warning;
  final _staged = <String>{};

  Future<void> init() async {
    final catalog = _store.meta('pack.catalog');
    final old = _store.meta('ui.texturePath');
    if (catalog == null && old == null && _store.meta('pack.pending') == null) return;
    final dir = await _root;
    if (catalog != null) {
      final items = jsonDecode(catalog) as Json;
      installed = List.unmodifiable(
        items.entries.map((e) => PackInfo(e.key, Directory('${dir.path}/${e.key}'), e.value as Json)),
      );
    }
    if (await dir.exists()) {
      final paths = installed.map((i) => i.root.path).toSet();
      await for (final entry in dir.list(followLinks: false)) {
        if (entry is Directory && !paths.contains(entry.path)) await entry.delete(recursive: true);
      }
    }
    if (catalog == null && old != null) {
      final file = File(old);
      if (!await file.exists() || await file.length() > 2 * 1024 * 1024) {
        warning = '旧版纹理已不可用，已恢复默认外观';
        return;
      }
      final name = _store.meta('ui.textureName') ?? '原有纹理';
      final PackPreview migrated;
      try {
        migrated = await _stage((d) async {
          await file.copy('${d.path}/texture.png');
          await File('${d.path}/manifest.json').writeAsString(jsonEncode({'version': 1, 'name': name}));
        });
      } on Exception {
        warning = '旧版纹理无法读取，已使用默认外观';
        return;
      }
      await apply(migrated);
      return;
    }
    final selected = _store.meta('pack.selected');
    if (selected == null) return;
    for (final id in [selected, _store.meta('pack.previous')]) {
      final item = installed.where((p) => p.uid == id).firstOrNull;
      if (item == null) continue;
      final PackPreview value;
      try {
        value = await preview(item);
      } on Exception {
        continue;
      }
      await _commit(installed, value, previous: id == selected ? _store.meta('pack.previous') : null);
      if (id != selected) warning = '上次使用的包无法加载，已切回上一版';
      return;
    }
    await restore();
    warning = '上次使用的包无法加载，已恢复默认外观';
  }

  Future<PackPreview> _stage(Future<void> Function(Directory) write, {int? compressed}) async {
    final uid = uuidV4();
    final dir = await _root;
    final tmp = Directory('${dir.path}/.import-$uid');
    final target = Directory('${dir.path}/$uid');
    await _store.setMeta('pack.pending', '1');
    await tmp.create(recursive: true);
    try {
      await write(tmp);
      var manifest = await ResourceResolver(tmp, uid).json('manifest.json');
      if (manifest['format'] == null && manifest['version'] == 1) {
        if ((compressed ?? 0) > 2 * 1024 * 1024 ||
            await tmp.list().length != 2 ||
            await File('${tmp.path}/texture.png').length() > 2 * 1024 * 1024) {
          throw const FormatException('旧版包只允许清单和 2 MB 内的 texture.png');
        }
        manifest = {'name': manifest['name'], 'version': 1, 'preview': 'texture.png'};
      } else if (manifest['format'] is! int || manifest['format'] != 2) {
        throw const FormatException('仅支持 v1 和 v2 材质包');
      }
      for (final key in [
        'name',
        if (manifest['format'] == 2) ...['id', 'version', 'author'],
      ]) {
        final v = manifest[key];
        if (v is! String || v.trim().isEmpty || v.length > 80) throw FormatException('清单字段无效 · $key');
      }
      if (manifest['preview'] != null && manifest['preview'] is! String) {
        throw const FormatException('预览图路径无效');
      }
      await tmp.rename(target.path);
      final info = PackInfo(uid, target, manifest);
      final result = await _read(info);
      _staged.add(uid);
      return result;
    } catch (_) {
      for (final d in [tmp, target]) {
        if (await d.exists()) await d.delete(recursive: true);
      }
      rethrow;
    }
  }

  Future<PackPreview> example() async {
    final asset = await rootBundle.load('assets/packs/pixel-cat.zip');
    return _import(Uint8List.sublistView(asset));
  }

  Future<PackPreview> importFile(File file) async {
    if (await file.length() > maxPackBytes) throw const FormatException('ZIP 超过 16 MB');
    return _import(await file.readAsBytes());
  }

  Future<PackPreview> _import(Uint8List bytes) =>
      _stage((dir) => compute(extractPack, (bytes, dir.path)), compressed: bytes.length);

  Future<PackPreview> preview(PackInfo info) async {
    if (!installed.contains(info)) throw const FormatException('这个版本已删除');
    return _read(info);
  }

  Future<PackPreview> _read(PackInfo info) async {
    final resolver = ResourceResolver(info.root, info.uid);
    if (info.manifest['preview'] != null) await resolver.image(info.manifest['preview']);
    final legacy = info.format == 1;
    final Json theme = legacy
        ? {
            'backgrounds': {
              'home': {'image': 'texture.png', 'opacity': .14},
            },
            'dark': {
              'backgrounds': {
                'home': {'opacity': .08},
              },
            },
          }
        : await resolver.json('theme.json');
    final light = await resolver.resolve(theme, dark: false, legacy: legacy);
    final dark = await resolver.resolve(theme, dark: true, legacy: legacy);
    if (light.sounds.isNotEmpty || dark.sounds.isNotEmpty) {
      resolver.warnings.add('铃声遵循个人设置、系统通知通道和静音模式。iOS 系统来电使用系统铃声。');
    }
    return PackPreview(info, light, dark, resolver.warnings.toList(), _store);
  }

  Future<void> _commit(List<PackInfo> next, PackPreview? value, {String? previous}) async {
    await _store.updateMeta({
      'pack.catalog': jsonEncode({for (final i in next) i.uid: i.manifest}),
      'pack.selected': value?.info.uid,
      'pack.previous': previous,
      'pack.pending': null,
      'ui.texturePath': null,
      'ui.textureName': null,
      ..._soundPaths(value),
    });
    installed = List.unmodifiable(next);
    selection = value;
    warning = null;
    _changed();
  }

  Map<String, String?> _soundPaths(PackPreview? value) {
    final dark = switch (_store.meta('ui.display')) {
      '0' => false,
      '1' => true,
      _ => WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark,
    };
    final sounds = (dark ? value?.dark : value?.light)?.sounds;
    return {
      for (final e in const {'3': 'message', '4': 'call', 'gentle': 'gentle'}.entries)
        'pack.sound.${e.key}': sounds?[e.value]?.path,
    };
  }

  // Serialize catalog commits and OS brightness changes. Compute the effective
  // sound paths only after the preceding selection has become visible.
  Future<void> _tail = Future.value();
  Future<void> _serialize(Future<void> Function() change) {
    final result = _tail.then((_) => change());
    _tail = result.catchError((Object _) {});
    return result;
  }

  Future<void> refreshMode() => _serialize(() async {
    if (selection == null) return;
    await _store.updateMeta(_soundPaths(selection));
    _changed();
  });

  Future<void> apply(PackPreview value) => _serialize(() async {
    final info = value.info;
    if (!installed.contains(info) && !_staged.contains(info.uid)) throw const FormatException('预览已失效');
    if (active == info) return;
    await _commit([if (!installed.contains(info)) info, ...installed], value, previous: active?.uid);
    _staged.remove(info.uid);
  });

  Future<void> restore() => _serialize(() => _commit(installed, null));

  Future<void> discard(PackPreview value) async {
    if (_staged.remove(value.info.uid)) await _removeFiles(value.info);
  }

  Future<void> _removeFiles(PackInfo info) async {
    await WidgetsBinding.instance.endOfFrame;
    if (await info.root.exists()) await info.root.delete(recursive: true);
  }

  Future<void> delete(PackInfo info) => _serialize(() async {
    if (!installed.contains(info)) return;
    final prev = _store.meta('pack.previous');
    await _commit(
      installed.where((p) => p != info).toList(),
      active == info ? null : selection,
      previous: active == info || prev == info.uid ? null : prev,
    );
    await _removeFiles(info);
  });

  Future<Uint8List> export(PackInfo info) async {
    if (!installed.contains(info)) throw const FormatException('这个版本已删除');
    return compute(encodePack, info.root.path);
  }
}
