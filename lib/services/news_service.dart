import 'dart:convert';
import 'package:http/http.dart' as http;
import '../models/news_article.dart';

/// Fetches health news from free, key-less public RSS feeds.
///
/// This avoids paid/limited services (e.g. NewsAPI's free tier returns HTTP
/// 401 without a key and 426 off localhost). RSS feeds need no API key and
/// have no rate limits. Note: on Flutter Web these cross-origin requests may
/// be blocked by CORS — this path is intended for mobile/desktop builds.
class NewsService {
  static const List<_Feed> _feeds = [
    _Feed('Medical Xpress', 'https://medicalxpress.com/rss-feed/'),
    _Feed('ScienceDaily', 'https://www.sciencedaily.com/rss/health_medicine.xml'),
  ];

  Future<List<NewsArticle>> fetchHealthNews({int pageSize = 10}) async {
    // Each feed fails independently; a dead feed just contributes nothing.
    final results = await Future.wait(_feeds.map(_fetchFeed));
    final articles = results.expand((list) => list).toList();

    if (articles.isEmpty) {
      throw Exception('No health news available right now.');
    }

    articles.sort((a, b) => b.publishedAt.compareTo(a.publishedAt));
    return articles.take(pageSize).toList();
  }

  Future<List<NewsArticle>> _fetchFeed(_Feed feed) async {
    try {
      final response = await http.get(
        Uri.parse(feed.url),
        headers: const {'User-Agent': 'Mozilla/5.0 (health news reader)'},
      ).timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) return const [];
      final body = utf8.decode(response.bodyBytes, allowMalformed: true);
      return _parseRss(body, feed.name);
    } catch (_) {
      return const [];
    }
  }

  List<NewsArticle> _parseRss(String body, String sourceName) {
    final items = RegExp(r'<item[\s\S]*?</item>', caseSensitive: false)
        .allMatches(body)
        .map((m) => m.group(0)!);

    final articles = <NewsArticle>[];
    for (final item in items) {
      final title = _clean(_rawTag(item, 'title'));
      final link = _clean(_rawTag(item, 'link'));
      if (title.isEmpty || link.isEmpty) continue;

      articles.add(NewsArticle(
        title: title,
        description: _clean(_rawTag(item, 'description')),
        imageUrl: _extractImage(item),
        sourceName: sourceName,
        publishedAt: _parseDate(_rawTag(item, 'pubDate')),
        url: link,
      ));
    }
    return articles;
  }

  /// Returns the inner content of the first `<name>...</name>`, unwrapping
  /// CDATA sections. Still HTML-encoded — run through [_clean] before display.
  String _rawTag(String item, String name) {
    final match = RegExp('<$name[^>]*>([\\s\\S]*?)</$name>', caseSensitive: false)
        .firstMatch(item);
    if (match == null) return '';
    var value = match.group(1) ?? '';
    final cdata = RegExp(r'<!\[CDATA\[([\s\S]*?)\]\]>').firstMatch(value);
    if (cdata != null) value = cdata.group(1) ?? '';
    return value.trim();
  }

  String _extractImage(String item) {
    for (final tag in const ['media:content', 'media:thumbnail', 'enclosure']) {
      final m = RegExp('<$tag[^>]*url="([^"]+)"', caseSensitive: false)
          .firstMatch(item);
      if (m != null) return _upgradeImage(m.group(1) ?? '');
    }
    final img = RegExp('<img[^>]*src="([^"]+)"', caseSensitive: false)
        .firstMatch(item);
    return _upgradeImage(img?.group(1) ?? '');
  }

  /// Medical Xpress exposes 90x90 thumbnails under `/tmb/`; the `/800/` path
  /// serves the full-size image, which looks crisp in the carousel card.
  String _upgradeImage(String url) =>
      url.replaceFirst('/csz/news/tmb/', '/csz/news/800/');

  String _clean(String input) {
    if (input.isEmpty) return '';
    final text = _decodeEntities(input.replaceAll(RegExp(r'<[^>]+>'), ' '));
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  String _decodeEntities(String input) {
    var text = input
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&amp;', '&');
    text = text.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
      final code = int.tryParse(m.group(1)!, radix: 16);
      return code == null ? m.group(0)! : String.fromCharCode(code);
    });
    text = text.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
      final code = int.tryParse(m.group(1)!);
      return code == null ? m.group(0)! : String.fromCharCode(code);
    });
    return text;
  }

  /// Parses an RFC-822 date (e.g. `Mon, 06 Jul 2026 13:40:01 EDT`) to local time.
  DateTime _parseDate(String raw) {
    final value = _clean(raw);
    final match = RegExp(
      r'(\d{1,2})\s+(\w{3})\s+(\d{4})\s+(\d{1,2}):(\d{2})(?::(\d{2}))?\s*([+\-]\d{4}|[A-Za-z]{1,5})?',
    ).firstMatch(value);
    if (match == null) return DateTime.now();

    const months = {
      'Jan': 1, 'Feb': 2, 'Mar': 3, 'Apr': 4, 'May': 5, 'Jun': 6,
      'Jul': 7, 'Aug': 8, 'Sep': 9, 'Oct': 10, 'Nov': 11, 'Dec': 12,
    };
    final month = months[match.group(2)];
    if (month == null) return DateTime.now();

    final utc = DateTime.utc(
      int.parse(match.group(3)!),
      month,
      int.parse(match.group(1)!),
      int.parse(match.group(4)!),
      int.parse(match.group(5)!),
      int.parse(match.group(6) ?? '0'),
    ).subtract(Duration(minutes: _tzOffsetMinutes(match.group(7))));

    return utc.toLocal();
  }

  int _tzOffsetMinutes(String? tz) {
    if (tz == null || tz.isEmpty) return 0;
    if (RegExp(r'^[+\-]\d{4}$').hasMatch(tz)) {
      final sign = tz[0] == '-' ? -1 : 1;
      return sign *
          (int.parse(tz.substring(1, 3)) * 60 + int.parse(tz.substring(3, 5)));
    }
    const named = {
      'UT': 0, 'UTC': 0, 'GMT': 0, 'Z': 0,
      'EST': -300, 'EDT': -240, 'CST': -360, 'CDT': -300,
      'MST': -420, 'MDT': -360, 'PST': -480, 'PDT': -420,
    };
    return named[tz.toUpperCase()] ?? 0;
  }
}

class _Feed {
  final String name;
  final String url;
  const _Feed(this.name, this.url);
}
