import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:video_player/video_player.dart';

import 'embed_resolver.dart';
import 'extraction_engine.dart';
import 'local_hls_proxy.dart';
import 'openplayer_service.dart';
import 'subtitles/hourtv_subtitle_track.dart';
import 'webflux_manifest_capture.dart' show observeWebfluxCaptureStartup;

class OpenPlayerCapturedMedia {
  const OpenPlayerCapturedMedia(
    this.uri,
    this.format,
    this.headers, {
    this.subtitles = const [],
    this.cookiesFor,
  });
  final Uri uri;
  final String format;
  final Map<String, String> headers;
  final List<HourTvSubtitleTrack> subtitles;
  final Future<String?> Function(Uri)? cookiesFor;
}

abstract interface class OpenPlayerMediaCapture {
  Future<OpenPlayerCapturedMedia> capture(Uri embed);
  Future<void> close();
}

/// Resolves only media requested by the provider's normal public player.
/// The browser is never mounted in HourTV. Its session ends before decoding.
class OpenPlayerNativeResolver {
  OpenPlayerNativeResolver({
    OpenPlayerMediaCapture? capture,
    LocalHlsProxy Function()? createProxy,
  }) : _capture = capture ?? _HeadlessOpenPlayerCapture(),
       _createProxy =
           createProxy ??
           (() => LocalHlsProxy(
             onDiagnostic: (message) => debugPrint('[OPENPLAYER] $message'),
           ));
  final OpenPlayerMediaCapture _capture;
  final LocalHlsProxy Function() _createProxy;
  LocalHlsProxy? _proxy;
  bool _closed = false;
  final _cancelled = Completer<void>();
  Future<void>? _closing;

  Future<ResolvedStream> resolve(
    String url, {
    ExtractionRequest? request,
    Duration timeout = const Duration(seconds: 28),
  }) async {
    if (!OpenPlayerService.isEmbed(url)) {
      throw const UnsupportedExtractionException();
    }
    if (_closed || request?.isCancelled == true) {
      throw StateError('Resolution cancelled');
    }
    request?.addCancellationHandler(close);
    final work = Future<ResolvedStream>.sync(() async {
      final media = await _capture.capture(Uri.parse(url));
      await _capture.close();
      if (_closed) throw StateError('Resolution cancelled');
      if (media.uri.scheme != 'https' ||
          media.uri.host.isEmpty ||
          media.uri.userInfo.isNotEmpty) {
        throw const FormatException('Invalid media source');
      }
      if (media.format == 'hls') {
        final proxy = _createProxy();
        _proxy = proxy;
        final local = await proxy.start(
          media.uri,
          headers: media.headers,
          cookiesFor: media.cookiesFor,
        );
        if (_closed) throw StateError('Resolution cancelled');
        return ResolvedStream(
          local.toString(),
          const {},
          formatHint: VideoFormat.hls,
          subtitleTracks: media.subtitles,
          release: close,
        );
      }
      if (media.format != 'mp4') {
        throw const FormatException('Unsupported media source');
      }
      return ResolvedStream(
        media.uri.toString(),
        media.headers,
        subtitleTracks: media.subtitles,
        release: close,
      );
    });
    try {
      return await Future.any<ResolvedStream>([
        work,
        _cancelled.future.then((_) => throw StateError('Resolution cancelled')),
      ]).timeout(timeout);
    } catch (_) {
      await close();
      rethrow;
    } finally {
      request?.removeCancellationHandler(close);
    }
  }

  Future<void> close() => _closing ??= _dispose();
  Future<void> _dispose() async {
    _closed = true;
    if (!_cancelled.isCompleted) _cancelled.complete();
    try {
      await _capture.close();
    } finally {
      await _proxy?.close();
    }
  }
}

class _HeadlessOpenPlayerCapture implements OpenPlayerMediaCapture {
  HeadlessInAppWebView? _view;
  final _cancelled = Completer<void>();
  bool _closed = false;

