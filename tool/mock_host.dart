// Mock pa-imgateway-app host for developing pa-mobile. Synthetic data only.
//
//   dart run tool/mock_host.dart                       # 127.0.0.1:8787, link for the emulator
//   dart run tool/mock_host.dart --port 9000 --public http://192.168.1.20:9000 --bind 0.0.0.0
//
// Type a command and Enter while it runs (prefix a number of seconds to delay,
// e.g. "10 4" sends a tier-4 notice in 10 s — handy for testing notifications
// with the app in the background):
//   r  reply              2  tier-2 notice      3  tier-3 notice with buttons
//   a  approval (tier 3)  4  tier-4 notice      b  briefing
//   l  long text (split into key, key#2, …)
//   t  typing on/off      s  status activity (the real host doesn't send one)
//   e  approval handled on the web   x  approval expired
//   w  approval answered by text elsewhere (no approval-state is sent)
//   o  replay the opening scenario   p  new pairing code
//   u  unpair all devices (4401)     q  quit

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'mock_host/mock_host.dart';

Future<void> main(List<String> args) async {
  String opt(String name, String fallback) {
    final i = args.indexOf('--$name');
    return i >= 0 && i + 1 < args.length ? args[i + 1] : fallback;
  }

  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln('options: --port 8787 --bind 127.0.0.1 --public http://10.0.2.2:8787 --name 猫猫 --code ABCD2345 --split-at 16000 --no-scenario');
    return;
  }

  final port = int.parse(opt('port', '8787'));
  final host = MockHost(MockHostOptions(
    port: port,
    bindAddress: opt('bind', '127.0.0.1'),
    // 10.0.2.2 is the host machine as seen from the Android emulator.
    publicBase: opt('public', 'http://10.0.2.2:$port'),
    agentName: opt('name', '猫猫'),
    fixedCode: args.contains('--code') ? opt('code', '') : null,
    autoScenario: !args.contains('--no-scenario'),
    splitAt: int.parse(opt('split-at', '16000')),
    log: (s) => stdout.writeln('[host] $s'),
  ));
  await host.start();

  void printCode() {
    final code = host.newPairCode();
    stdout.writeln('');
    stdout.writeln('  pairing code : $code   (valid 5 min, single use)');
    stdout.writeln('  base URL     : ${host.publicBase}');
    stdout.writeln('  pairing link : ${host.pairLink(code)}');
    stdout.writeln('');
  }

  stdout.writeln('mock host listening on ${opt('bind', '127.0.0.1')}:${host.port}');
  printCode();
  stdout.writeln('commands: r 2 3 a 4 b l t s e x w o p u q   (prefix seconds to delay, e.g. "10 4")');

  var typing = false;
  var statusIdx = -1;
  const statuses = ['在盯周五 15:12 那班的余票', '在看你的邮箱', null];

  void run(String cmd) {
    final devices = host.deviceIds;
    if (devices.isEmpty && !'pq'.contains(cmd)) {
      stdout.writeln('no paired device yet');
      return;
    }
    for (final d in devices) {
      switch (cmd) {
        case 'r':
          host.sendReply(d, '这是一条模拟回复。**粗体**、`代码` 和 [链接](https://example.com) 都能显示。');
        case '2':
          host.sendNotice(d, tier: 2);
        case '3':
          host.sendNotice(d, tier: 3);
        case '4':
          host.sendNotice(d, tier: 4);
        case 'a':
          host.sendApproval(d);
        case 'b':
          host.sendBriefing(d);
        case 'l':
          host.sendLong(d);
        case 't':
          typing = !typing;
          host.setTyping(d, typing);
        case 's':
          statusIdx = (statusIdx + 1) % statuses.length;
          host.setActivity(d, statuses[statusIdx]);
        case 'e':
          host.resolveElsewhere(d);
        case 'x':
          host.expire(d);
        case 'w':
          host.answeredByText(d);
        case 'o':
          unawaited(host.playOpening(d));
        case 'u':
          unawaited(host.unpair(d));
      }
    }
    if (cmd == 'p') printCode();
  }

  stdin.transform(utf8.decoder).transform(const LineSplitter()).listen((line) async {
    final parts = line.trim().split(RegExp(r'\s+'));
    if (parts.isEmpty || parts.first.isEmpty) return;
    if (parts.first == 'q') {
      await host.stop();
      exit(0);
    }
    final delay = parts.length > 1 ? int.tryParse(parts.first) : null;
    final cmd = delay != null ? parts[1] : parts.first;
    if (delay != null) {
      stdout.writeln('"$cmd" in ${delay}s');
      Timer(Duration(seconds: delay), () => run(cmd));
    } else {
      run(cmd);
    }
  });
}
