// Links in her messages: found in plain text and Markdown alike, opened in the
// system browser, mail or phone app.

import 'dart:async';

import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'app.dart';
import 'widgets/common.dart';

const _urlChars = r'''[A-Za-z0-9\-._~:/?#@!$&*+,;=%()']''';
const _urlEnd = r'[A-Za-z0-9/=&#_~%+\-]';

/// ASCII only: "https://a.example/x。" and "https://a.example/x，然后" end
/// before the Chinese text. The last character is never punctuation, except a
/// ")" that closes a "(" in the address, as in "/wiki/Function_(mathematics)".
const bareUrlPattern = 'https?://(?:$_urlChars*\\([A-Za-z0-9_~%+,.\\-]+\\)(?!$_urlChars*$_urlEnd)|$_urlChars*$_urlEnd)';

final _bareUrl = RegExp(bareUrlPattern);

bool hasBareUrl(String text) => _bareUrl.hasMatch(text);

/// Replaces the stock autolink rule, which runs on into Chinese punctuation.
class BareUrlSyntax extends md.InlineSyntax {
  BareUrlSyntax() : super(bareUrlPattern, startCharacter: 0x68 /* h */);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final url = match[0]!;
    parser.addNode(md.Element.text('a', url)..attributes['href'] = url);
    return true;
  }
}

/// Only "~~" strikes text out. GitHub's rule also takes a single "~", which
/// would cross out everything between "3~5 天" and "2~3 次", or two "~/" paths.
class LiteralTildeSyntax extends md.InlineSyntax {
  LiteralTildeSyntax() : super('(?<!~)~(?!~)', startCharacter: 0x7e /* ~ */);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(md.Text('~'));
    return true;
  }
}

const _schemes = {'http', 'https', 'mailto', 'tel'};

/// Message text can quote mail and web pages, so only plain web, mail and
/// phone links leave the app.
Uri? openableLink(String? href) {
  final uri = Uri.tryParse(href?.trim() ?? '');
  if (uri == null || !_schemes.contains(uri.scheme)) return null;
  if (uri.scheme.startsWith('http') && uri.host.isEmpty) return null;
  return uri;
}

/// An address that only works on the host itself, never from the phone.
bool isHostOnlyLink(Uri uri) =>
    uri.scheme.startsWith('http') && const {'localhost', '127.0.0.1', '[::1]', '::1'}.contains(uri.host);

Future<void> openLink(BuildContext context, String? href) async {
  final messenger = ScaffoldMessenger.of(context);
  final uri = openableLink(href);
  if (uri != null && isHostOnlyLink(uri)) {
    // Her hand-over link shows the host's browser, which the app has its own page for.
    if (uri.path.endsWith('/vnc.html')) return PaScope.openBrowserTakeover(context);
    return showHint(messenger, '这个地址只能在主机上打开');
  }
  var opened = false;
  if (uri != null) {
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } on Exception {
      opened = false;
    }
  }
  if (!opened) showHint(messenger, '这个链接打不开');
}