  @override
  Future<OpenPlayerCapturedMedia> capture(Uri embed) async {
    PlatformInAppWebViewController.debugLoggingSettings.enabled = false;
    final script = await rootBundle.loadString('assets/openplayer_capture.js');
    final agent = await InAppWebViewController.getDefaultUserAgent();
    if (_closed) throw StateError('Capture closed');
    final found = Completer<OpenPlayerCapturedMedia>();
    final safe = const HtmlEscape(
      HtmlEscapeMode.attribute,
    ).convert(embed.toString());
    final view = HeadlessInAppWebView(
      initialData: InAppWebViewInitialData(
        data:
            '<!doctype html><iframe src="$safe" allow="autoplay;fullscreen"></iframe>',
        baseUrl: WebUri('https://hourtv-adming.vercel.app/'),
      ),
      initialUserScripts: UnmodifiableListView([
        UserScript(
          source: script,
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          forMainFrameOnly: false,
          allowedOriginRules: {'https://openplayer.sbs'},
        ),
      ]),
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        domStorageEnabled: true,
        mediaPlaybackRequiresUserGesture: false,
        allowsInlineMediaPlayback: true,
        supportMultipleWindows: false,
        javaScriptCanOpenWindowsAutomatically: false,
        useShouldOverrideUrlLoading: true,
        allowFileAccess: false,
        allowContentAccess: false,
      ),
      onWebViewCreated: (controller) {
        controller.addJavaScriptHandler(
          handlerName: 'hourtvOpenPlayerMedia',
          callback: (args) {
            if (_closed ||
                found.isCompleted ||
                args.isEmpty ||
                args.first is! Map) {
              return null;
            }
            final data = Map<String, dynamic>.from(args.first as Map);
            if (data['origin'] != 'https://openplayer.sbs') return null;
            final uri = Uri.tryParse(data['url']?.toString() ?? '');
            final format = data['format'];
            if (uri == null ||
                uri.scheme != 'https' ||
                uri.host.isEmpty ||
                uri.userInfo.isNotEmpty ||
                !['hls', 'mp4'].contains(format)) {
              return null;
            }
            final headers = {
              'User-Agent': agent,
              'Referer': '${embed.origin}/',
              'Origin': embed.origin,
            };
            final tracks = <HourTvSubtitleTrack>[];
            for (final raw
                in (data['subtitles'] is List
                    ? data['subtitles'] as List
                    : const [])) {
              if (raw is! Map) continue;
              final url = Uri.tryParse(raw['url']?.toString() ?? '');
              if (url == null ||
                  url.scheme != 'https' ||
                  url.userInfo.isNotEmpty) {
                continue;
              }
              tracks.add(
                HourTvSubtitleTrack(
                  id: 'openplayer-${tracks.length}',
                  label: raw['label']?.toString() ?? 'Subtítulo',
                  languageCode: raw['languageCode']?.toString() ?? 'und',
                  url: url.toString(),
                  isDefault: raw['isDefault'] == true,
                  requiredHeaders: headers,
                ),
              );
            }
            found.complete(
              OpenPlayerCapturedMedia(
                uri,
                format as String,
                headers,
                subtitles: tracks,
                cookiesFor: (target) async {
                  final cookies = await CookieManager.instance().getCookies(
                    url: WebUri(target.toString()),
                  );
                  return cookies.isEmpty
                      ? null
                      : cookies.map((c) => '${c.name}=${c.value}').join('; ');
                },
              ),
            );
            return null;
          },
        );
      },
      shouldOverrideUrlLoading: (_, action) async {
        final uri = action.request.url;
        if (uri == null ||
            !['https', 'about'].contains(uri.scheme) ||
            action.isForMainFrame &&
                uri.host != 'hourtv-adming.vercel.app' &&
                uri.toString() != 'about:blank') {
          return NavigationActionPolicy.CANCEL;
        }
        return NavigationActionPolicy.ALLOW;
      },
      onCreateWindow: (_, _) async => false,
      onReceivedError: (_, request, _) {
        if (!_closed && !found.isCompleted && request.isForMainFrame == true) {
          found.completeError(StateError('Provider page unavailable'));
        }
      },
    );
    _view = view;
    return observeWebfluxCaptureStartup(
      capture: Future.any([
        found.future,
        _cancelled.future.then((_) => throw StateError('Capture cancelled')),
      ]),
      startup: Future<void>.sync(view.run),
      onStartupComplete: () async {
        if (_closed) await view.dispose();
      },
    );
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (!_cancelled.isCompleted) _cancelled.complete();
    final view = _view;
    _view = null;
    try {
      await view?.webViewController?.stopLoading();
    } finally {
      await view?.dispose();
    }
  }
}
