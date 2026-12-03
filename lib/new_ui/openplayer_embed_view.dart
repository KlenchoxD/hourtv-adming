import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import '../services/openplayer_service.dart';

/// Uses the provider's official iframe, including its own playback policies.
class OpenPlayerEmbedView extends StatelessWidget {
  const OpenPlayerEmbedView({
    super.key,
    required this.url,
    required this.title,
    required this.onServers,
  });
  final String url, title;
  final VoidCallback onServers;
  static String document(String url) {
    if (!OpenPlayerService.isEmbed(url)) {
      throw const FormatException('Embed OpenPlayer no válido');
    }
    final safe = const HtmlEscape(HtmlEscapeMode.attribute).convert(url);
    return '<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"><style>html,body,iframe{margin:0;width:100%;height:100%;border:0;background:black;overflow:hidden}</style></head><body><iframe src="$safe" allow="autoplay; fullscreen; picture-in-picture" allowfullscreen></iframe></body></html>';
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    appBar: AppBar(
      backgroundColor: Colors.black,
      title: Text(title),
      actions: [
        TextButton(onPressed: onServers, child: const Text('Servidores')),
      ],
    ),
    body: InAppWebView(
      initialData: InAppWebViewInitialData(
        data: document(url),
        baseUrl: WebUri('https://hourtv-adming.vercel.app/'),
      ),
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        allowsInlineMediaPlayback: true,
        mediaPlaybackRequiresUserGesture: true,
        supportMultipleWindows: false,
        javaScriptCanOpenWindowsAutomatically: false,
        useShouldOverrideUrlLoading: true,
      ),
      shouldOverrideUrlLoading: (controller, action) async {
        final target = action.request.url;
        if (action.isForMainFrame &&
            target != null &&
            target.toString() != 'about:blank' &&
            target.host != 'hourtv-adming.vercel.app') {
          return NavigationActionPolicy.CANCEL;
        }
        if (target != null && !['https', 'about'].contains(target.scheme)) {
          return NavigationActionPolicy.CANCEL;
        }
        return NavigationActionPolicy.ALLOW;
      },
      onCreateWindow: (controller, action) async => false,
    ),
  );
}
