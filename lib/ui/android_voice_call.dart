import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:record/record.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

class AndroidVoiceCall extends StatefulWidget {
  const AndroidVoiceCall({super.key, required this.address, required this.agent, required this.onMinimize, required this.onEnd});
  final Uri address;
  final String agent;
  final VoidCallback onMinimize;
  final VoidCallback onEnd;

  @override
  State<AndroidVoiceCall> createState() => _AndroidVoiceCallState();
}

class _AndroidVoiceCallState extends State<AndroidVoiceCall> {
  late final WebViewController _web;
  bool _failed = false;
  bool _installed = false;

  @override
  void initState() {
    super.initState();
    _web = WebViewController(onPermissionRequest: (request) => unawaited(_microphone(request)))
      ..setBackgroundColor(const Color(0xFFE9E6FF))
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel('PaVoiceShell', onMessageReceived: (message) {
        if (!mounted) return;
        if (message.message == 'minimize') widget.onMinimize();
        if (message.message == 'pop') widget.onEnd();
      })
      ..setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (request) {
          final address = Uri.tryParse(request.url);
          return address != null && address.scheme == 'https' && address.origin == widget.address.origin
              ? NavigationDecision.navigate : NavigationDecision.prevent;
        },
        onPageFinished: (_) => unawaited(_present()),
        onWebResourceError: (error) {
          if (mounted && error.isForMainFrame == true) setState(() => _failed = true);
        },
      ));
    unawaited(_launch());
  }

  Future<void> _microphone(WebViewPermissionRequest request) async {
    if (request.types.length != 1 || !request.types.contains(WebViewPermissionResourceType.microphone)) {
      await request.deny();
      return;
    }
    final recorder = AudioRecorder();
    try {
      if (await recorder.hasPermission()) {
        await request.grant();
      } else {
        await request.deny();
      }
    } finally {
      await recorder.dispose();
    }
  }

  Future<void> _launch() async {
    final platform = _web.platform;
    if (platform is AndroidWebViewController) await platform.setMediaPlaybackRequiresUserGesture(false);
    await _web.loadRequest(widget.address);
  }

  Future<void> _present() async {
    if (_installed) return;
    const path = 'assets/android_design';
    final assets = await Future.wait([
      rootBundle.loadString('$path/call.html'),
      rootBundle.loadString('$path/runtime.css'),
      rootBundle.loadString('$path/voice_runtime.js'),
    ]);
    final image = await rootBundle.load('$path/illustration-1.png');
    final png = 'data:image/png;base64,${base64Encode(image.buffer.asUint8List(image.offsetInBytes, image.lengthInBytes))}';
    if (!mounted) return;
    final art = assets[0].replaceAll('illustration-1.png', png);
    final font = await rootBundle.load('$path/inter.woff2');
    final inter = 'data:font/woff2;base64,${base64Encode(font.buffer.asUint8List(font.offsetInBytes, font.lengthInBytes))}';
    final args = [art, assets[1].replaceAll('__PA_INTER__', inter), widget.agent].map(jsonEncode).join(',');
    await _web.runJavaScript('${assets[2]}($args);');
    _installed = true;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFFE9E6FF),
    body: SafeArea(child: Stack(fit: StackFit.expand, children: [
      WebViewWidget(controller: _web),
      if (_failed)
        ColoredBox(
          color: const Color(0xFFF6F6FA),
          child: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('暂时无法打开语音通话'),
            FilledButton(onPressed: widget.onEnd, child: const Text('返回')),
          ])),
        ),
    ])),
  );
}
