// Full-screen picture: pinch or double-tap to zoom, save when it came from her.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'widgets/common.dart';

Future<void> showImageViewer(BuildContext context, ImageProvider image, {VoidCallback? onSave}) =>
    Navigator.of(context).push(PageRouteBuilder<void>(
      opaque: true,
      transitionDuration: const Duration(milliseconds: 180),
      reverseTransitionDuration: const Duration(milliseconds: 140),
      pageBuilder: (_, _, _) => ImageViewer(image: image, onSave: onSave),
      transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
    ));

class ImageViewer extends StatefulWidget {
  const ImageViewer({super.key, required this.image, this.onSave});
  final ImageProvider image;
  final VoidCallback? onSave;
  @override
  State<ImageViewer> createState() => _ImageViewerState();
}

class _ImageViewerState extends State<ImageViewer> {
  final _view = TransformationController();
  Offset _tap = Offset.zero;

  @override
  void dispose() {
    _view.dispose();
    super.dispose();
  }

  void _toggleZoom() {
    if (_view.value.getMaxScaleOnAxis() > 1.01) {
      _view.value = Matrix4.identity();
      return;
    }
    const zoom = 2.5;
    _view.value = Matrix4.identity()
      ..translateByDouble(-_tap.dx * (zoom - 1), -_tap.dy * (zoom - 1), 0, 1)
      ..scaleByDouble(zoom, zoom, 1, 1);
  }

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(fit: StackFit.expand, children: [
            GestureDetector(
              onDoubleTapDown: (d) => _tap = d.localPosition,
              onDoubleTap: _toggleZoom,
              child: InteractiveViewer(
                transformationController: _view,
                maxScale: 6,
                child: Image(
                  // Enough detail to zoom into, without decoding a 50 MP photo whole.
                  image: ResizeImage(widget.image, width: 3072, height: 3072, policy: ResizeImagePolicy.fit),
                  fit: BoxFit.contain,
                  semanticLabel: '图片，双击放大',
                  errorBuilder: (_, _, _) =>
                      const Center(child: Text('图片打不开', style: TextStyle(color: Colors.white70, fontSize: 15))),
                ),
              ),
            ),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  _button(PaIcons.close, '关闭', () => Navigator.pop(context)),
                  const Spacer(),
                  if (widget.onSave != null)
                    _button(PaIcons.download, '保存图片', () {
                      Navigator.pop(context);
                      widget.onSave!();
                    }),
                ]),
              ),
            ),
          ]),
        ),
      );

  Widget _button(PaIconData icon, String label, VoidCallback onTap) => RoundButton(
        icon: icon,
        label: label,
        bg: const Color(0x66000000),
        fg: Colors.white,
        shadow: const [],
        largeTarget: true,
        onTap: onTap,
      );
}
