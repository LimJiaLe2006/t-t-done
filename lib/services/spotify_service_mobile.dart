import 'dart:convert';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:spotify_sdk/spotify_sdk.dart';
import '../config/constants.dart';
import '../models/music_track_model.dart';
import '../spotify/core/constants.dart';

class SpotifyService {
  String? _accessToken;
  bool _isPlaying = false;
  MusicTrack? _currentTrack;
  DateTime? _tokenExpiry;

  // Reuse the App Remote module's single source of truth for credentials so the
  // Profile "Connect Spotify" toggle authenticates the exact same way as the
  // full Spotify screen (native app-to-app auth via the installed Spotify app).
  static const String _clientId = SpotifyConfig.clientId;
  static final String _redirectUrl = SpotifyConfig.mobileRedirectUri;

  bool get isPlaying => _isPlaying;
  MusicTrack? get currentTrack => _currentTrack;

  Future<bool> authenticate() async {
    try {
      final token = await SpotifySdk.getAccessToken(
        clientId: _clientId,
        redirectUrl: _redirectUrl,
        scope: SpotifyConfig.mobileScopeString,
      );
      if (token.isEmpty) {
        debugPrint('Spotify auth: empty access token returned.');
        return false;
      }
      _accessToken = token;
      // Native SDK tokens last ~1 hour; refresh a little early.
      _tokenExpiry = DateTime.now().add(const Duration(minutes: 55));
      return true;
    } catch (e) {
      debugPrint('Spotify auth error: $e');
      return false;
    }
  }

  Future<bool> _ensureValidToken() async {
    final stillValid = _accessToken != null &&
        _tokenExpiry != null &&
        DateTime.now().isBefore(_tokenExpiry!);
    if (stillValid) return true;
    // The native SDK has no silent refresh token; re-request a token. When the
    // Spotify app already granted access this returns instantly without UI.
    return authenticate();
  }

  Future<Map<String, String>> _authHeaders() async {
    final valid = await _ensureValidToken();
    if (!valid) return {};
    return {'Authorization': 'Bearer $_accessToken'};
  }

