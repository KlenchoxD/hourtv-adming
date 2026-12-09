import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:video_player/video_player.dart';

import 'embed_resolver.dart';
import 'extraction_engine.dart';
import 'local_hls_proxy.dart';

/// Generic headless WebView that loads an embed URL and intercepts the first
/// .m3u8 or .mp4 network request the page's JS player makes. Works for hosts
/// like vimeos.net where static HTML parsing fails because the player is
/// entirely JavaScript-rendered.
class WebViewMediaCapture {
  HeadlessInAppWebView? _view;
  LocalHlsProxy? _proxy;
  Completer<void> _cancelled = Completer<void>();
  bool _closed = false;
  Future<void>? _closing;

  static const _skipHosts = {
    'openplayer.sbs',
    'webflux.vip',
    'byseraguci.com',
  };

  static bool supports(Uri uri) =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      uri.scheme == 'https' &&
      uri.host.isNotEmpty &&
      !_skipHosts.contains(uri.host);

  Future<ResolvedStream> resolve(
    String url, {
    ExtractionRequest? request,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (_closed || request?.isCancelled == true) {
      throw StateError('Capture cancelled');
    }
    request?.addCancellationHandler(close);
    try {
      try {
        return await _capture(url).timeout(timeout);
      } on TimeoutException {
        await _resetCaptureAttempt();
        return await _capture(url).timeout(const Duration(seconds: 30));
      }
    } catch (_) {
      await close();
      rethrow;
    } finally {
      request?.removeCancellationHandler(close);
    }
  }

  Future<ResolvedStream> _capture(String url) async {
    final cancelled = _cancelled;
    PlatformInAppWebViewController.debugLoggingSettings.enabled = false;
    final embedUri = Uri.parse(url);
    final agent = await InAppWebViewController.getDefaultUserAgent();
    if (_closed || cancelled.isCompleted) {
      throw StateError('Capture cancelled');
    }

    final found = Completer<_CapturedUrl>();

    String? detectFormat(String u) {
      final lower = u.toLowerCase();
      final uri = Uri.tryParse(lower);
      final path = uri?.path ?? lower;
      final query = uri?.query ?? '';
      if (path.contains('.m3u8') || query.contains('m3u8') ||
          lower.contains('master.m3u8') || lower.contains('index.m3u8') ||
          lower.contains('/hls/') && (path.endsWith('.m3u8') || path.contains('.ts'))) {
        return 'hls';
      }
      if (path.contains('.mp4') || query.contains('.mp4')) return 'mp4';
      return null;
    }

    final view = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(
        url: WebUri(url),
        headers: {
          'User-Agent': agent,
          'Referer': '${embedUri.origin}/',
        },
      ),
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        domStorageEnabled: true,
        mediaPlaybackRequiresUserGesture: false,
        allowsInlineMediaPlayback: true,
        supportMultipleWindows: false,
        javaScriptCanOpenWindowsAutomatically: false,
        useShouldInterceptRequest: true,
        useShouldOverrideUrlLoading: true,
        allowFileAccess: false,
        allowContentAccess: false,
      ),
      shouldInterceptRequest: (_, req) async {
        final reqUrl = req.url.toString();
        final fmt = detectFormat(reqUrl);
        if (fmt != null && !found.isCompleted && !_closed) {
          final mediaUri = Uri.tryParse(reqUrl);
          if (mediaUri != null &&
              mediaUri.scheme == 'https' &&
              mediaUri.host.isNotEmpty &&
              mediaUri.userInfo.isEmpty) {
            found.complete(_CapturedUrl(mediaUri, fmt));
          }
        }
        return null;
      },
      onLoadResource: (_, resource) {
        final resUrl = resource.url?.toString();
        if (resUrl == null || found.isCompleted || _closed) return;
        final fmt = detectFormat(resUrl);
        if (fmt != null) {
          final mediaUri = Uri.tryParse(resUrl);
          if (mediaUri != null &&
              mediaUri.scheme == 'https' &&
              mediaUri.host.isNotEmpty &&
              mediaUri.userInfo.isEmpty) {
            found.complete(_CapturedUrl(mediaUri, fmt));
          }
        }
      },
      shouldOverrideUrlLoading: (_, action) async {
        final uri = action.request.url;
        if (uri == null || !['https', 'http', 'about'].contains(uri.scheme)) {
          return NavigationActionPolicy.CANCEL;
        }
        return NavigationActionPolicy.ALLOW;
      },
      onCreateWindow: (_, _) async => false,
      onReceivedError: (_, request, _) {
        if (!_closed && !found.isCompleted && request.isForMainFrame == true) {
          found.completeError(StateError('Embed page unavailable'));
        }
      },
    );
    _view = view;
    await view.run();
    if (_closed || cancelled.isCompleted) {
      await view.dispose();
      throw StateError('Capture cancelled');
    }

