import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

/// مساعد تلقائي من مصنع التطبيقات لدعم تسجيل الدخول بـ Google على ويندوز (OAuth 2.0 Loopback).
/// لا يحوي أي أسرار مدمجة: يحفظ Desktop Client ID/Secret محلياً على جهاز المستخدم فقط.
class WinGoogleOAuth {
  WinGoogleOAuth._();

  static const String _kCid = 'wf_win_oauth_cid';
  static const String _kCs = 'wf_win_oauth_cs';
  static const String _kAt = 'wf_win_oauth_at';
  static const String _kRt = 'wf_win_oauth_rt';
  static const String _kExp = 'wf_win_oauth_exp';
  static const String _kMail = 'wf_win_oauth_mail';

  static bool get isWindowsDesktop => !kIsWeb && Platform.isWindows;

  static Future<bool> isConfigured() async {
    final p = await SharedPreferences.getInstance();
    return (p.getString(_kCid) ?? '').trim().isNotEmpty;
  }

  static Future<void> saveConfig({required String clientId, String clientSecret = ''}) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kCid, clientId.trim());
    await p.setString(_kCs, clientSecret.trim());
  }

  static Future<String?> currentEmail() async {
    final p = await SharedPreferences.getInstance();
    final mail = p.getString(_kMail);
    final rt = p.getString(_kRt);
    final at = p.getString(_kAt);
    if ((mail ?? '').isNotEmpty && ((rt ?? '').isNotEmpty || (at ?? '').isNotEmpty)) return mail;
    return null;
  }

  static Future<String> signIn({
    List<String> scopes = const <String>['email', 'profile', 'https://www.googleapis.com/auth/drive.appdata'],
  }) async {
    final p = await SharedPreferences.getInstance();
    final cid = (p.getString(_kCid) ?? '').trim();
    final cs = (p.getString(_kCs) ?? '').trim();
    if (cid.isEmpty) {
      throw StateError('أدخل Desktop OAuth Client ID أولاً.');
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final redirectUri = 'http://127.0.0.1:${server.port}/oauth2callback';
    final rnd = Random.secure();
    final state = List<int>.generate(16, (_) => rnd.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    final authUri = Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
      'client_id': cid,
      'redirect_uri': redirectUri,
      'response_type': 'code',
      'scope': scopes.join(' '),
      'access_type': 'offline',
      'prompt': 'consent',
      'state': state,
    });
    try {
      final ok = await launchUrl(authUri, mode: LaunchMode.externalApplication);
      if (!ok) throw StateError('browser');
    } catch (_) {
      await server.close(force: true);
      throw StateError('تعذّر فتح المتصفح لإتمام تسجيل الدخول.');
    }
    String? code;
    String? err;
    try {
      await for (final req in server.timeout(const Duration(minutes: 3))) {
        if (req.uri.path == '/oauth2callback') {
          code = req.uri.queryParameters['code'];
          err = req.uri.queryParameters['error'];
          if (req.uri.queryParameters['state'] != state) {
            code = null;
            err ??= 'state_mismatch';
          }
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.html;
          req.response.write(err != null
              ? '<!doctype html><html dir="rtl" lang="ar"><meta charset="utf-8"><body style="text-align:center;padding:40px"><h2>تم إلغاء تسجيل الدخول</h2></body></html>'
              : '<!doctype html><html dir="rtl" lang="ar"><meta charset="utf-8"><body style="text-align:center;padding:40px"><h2>تم تسجيل الدخول بنجاح</h2><p>يمكنك العودة للتطبيق.</p></body></html>');
          await req.response.close();
          break;
        }
        req.response.statusCode = 404;
        await req.response.close();
      }
    } finally {
      await server.close(force: true);
    }
    if (err != null || code == null || code.isEmpty) {
      throw StateError('لم يكتمل تسجيل الدخول عبر المتصفح.');
    }
    final body = <String, String>{
      'code': code,
      'client_id': cid,
      'redirect_uri': redirectUri,
      'grant_type': 'authorization_code',
      if (cs.isNotEmpty) 'client_secret': cs,
    };
    final res = await http.post(Uri.https('oauth2.googleapis.com', '/token'), body: body);
    if (res.statusCode != 200) throw StateError('فشل تبادل الرمز مع Google (${res.statusCode}).');
    final tok = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    final at = '${tok['access_token'] ?? ''}';
    final rt = '${tok['refresh_token'] ?? ''}';
    final exp = (tok['expires_in'] as num?)?.toInt() ?? 3600;
    final info = await http.get(
      Uri.https('www.googleapis.com', '/oauth2/v2/userinfo'),
      headers: {'Authorization': 'Bearer $at'},
    );
    var email = 'حساب Google';
    if (info.statusCode == 200) {
      final m = jsonDecode(utf8.decode(info.bodyBytes)) as Map<String, dynamic>;
      final raw = '${m['email'] ?? ''}'.trim();
      if (raw.isNotEmpty) email = raw;
    }
    await p.setString(_kAt, at);
    if (rt.isNotEmpty) await p.setString(_kRt, rt);
    await p.setInt(_kExp, DateTime.now().add(Duration(seconds: exp - 60)).millisecondsSinceEpoch);
    await p.setString(_kMail, email);
    return email;
  }

  static Future<Map<String, String>> authHeaders() async {
    final p = await SharedPreferences.getInstance();
    var at = (p.getString(_kAt) ?? '').trim();
    final rt = (p.getString(_kRt) ?? '').trim();
    final exp = p.getInt(_kExp) ?? 0;
    if (at.isEmpty || DateTime.now().millisecondsSinceEpoch >= exp) {
      if (rt.isEmpty) throw StateError('انتهت جلسة ويندوز — سجّل الدخول مجدداً.');
      final cid = (p.getString(_kCid) ?? '').trim();
      final cs = (p.getString(_kCs) ?? '').trim();
      final body = <String, String>{
        'refresh_token': rt,
        'client_id': cid,
        'grant_type': 'refresh_token',
        if (cs.isNotEmpty) 'client_secret': cs,
      };
      final res = await http.post(Uri.https('oauth2.googleapis.com', '/token'), body: body);
      if (res.statusCode != 200) throw StateError('تعذّر تجديد الجلسة على ويندوز.');
      final tok = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      at = '${tok['access_token'] ?? ''}';
      final expIn = (tok['expires_in'] as num?)?.toInt() ?? 3600;
      await p.setString(_kAt, at);
      await p.setInt(_kExp, DateTime.now().add(Duration(seconds: expIn - 60)).millisecondsSinceEpoch);
    }
    return <String, String>{'Authorization': 'Bearer $at'};
  }

  static Future<void> signOut() async {
    final p = await SharedPreferences.getInstance();
    await p.remove(_kAt);
    await p.remove(_kRt);
    await p.remove(_kExp);
    await p.remove(_kMail);
  }
}
