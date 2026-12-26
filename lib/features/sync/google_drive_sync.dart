import 'package:lawyer_agenda/services/win_google_oauth.dart';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/backup.dart';

/// مزامنة مشروعات وبيانات أجندة المحامي مع Google Drive داخل المجلد المخفي للتطبيق (drive.appdata)
/// بدون الحاجة لأي GitHub Token أو كلمة سر تشفير يدوية.
class GoogleDriveSync {
  GoogleDriveSync._();
  static final GoogleDriveSync i = GoogleDriveSync._();

  static const String _scopeDriveAppData = 'https://www.googleapis.com/auth/drive.appdata';
  static const String _backupFileName = 'lawyer_agenda_backup.json';
  static const String _lastSyncPrefKey = 'gdrive_last_sync_at';

  final GoogleSignIn _signIn = GoogleSignIn(
    scopes: const <String>['email', _scopeDriveAppData],
  );

  GoogleSignInAccount? get currentUser => _signIn.currentUser;

  Future<GoogleSignInAccount?> trySilentSignIn() async {
    if (kIsWeb) return null;
    try {
      return await _signIn.signInSilently();
    } catch (_) {
      return null;
    }
  }

  Future<GoogleSignInAccount?> signIn() async {
    if (kIsWeb) {
      throw StateError('مزامنة Google Drive مفعّلة حالياً على نسخة الأندرويد.');
    }
    try {
      return await _signIn.signIn();
    } catch (e) {
      throw Exception(_friendlyError(e));
    }
  }

  Future<void> signOut() async {
    if (WinGoogleOAuth.isWindowsDesktop) { await WinGoogleOAuth.signOut(); return; }
    try {
      await _signIn.signOut();
    } catch (_) {}
  }

