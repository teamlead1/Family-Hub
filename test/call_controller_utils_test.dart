import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'package:family_hub/core/config/env.dart';
import 'package:family_hub/features/calls/presentation/call_controller.dart';

void main() {
  group('Env.parseTurnUrls', () {
    test('parses single and comma/semicolon-separated TURN URLs', () {
      expect(Env.parseTurnUrls(''), isEmpty);
      expect(
        Env.parseTurnUrls('turn:relay.example.com:3478'),
        ['turn:relay.example.com:3478'],
      );
      expect(
        Env.parseTurnUrls(
          'turn:relay.example.com:3478, turn:relay.example.com:3478?transport=tcp;turns:relay.example.com:443?transport=tcp',
        ),
        [
          'turn:relay.example.com:3478',
          'turn:relay.example.com:3478?transport=tcp',
          'turns:relay.example.com:443?transport=tcp',
        ],
      );
    });
  });

  group('CallController WebRTC helpers', () {
    test('buildIceServers includes STUN defaults and multi-URL TURN entry', () {
      final servers = CallController.buildIceServers(
        turnUrls: const [
          'turn:relay.example.com:3478',
          'turns:relay.example.com:443?transport=tcp',
        ],
        turnUsername: 'user1',
        turnCredential: 'pass1',
      );

      expect(servers, hasLength(4));
      final turn = servers.last;
      expect(turn['urls'], [
        'turn:relay.example.com:3478',
        'turns:relay.example.com:443?transport=tcp',
      ]);
      expect(turn['username'], 'user1');
      expect(turn['credential'], 'pass1');
    });

    test('tuneOpusSdp updates existing Opus fmtp without duplicate keys', () {
      const sdp =
          'v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
          'a=rtpmap:111 opus/48000/2\r\n'
          'a=fmtp:111 minptime=10;useinbandfec=0\r\n';

      final tuned = CallController.tuneOpusSdp(sdp);
      expect(
        tuned,
        contains(
          'a=fmtp:111 minptime=10;useinbandfec=1;usedtx=0;stereo=0;maxaveragebitrate=48000\r\n',
        ),
      );
    });

    test('tuneOpusSdp inserts fmtp line when missing after opus rtpmap', () {
      const sdp =
          'v=0\nm=audio 9 UDP/TLS/RTP/SAVPF 111\n'
          'a=rtpmap:111 opus/48000/2\n'
          'a=sendrecv\n';

      final tuned = CallController.tuneOpusSdp(sdp);
      expect(
        tuned,
        contains(
          'a=rtpmap:111 opus/48000/2\n'
          'a=fmtp:111 useinbandfec=1;usedtx=0;stereo=0;maxaveragebitrate=48000\n',
        ),
      );
    });

    test('prioritizeVideoCodecs orders H264, VP9, VP8 ahead of RTX', () {
      final sorted = CallController.prioritizeVideoCodecs([
        RTCRtpCodecCapability(clockRate: 90000, mimeType: 'video/rtx'),
        RTCRtpCodecCapability(clockRate: 90000, mimeType: 'video/VP8'),
        RTCRtpCodecCapability(clockRate: 90000, mimeType: 'video/VP9'),
        RTCRtpCodecCapability(clockRate: 90000, mimeType: 'video/H264'),
      ]);

      expect(
        sorted.map((c) => c.mimeType).toList(),
        ['video/H264', 'video/VP9', 'video/VP8', 'video/rtx'],
      );
    });
  });
}