  /// Directly calls Spotify's `GET /v1/me` with whatever token is currently
  /// held, to verify end-to-end that the connection actually works
  /// independent of any UI "connected" state. Never throws; the message
  /// explains exactly what happened (auth failure, HTTP error, or success).
  Future<String> testConnection() async {
    final headers = await _authHeaders();
    if (headers.isEmpty) {
      return 'Not connected: no valid Spotify access token. Try connecting first.';
    }
    try {
      final response = await http.get(
        Uri.parse('https://api.spotify.com/v1/me'),
        headers: headers,
      );
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        return 'Success! Logged in as "${data['display_name'] ?? data['id']}" '
            '(${data['email'] ?? 'no email scope'}).';
      }
      return 'Spotify API error ${response.statusCode}: ${response.body}';
    } catch (e) {
      return 'Request failed: $e';
    }
  }

  Future<String?> _getActiveDeviceId() async {
    try {
      final headers = await _authHeaders();
      if (headers.isEmpty) return null;

      final response = await http.get(
        Uri.parse('https://api.spotify.com/v1/me/player/devices'),
        headers: headers,
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final devices = data['devices'] as List;
        if (devices.isNotEmpty) {
          return devices[0]['id'] as String?;
        }
      }
    } catch (e) {
      debugPrint('Get devices error: $e');
    }
    return null;
  }

  Future<List<MusicTrack>> searchTracks(String query) async {
    final headers = await _authHeaders();
    if (headers.isEmpty) return [];
    try {
      final response = await http.get(
        Uri.parse(
          'https://api.spotify.com/v1/search?q=$query&type=track&limit=20',
        ),
        headers: headers,
      );
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final tracks = data['tracks']['items'] as List;
        return tracks
            .map(
              (t) => MusicTrack(
                id: t['id'],
                name: t['name'],
                artist: t['artists'][0]['name'],
                albumArtUrl: t['album']['images'].isNotEmpty
                    ? t['album']['images'][0]['url']
                    : '',
                previewUrl: t['preview_url'] ?? '',
                spotifyUri: t['uri'],
              ),
            )
            .toList();
      }
    } catch (e) {
      debugPrint('Search error: $e');
    }
    return [];
  }

  Future<List<MusicTrack>> getTracksByBpm(int targetBpm) async {
    final headers = await _authHeaders();
    if (headers.isEmpty) return [];
    try {
      final bpmRange = 10;
      final minBpm = targetBpm - bpmRange;
      final maxBpm = targetBpm + bpmRange;
      final query = 'tempo:[${minBpm}_TO_$maxBpm]';
      final response = await http.get(
        Uri.parse(
          'https://api.spotify.com/v1/search?q=$query&type=track&limit=20',
        ),
        headers: headers,
      );
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final tracks = data['tracks']['items'] as List;
        return tracks
            .map(
              (t) => MusicTrack(
                id: t['id'],
                name: t['name'],
                artist: t['artists'][0]['name'],
                albumArtUrl: t['album']['images'].isNotEmpty
                    ? t['album']['images'][0]['url']
                    : '',
                bpm: targetBpm,
                spotifyUri: t['uri'],
              ),
            )
            .toList();
      }
    } catch (e) {
      debugPrint('BPM search error: $e');
    }
    return [];
  }

  Future<void> playTrack(String spotifyUri) async {
    final headers = await _authHeaders();
    if (headers.isEmpty) return;
    try {
      final deviceId = await _getActiveDeviceId();
      final url = deviceId != null
          ? 'https://api.spotify.com/v1/me/player/play?device_id=$deviceId'
          : 'https://api.spotify.com/v1/me/player/play';

      final response = await http.put(
        Uri.parse(url),
        headers: {
          ...headers,
          'Content-Type': 'application/json',
        },
        body: jsonEncode({'uris': [spotifyUri]}),
      );

      if (response.statusCode == 204 || response.statusCode == 202) {
        _isPlaying = true;
      } else if (response.statusCode == 404) {
        debugPrint('No active Spotify device found. Open Spotify and play a song first.');
      }
    } catch (e) {
      debugPrint('Play error: $e');
      rethrow;
    }
  }

  Future<void> pausePlayback() async {
    final headers = await _authHeaders();
    if (headers.isEmpty) return;
    try {
      final response = await http.put(
        Uri.parse('https://api.spotify.com/v1/me/player/pause'),
        headers: headers,
      );
      if (response.statusCode == 204) {
        _isPlaying = false;
      }
    } catch (e) {
      debugPrint('Pause error: $e');
      rethrow;
    }
  }

  Future<void> resumePlayback() async {
    final headers = await _authHeaders();
    if (headers.isEmpty) return;
    try {
      final response = await http.put(
        Uri.parse('https://api.spotify.com/v1/me/player/play'),
        headers: headers,
      );
      if (response.statusCode == 204) {
        _isPlaying = true;
      }
    } catch (e) {
      debugPrint('Resume error: $e');
      rethrow;
    }
  }

  Future<void> queueTrack(String spotifyUri) async {
    final headers = await _authHeaders();
    if (headers.isEmpty) return;
    try {
      await http.post(
        Uri.parse(
          'https://api.spotify.com/v1/me/player/queue?uri=$spotifyUri',
        ),
        headers: headers,
      );
    } catch (e) {
      debugPrint('Queue error: $e');
      rethrow;
    }
  }

  Future<void> adjustMusicToHeartRate(int heartRate) async {
    final targetBpm = AppConstants.calculateTargetBpm(heartRate);
    final tracks = await getTracksByBpm(targetBpm);
    if (tracks.isNotEmpty) {
      await playTrack(tracks.first.spotifyUri);
      _currentTrack = tracks.first;
    }
  }

  Future<void> disconnect() async {
    _accessToken = null;
    _tokenExpiry = null;
    _isPlaying = false;
    _currentTrack = null;
    try {
      await SpotifySdk.disconnect();
    } catch (_) {}
  }
}