  Future<DateTime?> getLastSync() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_lastSyncPrefKey);
      return raw == null ? null : DateTime.tryParse(raw);
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveLastSync(DateTime dt) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_lastSyncPrefKey, dt.toIso8601String());
    } catch (_) {}
  }

  Future<Map<String, String>> _authHeaders() async {
    if (WinGoogleOAuth.isWindowsDesktop) return WinGoogleOAuth.authHeaders();
    final user = _signIn.currentUser ?? await _signIn.signInSilently();
    if (user == null) {
      throw StateError('سجّل الدخول بحساب Google أولاً.');
    }
    try {
      return await user.authHeaders;
    } catch (e) {
      // إعادة محاولة واحدة بعد 800ms لتخطي خطأ main thread deadlock الذي يظهر أحياناً بعد أول موافقة Android.
      if (e.toString().toLowerCase().contains('deadlock')) {
        await Future<void>.delayed(const Duration(milliseconds: 800));
        return await user.authHeaders;
      }
      rethrow;
    }
  }

  Future<String?> _findBackupFileId(Map<String, String> headers) async {
    final uri = Uri.https('www.googleapis.com', '/drive/v3/files', <String, String>{
      'spaces': 'appDataFolder',
      'q': "name='$_backupFileName' and trashed=false",
      'fields': 'files(id,name,modifiedTime,size)',
      'pageSize': '5',
    });
    final res = await http.get(uri, headers: headers).timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) {
      throw Exception('تعذّر قراءة قائمة نسخ Drive (${res.statusCode}).');
    }
    final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    final files = (data['files'] as List?) ?? const <dynamic>[];
    if (files.isEmpty) return null;
    final first = files.first as Map<String, dynamic>;
    return first['id'] as String?;
  }

  static String formatSize(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    final kb = (bytes / 1024).round();
    return '${kb < 1 ? 1 : kb} KB';
  }

  /// يرفع نسخة JSON كاملة من بيانات التطبيق إلى المجلد المخفي في Google Drive.
  Future<String> uploadBackup() async {
    try {
      final headers = await _authHeaders();
      final jsonText = await Backup.exportJson(withFiles: false);
      final jsonBytes = Uint8List.fromList(utf8.encode(jsonText));
      final existingId = await _findBackupFileId(headers);

      if (existingId != null) {
        final uri = Uri.https(
          'www.googleapis.com',
          '/upload/drive/v3/files/$existingId',
          const <String, String>{'uploadType': 'media'},
        );
        final res = await http
            .patch(
              uri,
              headers: <String, String>{
                ...headers,
                'Content-Type': 'application/json; charset=utf-8',
              },
              body: jsonBytes,
            )
            .timeout(const Duration(seconds: 90));
        if (res.statusCode < 200 || res.statusCode >= 300) {
          throw Exception('فشل تحديث النسخة على Drive (${res.statusCode}).');
        }
      } else {
        const boundary = 'lawyer_agenda_drive_boundary';
        final meta = jsonEncode(<String, dynamic>{
          'name': _backupFileName,
          'parents': const <String>['appDataFolder'],
          'mimeType': 'application/json',
        });
        final builder = BytesBuilder(copy: false)
          ..add(utf8.encode(
            '--$boundary\r\n'
            'Content-Type: application/json; charset=UTF-8\r\n\r\n'
            '$meta\r\n'
            '--$boundary\r\n'
            'Content-Type: application/json; charset=UTF-8\r\n\r\n',
          ))
          ..add(jsonBytes)
          ..add(utf8.encode('\r\n--$boundary--\r\n'));
        final bodyBytes = builder.takeBytes();
        final uri = Uri.https(
          'www.googleapis.com',
          '/upload/drive/v3/files',
          const <String, String>{'uploadType': 'multipart'},
        );
        final res = await http
            .post(
              uri,
              headers: <String, String>{
                ...headers,
                'Content-Type': 'multipart/related; boundary=$boundary',
              },
              body: bodyBytes,
            )
            .timeout(const Duration(seconds: 90));
        if (res.statusCode < 200 || res.statusCode >= 300) {
          throw Exception('فشل رفع النسخة إلى Drive (${res.statusCode}).');
        }
      }

      await _saveLastSync(DateTime.now());
      return 'تم رفع نسخة القضايا والبيانات على Google Drive بنجاح (${formatSize(jsonBytes.length)}).';
    } catch (e) {
      throw Exception(_friendlyError(e));
    }
  }

  /// ينزّل آخر نسخة محفوظة في Google Drive ويستعيدها داخل قاعدة البيانات المحلية.
  Future<String> restoreBackup() async {
    try {
      final headers = await _authHeaders();
      final fileId = await _findBackupFileId(headers);
      if (fileId == null) {
        return 'لا توجد نسخة محفوظة على حساب Google هذا بعد.';
      }
      final uri = Uri.https(
        'www.googleapis.com',
        '/drive/v3/files/$fileId',
        const <String, String>{'alt': 'media'},
      );
      final res = await http.get(uri, headers: headers).timeout(const Duration(seconds: 90));
      if (res.statusCode != 200) {
        throw Exception('تعذّر تنزيل النسخة من Drive (${res.statusCode}).');
      }
      final jsonText = utf8.decode(res.bodyBytes);
      await Backup.restoreJson(jsonText, keepLocalFiles: true);
      await _saveLastSync(DateTime.now());
      return 'تمت استعادة بياناتك من Google Drive بنجاح (${formatSize(res.bodyBytes.length)}).';
    } catch (e) {
      throw Exception(_friendlyError(e));
    }
  }

  String _friendlyError(Object e) {
    final s = e.toString();
    final low = s.toLowerCase();
    if (low.contains('apiexception: 10') || low.contains('sign_in_failed')) {
      return 'إعداد Google Cloud غير مكتمل لهذا التطبيق (تأكد من Android OAuth Client وبصمتَي SHA-1 لـ com.lawyer.agenda).';
    }
    if (low.contains('accessnotconfigured') || low.contains('drive api has not been used')) {
      return 'Google Drive API غير مفعّل في مشروع Google Cloud.';
    }
    if (low.contains('out of memory') || low.contains('outofmemory')) {
      return 'حجم المرفقات كبير على ذاكرة الهاتف. تم تحويل مزامنة Drive للبيانات والجداول فقط.';
    }
    if (low.contains('network') || low.contains('socketexception')) {
      return 'تعذّر الاتصال بالإنترنت. حاول مرة أخرى.';
    }
    return s.replaceFirst('Exception: ', '');
  }
  static bool get isWindowsDesktop => WinGoogleOAuth.isWindowsDesktop;
  Future<bool> hasWindowsOAuthConfig() => WinGoogleOAuth.isConfigured();
  Future<void> saveWindowsOAuthConfig({required String clientId, String clientSecret = ''}) =>
      WinGoogleOAuth.saveConfig(clientId: clientId, clientSecret: clientSecret);
  Future<String?> currentEmail() async =>
      WinGoogleOAuth.isWindowsDesktop ? WinGoogleOAuth.currentEmail() : _signIn.currentUser?.email;
  Future<String?> trySilentSignInEmail() async {
    if (WinGoogleOAuth.isWindowsDesktop) return WinGoogleOAuth.currentEmail();
    final acc = await trySilentSignIn();
    return acc?.email;
  }
  Future<String?> signInEmail() async {
    if (WinGoogleOAuth.isWindowsDesktop) return WinGoogleOAuth.signIn();
    final acc = await signIn();
    return acc?.email;
  }
}
