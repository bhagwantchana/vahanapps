import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// Isolates a `WebViewWidget` from frequent ancestor rebuilds and recovers if
/// iOS WebKit (`WKWebView`) suspends or blanks its content after backgrounding.
class ResilientWebView extends StatefulWidget {
  const ResilientWebView({
    super.key,
    required this.controller,
    required this.url,
    this.isLoading = false,
    this.onBlankDetected,
    this.gestureRecognizers = const <Factory<OneSequenceGestureRecognizer>>{},
  });

  final WebViewController controller;
  final String url;
  final bool isLoading;
  final VoidCallback? onBlankDetected;
  final Set<Factory<OneSequenceGestureRecognizer>> gestureRecognizers;

  @override
  State<ResilientWebView> createState() => _ResilientWebViewState();
}

class _ResilientWebViewState extends State<ResilientWebView>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !mounted) return;
    Future<void>.delayed(const Duration(milliseconds: 350), () async {
      if (!mounted) return;
      try {
        final ok = await widget.controller.runJavaScriptReturningResult(
          '(function(){var b=document.body;return !!(b && b.children.length>0);})();',
        );
        final rendered = ok == true || ok.toString() == 'true';
        if (!rendered && mounted) {
          _recover();
        }
      } catch (_) {
        if (mounted) _recover();
      }
    });
  }

  void _recover() {
    if (widget.onBlankDetected != null) {
      widget.onBlankDetected!();
    } else if (widget.url.isNotEmpty) {
      final parsed = Uri.tryParse(widget.url);
      if (parsed != null) widget.controller.loadRequest(parsed);
    }
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: WebViewWidget(
              key: ValueKey<String>(widget.url),
              controller: widget.controller,
              gestureRecognizers: widget.gestureRecognizers,
            ),
          ),
          if (widget.isLoading)
            const Center(child: CircularProgressIndicator()),
        ],
      ),
    );
  }
}
