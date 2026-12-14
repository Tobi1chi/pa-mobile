import 'dart:io';
import 'dart:ui';

class SkinBackground {
  const SkinBackground(this.image, this.opacity, {this.hideOffline = false});
  final File image;
  final double opacity;
  final bool hideOffline;
}

class SkinSurface {
  const SkinSurface({this.texture, this.sourceSize, this.centerSlice, this.radius, this.color});
  final File? texture;
  final Size? sourceSize;
  final Rect? centerSlice;
  final double? radius;
  final Color? color;
}

class SkinAnimation {
  SkinAnimation(List<File> frames, this.frameMs) : frames = List.unmodifiable(frames);
  final List<File> frames;
  final int frameMs;
}

/// Resolved once per variant. No JSON parsing, I/O or platform calls in build().
class PaSkin {
  PaSkin({
    Map<String, Color> colors = const {},
    Map<String, SkinBackground> backgrounds = const {},
    Map<String, SkinSurface> components = const {},
    Map<String, File> icons = const {},
    Map<String, File> sounds = const {},
    this.thinking,
    this.fontFamily,
  }) : colors = Map.unmodifiable(colors),
       backgrounds = Map.unmodifiable(backgrounds),
       components = Map.unmodifiable(components),
       icons = Map.unmodifiable(icons),
       sounds = Map.unmodifiable(sounds);
  final Map<String, Color> colors;
  final Map<String, SkinBackground> backgrounds;
  final Map<String, SkinSurface> components;
  final Map<String, File> icons;
  final Map<String, File> sounds;
  final String? fontFamily;
  final SkinAnimation? thinking;

  late final PaSkin manualAccent = PaSkin(
    colors: {...colors}..remove('accent'),
    backgrounds: backgrounds,
    components: components,
    icons: icons,
    sounds: sounds,
    thinking: thinking,
    fontFamily: fontFamily,
  );
}