    final captured = await Future.any([
      found.future,
      cancelled.future.then((_) => throw StateError('Capture cancelled')),
    ]);

    // Grab session cookies BEFORE disposing the WebView.
    String? cookieHeader;
    if (captured.format == 'hls') {
      final cookies = await CookieManager.instance().getCookies(
        url: WebUri(captured.uri.toString()),
      );
      if (_closed || cancelled.isCompleted) {
        throw StateError('Capture cancelled');
      }
      if (cookies.isNotEmpty) {
        cookieHeader =
            cookies.map((c) => '${c.name}=${c.value}').join('; ');
      }
    }

    // Stop loading once we have the media URL.
    try {
      await view.webViewController?.stopLoading();
    } catch (_) {}
    await view.dispose();
    _view = null;
    if (_closed || cancelled.isCompleted) {
      throw StateError('Capture cancelled');
    }

    final headers = {
      'User-Agent': agent,
      'Referer': '${embedUri.origin}/',
      'Origin': embedUri.origin,
    };

    if (captured.format == 'hls') {
      if (cookieHeader != null) headers['Cookie'] = cookieHeader;

      // Try proxy first; if upstream rejects, fall back to direct URL
      // (ExoPlayer handles HLS headers natively).
      try {
        final proxy = LocalHlsProxy(
          onDiagnostic: (msg) => debugPrint('[WEBVIEW_CAPTURE] $msg'),
          cookiesFor: (target) async {
            final c = await CookieManager.instance().getCookies(
              url: WebUri(target.toString()),
            );
            return c.isEmpty
                ? null
                : c.map((x) => '${x.name}=${x.value}').join('; ');
          },
        );
        _proxy = proxy;
        final local = await proxy.start(captured.uri, headers: headers);
        if (_closed || cancelled.isCompleted) {
          throw StateError('Capture cancelled');
        }
        return ResolvedStream(
          local.toString(),
          const {},
          formatHint: VideoFormat.hls,
          release: close,
        );
      } on HlsUpstreamException {
        debugPrint('[WEBVIEW_CAPTURE] proxy_rejected, using direct URL');
        _proxy = null;
      }
      if (_closed || cancelled.isCompleted) {
        throw StateError('Capture cancelled');
      }
      // Direct URL with headers — works on ExoPlayer (Android).
      return ResolvedStream(
        captured.uri.toString(),
        headers,
        formatHint: VideoFormat.hls,
        release: close,
      );
    }

    return ResolvedStream(
      captured.uri.toString(),
      headers,
      release: close,
    );
  }

  Future<void> close() => _closing ??= _dispose();

  Future<void> _resetCaptureAttempt() async {
    final cancelled = _cancelled;
    if (!cancelled.isCompleted) cancelled.complete();
    try {
      await _view?.webViewController?.stopLoading();
    } catch (_) {}
    try {
      await _view?.dispose();
    } catch (_) {}
    _view = null;
    await _proxy?.close();
    _proxy = null;
    _cancelled = Completer<void>();
  }

  Future<void> _dispose() async {
    _closed = true;
    if (!_cancelled.isCompleted) _cancelled.complete();
    try {
      await _view?.webViewController?.stopLoading();
    } catch (_) {}
    try {
      await _view?.dispose();
    } catch (_) {}
    _view = null;
    await _proxy?.close();
  }
}

class _CapturedUrl {
  const _CapturedUrl(this.uri, this.format);
  final Uri uri;
  final String format;
}
