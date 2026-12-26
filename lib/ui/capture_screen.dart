// Takes one photo for the composer. Pops with the file path, or null.

import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'widgets/common.dart';

class CaptureScreen extends StatefulWidget {
  const CaptureScreen({super.key});
  @override
  State<CaptureScreen> createState() => _CaptureScreenState();
}

class _CaptureScreenState extends State<CaptureScreen> with WidgetsBindingObserver {
  List<CameraDescription> _cameras = const [];
  CameraController? _camera;
  int _index = 0;
  bool _opening = false;
  bool _taking = false;
  String? _problem;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_open());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_camera?.dispose());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The permission dialog also makes the app inactive; leave that open alone.
    if (state == AppLifecycleState.inactive && !_opening && !_taking) {
      final camera = _camera;
      if (camera == null) return;
      setState(() => _camera = null);
      unawaited(camera.dispose());
    } else if (state == AppLifecycleState.resumed && _camera == null) {
      unawaited(_open());
    }
  }

  Future<void> _open() async {
    if (_opening) return;
    _opening = true;
    CameraController? next;
    String? problem;
    try {
      if (_cameras.isEmpty) {
        _cameras = await availableCameras();
        final back = _cameras.indexWhere((c) => c.lensDirection == CameraLensDirection.back);
        _index = back < 0 ? 0 : back;
      }
      if (_cameras.isEmpty) {
        problem = '这台手机没有可用的相机';
      } else {
        next = CameraController(_cameras[_index], ResolutionPreset.ultraHigh, enableAudio: false);
        await next.initialize();
      }
    } on CameraException catch (e) {
      problem = e.code.startsWith('CameraAccess') ? '请在系统设置里允许 PA 使用相机' : '相机打不开，稍后再试';
    } on Exception {
      problem = '相机打不开，稍后再试';
    } finally {
      _opening = false;
    }
    if (!mounted || problem != null) {
      unawaited(next?.dispose());
      next = null;
    }
    if (mounted) {
      setState(() {
        _camera = next;
        _problem = problem;
      });
    }
  }

  Future<void> _flip() async {
    if (_cameras.length < 2 || _opening || _taking) return;
    final now = _cameras[_index].lensDirection;
    final other = _cameras.indexWhere((c) => c.lensDirection != now);
    if (other < 0) return;
    _index = other;
    final old = _camera;
    setState(() => _camera = null);
    await old?.dispose();
    await _open();
  }

  Future<void> _take() async {
    final camera = _camera;
    if (camera == null || _taking) return;
    setState(() => _taking = true);
    try {
      final shot = await camera.takePicture();
      if (mounted) Navigator.pop(context, shot.path);
    } on CameraException {
      if (mounted) {
        setState(() => _taking = false);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('没拍下来，再试一次')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final camera = _camera;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Column(children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(padding: const EdgeInsets.all(8), child: _button(PaIcons.close, '关闭', () => Navigator.pop(context))),
            ),
            Expanded(
              child: Center(
                child: camera != null
                    ? CameraPreview(camera)
                    : _problem == null
                        ? const CircularProgressIndicator(color: Colors.white)
                        : Padding(
                            padding: const EdgeInsets.all(32),
                            child: Text(_problem!,
                                textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70, fontSize: 15)),
                          ),
              ),
            ),
            SizedBox(
              height: 128,
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                const SizedBox(width: 48),
                Pressable(
                  onTap: camera == null || _taking ? null : _take,
                  semanticLabel: '拍照',
                  scale: .92,
                  child: Container(
                    width: 72,
                    height: 72,
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 3)),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                          shape: BoxShape.circle, color: camera == null || _taking ? Colors.white38 : Colors.white),
                    ),
                  ),
                ),
                _cameras.length > 1 ? _button(PaIcons.rotate, '切换前后相机', _flip) : const SizedBox(width: 48),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _button(PaIconData icon, String label, VoidCallback onTap) => RoundButton(
        icon: icon, label: label, bg: const Color(0x33FFFFFF), fg: Colors.white, shadow: const [], largeTarget: true, onTap: onTap);
}
