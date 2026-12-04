import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:streamtv/services/openplayer_native_resolver.dart';
import 'package:streamtv/services/local_hls_proxy.dart';
import 'package:streamtv/services/extraction_engine.dart';
import 'package:streamtv/services/subtitles/hourtv_subtitle_track.dart';

class _Capture implements OpenPlayerMediaCapture {
  final result = Completer<OpenPlayerCapturedMedia>();
  bool closed = false;
  @override
  Future<OpenPlayerCapturedMedia> capture(Uri embed) => result.future;
  @override
  Future<void> close() async {
    closed = true;
  }
}

void main() {
  const embed = 'https://openplayer.sbs/e/movie/80321';
  test(
    'native MP4 retains provider headers and caption tracks; browser closes first',
    () async {
      final capture = _Capture();
      final resolver = OpenPlayerNativeResolver(capture: capture);
      const track = HourTvSubtitleTrack(
        id: 'es',
        label: 'Español',
        languageCode: 'es',
        url: 'https://cdn.test/es.vtt',
      );
      capture.result.complete(
        OpenPlayerCapturedMedia(
          Uri.parse('https://cdn.test/movie.mp4'),
          'mp4',
          {'Referer': 'https://openplayer.sbs/'},
          subtitles: [track],
        ),
      );
      final source = await resolver.resolve(embed);
      expect(capture.closed, isTrue);
      expect(source.url, 'https://cdn.test/movie.mp4');
      expect(source.headers['Referer'], 'https://openplayer.sbs/');
      expect(source.subtitleTracks.single, track);
      await source.release!();
    },
  );
  test(
    'HLS session is exposed only on loopback and preserves upstream policy',
    () async {
      final capture = _Capture();
      final client = MockClient((request) async {
        expect(request.headers['referer'], 'https://openplayer.sbs/');
        return http.Response(
          '#EXTM3U\n#EXTINF:10,\nsegment.ts\n#EXT-X-ENDLIST\n',
          200,
        );
      });
      final resolver = OpenPlayerNativeResolver(
        capture: capture,
        createProxy: () => LocalHlsProxy(client: client),
      );
      capture.result.complete(
        OpenPlayerCapturedMedia(
          Uri.parse('https://cdn.test/master.m3u8?session=private'),
          'hls',
          {'Referer': 'https://openplayer.sbs/'},
        ),
      );
      final source = await resolver.resolve(embed);
      final url = Uri.parse(source.url);
      expect(url.host, InternetAddress.loopbackIPv4.address);
      expect(source.url, isNot(contains('private')));
      final local = HttpClient();
      final response = await (await local.getUrl(url)).close();
      expect(response.statusCode, 200);
      await response.drain<void>();
      local.close(force: true);
      await source.release!();
    },
  );
  test('cancellation disposes capture and ignores late media', () async {
    final capture = _Capture();
    final resolver = OpenPlayerNativeResolver(capture: capture);
    final request = ExtractionRequest();
    final result = resolver.resolve(embed, request: request);
    final assertion = expectLater(result, throwsStateError);
    request.cancel();
    await assertion;
    expect(capture.closed, isTrue);
    capture.result.complete(
      OpenPlayerCapturedMedia(
        Uri.parse('https://cdn.test/movie.mp4'),
        'mp4',
        {},
      ),
    );
    await Future<void>.delayed(Duration.zero);
  });
  test('insecure media and unrelated provider pages are rejected', () async {
    final capture = _Capture();
    final resolver = OpenPlayerNativeResolver(capture: capture);
    await expectLater(
      resolver.resolve('https://evil.test/e/movie/1'),
      throwsA(isA<UnsupportedExtractionException>()),
    );
    capture.result.complete(
      OpenPlayerCapturedMedia(
        Uri.parse('http://cdn.test/movie.mp4'),
        'mp4',
        {},
      ),
    );
    await expectLater(resolver.resolve(embed), throwsFormatException);
    expect(capture.closed, isTrue);
  });
}
