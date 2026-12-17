import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import 'package:home_canvas/services/bluesky_api.dart' show BlueskyAccount;

import 'cheerlights_colours.dart';

/// How a colour sent went.
enum CheerSent {
  /// Posted. CheerLights changes when its bridge reads the post: a second
  /// or two, usually.
  sent,

  /// Less than [CheerSender.gap] since the last: CheerLights would ignore it.
  tooSoon,

  /// Bluesky turned the handle or app password away.
  refused,

  /// Bluesky could not be reached, or said no for another reason.
  failed,
}

/// The post that sets [colours], one after another: "#cheerlights purple",
/// "#cheerlights red then green".
String cheerPostText(List<CheerColour> colours) =>
    '#cheerlights ${colours.map((c) => c.name).join(' then ')}';

/// The post as a Bluesky record, its hashtag marked as one so it is a link
/// on Bluesky too. CheerLights reads the words either way.
@visibleForTesting
Map<String, dynamic> cheerPostRecord(String text, DateTime at) {
  const tag = '#cheerlights';
  return {
    r'$type': 'app.bsky.feed.post',
    'text': text,
    'createdAt': at.toUtc().toIso8601String(),
    'langs': ['en'],
    if (text.startsWith(tag))
      'facets': [
        {
          'index': {'byteStart': 0, 'byteEnd': utf8.encode(tag).length},
          'features': [
            {r'$type': 'app.bsky.richtext.facet#tag', 'tag': 'cheerlights'},
          ],
        },
      ],
  };
}

/// Sends a colour to CheerLights the way a person does: a post on Bluesky,
/// from the account given — there is no other way to set it.
///
/// Signs in once and keeps the session, renewing it with its refresh token,
/// since Bluesky allows only so many sign-ins a day; a password turned away
/// is not tried again for ten minutes unless it is changed.
///
/// Tells its listeners when a colour sets off and when it has gone, so that
/// whatever offers the colours waits out the half minute with it — after a
/// colour sent by voice too.
class CheerSender extends ChangeNotifier {
  CheerSender({Dio? dio, DateTime Function()? clock})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 15),
              headers: const {'User-Agent': 'HomeCanvas'},
            ),
          ),
      _clock = clock ?? DateTime.now;

  /// The one the tiles and voice share, so the wait is shared too.
  static final CheerSender shared = CheerSender();

  final Dio _dio;
  final DateTime Function() _clock;

  /// CheerLights takes one change from each person in this long.
  static const gap = Duration(seconds: 30);
  static const _holdOff = Duration(minutes: 10);

  final Map<String, _Session> _sessions = {};
  final Map<String, DateTime> _refused = {};
  final Map<String, DateTime> _sent = {};

  /// How long until [account] may send again; null when it may now.
  Duration? wait(BlueskyAccount account) {
    final last = _sent[account.key];
    if (last == null) return null;
    final left = gap - _clock().difference(last);
    return left > Duration.zero ? left : null;
  }

  /// Posts [colours] as [account].
  Future<CheerSent> send(
    BlueskyAccount account,
    List<CheerColour> colours,
  ) async {
    if (colours.isEmpty) return CheerSent.failed;
    if (wait(account) != null) return CheerSent.tooSoon;
    final refused = _refused[account.key];
    if (refused != null && _clock().difference(refused) < _holdOff) {
      return CheerSent.refused;
    }
    // Held from here, so a second tap while this one is on its way is
    // turned away rather than posting twice.
    _sent[account.key] = _clock();
    notifyListeners();
    final record = cheerPostRecord(cheerPostText(colours), _clock());
    try {
      var session = _sessions[account.key] ?? await _signIn(account);
      try {
        await _post(session, record);
      } on DioException catch (e) {
        if (!_expired(e)) rethrow;
        session = await _renew(account, session);
        await _post(session, record);
      }
      return CheerSent.sent;
    } on _Refused {
      _sent.remove(account.key);
      _refused[account.key] = _clock();
      return CheerSent.refused;
    } catch (e) {
      _sent.remove(account.key);
      debugPrint('CheerLights: could not post: $e');
      return CheerSent.failed;
    } finally {
      notifyListeners();
    }
  }

  Future<void> _post(_Session s, Map<String, dynamic> record) =>
      _dio.post<Map<String, dynamic>>(
        '${s.pds}/xrpc/com.atproto.repo.createRecord',
        data: {
          'repo': s.did,
          'collection': 'app.bsky.feed.post',
          'record': record,
        },
        options: Options(headers: {'Authorization': 'Bearer ${s.access}'}),
      );

  Future<_Session> _signIn(BlueskyAccount a) async {
    try {
      final r = await _dio.post<Map<String, dynamic>>(
        '${a.service}/xrpc/com.atproto.server.createSession',
        data: {'identifier': a.identifier, 'password': a.password},
      );
      return _sessions[a.key] = _Session.from(r.data ?? const {}, a.service);
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 401 || status == 400) throw const _Refused();
      rethrow;
    }
  }

  /// A fresh session from the refresh token, or by signing in again once
  /// that has run out too.
  Future<_Session> _renew(BlueskyAccount a, _Session old) async {
    try {
      final r = await _dio.post<Map<String, dynamic>>(
        '${old.pds}/xrpc/com.atproto.server.refreshSession',
        options: Options(headers: {'Authorization': 'Bearer ${old.refresh}'}),
      );
      return _sessions[a.key] = _Session.from(r.data ?? const {}, old.pds);
    } on DioException {
      _sessions.remove(a.key);
      return _signIn(a);
    }
  }

  static bool _expired(DioException e) {
    final said = e.response?.data;
    final error = said is Map ? '${said['error'] ?? ''}' : '';
    return error == 'ExpiredToken' || error == 'InvalidToken';
  }
}

class _Refused implements Exception {
  const _Refused();
}

/// A signed-in session, and the account's own server, which posts go to:
/// bsky.social only signs people in.
class _Session {
  _Session(this.access, this.refresh, this.did, this.pds);

  final String access;
  final String refresh;
  final String did;
  final String pds;

  static _Session from(Map<String, dynamic> j, String fallback) {
    var pds = fallback;
    final doc = j['didDoc'];
    if (doc is Map) {
      for (final s in (doc['service'] as List? ?? const []).whereType<Map>()) {
        final at = '${s['serviceEndpoint'] ?? ''}';
        if ('${s['id'] ?? ''}'.endsWith('#atproto_pds') &&
            at.startsWith('https://')) {
          pds = at;
        }
      }
    }
    while (pds.endsWith('/')) {
      pds = pds.substring(0, pds.length - 1);
    }
    return _Session(
      '${j['accessJwt'] ?? ''}',
      '${j['refreshJwt'] ?? ''}',
      '${j['did'] ?? ''}',
      pds,
    );
  }
}
