import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_mobile/net/host_api.dart';
import 'package:pa_mobile/net/noise_ik.dart';
import 'package:pa_mobile/net/remote_transport.dart';
import 'package:pa_mobile/protocol/frames.dart';
import 'package:pa_mobile/protocol/pair_uri.dart';
import 'package:pa_mobile/state/credentials.dart';

void main() {
  group('pa-remote QR URI parsing', () {
    test('parses pa-remote://pair with LAN + Relay + pinned pubkey/cert', () {
      const raw =
          'pa-remote://pair?v=1&code=ABCD2345&pk=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&fp=0123456789abcdef&room=deadbeef&lan=https%3A%2F%2F192.168.1.20%3A8790&relay=https%3A%2F%2Frelay.example.com&rtok=tok1';
      final target = PairTarget.parse(raw)!;
      expect(target.isRemote, isTrue);
      expect(target.code, 'ABCD2345');
      expect(target.baseUrl.toString(), 'https://192.168.1.20:8790');
      final remote = target.remote!;
      expect(remote.publicKey, 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
      expect(remote.certFingerprint, '0123456789abcdef');
      expect(remote.roomId, 'deadbeef');
      expect(remote.lanUrl.toString(), 'https://192.168.1.20:8790');
      expect(remote.relayUrl.toString(), 'https://relay.example.com');
      expect(remote.relayToken, 'tok1');

      final roundTrip = RemoteEndpoint.decode(remote.encode())!;
      expect(roundTrip.publicKey, remote.publicKey);
      expect(roundTrip.certFingerprint, remote.certFingerprint);
      expect(roundTrip.relayUrl, remote.relayUrl);
    });

    test('rejects malformed pa-remote://pair missing pk or transport candidates', () {
      expect(PairTarget.parse('pa-remote://pair?code=ABCD2345&lan=https://192.168.1.2:8790'), isNull);
      expect(PairTarget.parse('pa-remote://pair?code=ABCD2345&pk=AAAA'), isNull);
    });
  });

  group('Dart <-> Go pa-remote-sidecar live Noise IK E2EE pairing', () {
    test('pairs via pinned-TLS Noise IK and exchanges /pa-app/ws frames with real Go sidecar', () async {
      final sidecarBin = File('../pa-remote/bin/pa-remote-sidecar');
      if (!sidecarBin.existsSync()) {
        markTestSkipped('Go sidecar binary not built at ${sidecarBin.path}');
        return;
      }

      // 1. Start a local fake DSH host implementing /pa-app/pair and /pa-app/ws.
      final dsh = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => dsh.close(force: true));
      dsh.listen((HttpRequest req) async {
        if (req.uri.path == '/pa-app/pair' && req.method == 'POST') {
          final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>;
          if (body['code'] != 'PAIR9999') {
            req.response
              ..statusCode = 404
              ..write('{"error":"not-found"}');
            await req.response.close();
            return;
          }
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'token': 'dev-token-e2ee-ok',
              'agent': {'name': '猫猫', 'avatarUrl': '/pa-app/avatar?v=1'},
            }));
          await req.response.close();
          return;
        }
        if (req.uri.path == '/pa-app/ws' && WebSocketTransformer.isUpgradeRequest(req)) {
          final ws = await WebSocketTransformer.upgrade(req);
          ws.listen((raw) {
            final frame = Frame.decode(raw as String);
            if (frame is HelloFrame && frame.token == 'dev-token-e2ee-ok') {
              ws.add(jsonEncode({
                't': 'welcome',
                'v': 1,
                'agent': {'name': '猫猫', 'avatarUrl': '/pa-app/avatar?v=1'},
                'seq': 7,
              }));
            }
          });
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      // 2. Spawn the real Go pa-remote-sidecar binary (pinned TLS on 127.0.0.1:0).
      final stateDir = await Directory.systemTemp.createTemp('pa_remote_dart_e2e_');
      addTearDown(() => stateDir.delete(recursive: true));

      final proc = await Process.start(sidecarBin.path, [
        '--state-dir', stateDir.path,
        '--dsh-upstream', 'http://127.0.0.1:${dsh.port}',
        '--lan-listen', '127.0.0.1:0',
      ]);
      addTearDown(() {
        proc.kill();
      });

      final readyLine = await proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 10));
      final ready = jsonDecode(readyLine) as Map<String, dynamic>;
      expect(ready['ready'], isTrue);
      final status = (ready['status'] as Map).cast<String, dynamic>();
      final lanPort = (status['lanPort'] as num).toInt();

      final endpoint = RemoteEndpoint(
        publicKey: status['publicKey'] as String,
        certFingerprint: status['certFingerprint'] as String,
        roomId: status['roomId'] as String,
        lanUrl: Uri.parse('https://127.0.0.1:$lanPort'),
      );

      // 3. Pair using HostApi.pairRemote with persistent X25519 static keypair
      //    (binds client public key to deviceId on host during QR pairing).
      final api = HostApi();
      final creds = MemoryCredentialStore();
      final clientKP = await creds.clientNoiseKeypair();
      const device = DeviceInfo(id: 'dart-phone-1', name: 'Test Android', platform: 'android');
      final pairRes = await api.pairRemote(endpoint, 'PAIR9999', device, clientKeypair: clientKP);
      expect(pairRes.token, 'dev-token-e2ee-ok');
      expect(pairRes.agent.name, '猫猫');

      // 4. Open tunneled /pa-app/ws over Noise IK using the SAME pinned keypair!
      final tunnel = await RemoteTunnel.connect(
        endpoint: endpoint,
        deviceId: device.id,
        clientKeypair: clientKP,
      );
      addTearDown(() => tunnel.close());
      expect(tunnel.transportPath, 'lan');

      // 5. Fetch ICE servers over the encrypted Noise tunnel (Lock #3).
      final iceServers = await tunnel.fetchIceServers();
      expect(iceServers, isNotEmpty);
      expect(iceServers.first.urls.first, contains('stun:'));

      // 6. Verify an imposter using a different X25519 static key is rejected!
      final imposterTunnel = await RemoteTunnel.connect(
        endpoint: endpoint,
        deviceId: device.id,
        clientKeypair: generateX25519Keypair(),
      );
      addTearDown(() => imposterTunnel.close());
      await expectLater(imposterTunnel.fetchIceServers(), throwsA(isA<Object>()));

      final ws = await tunnel.openWebSocket('/pa-app/ws');
      addTearDown(() => ws.close());
      ws.send(HelloFrame(token: pairRes.token, device: device, lastSeq: 0).encode());
      final replyRaw = await ws.messages.first.timeout(const Duration(seconds: 5));
      final welcome = Frame.decode(replyRaw) as WelcomeFrame;
      expect(welcome.agent.name, '猫猫');
      expect(welcome.hostSeq, 7);
    });
  });
}
