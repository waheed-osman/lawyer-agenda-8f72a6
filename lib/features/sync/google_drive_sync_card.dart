import 'package:flutter/material.dart';

import '../../core/utils.dart';
import 'google_drive_sync.dart';

/// كارت مزامنة Google Drive المباشر بحساب المستخدم (بدون مفاتيح أو Tokens).
class GoogleDriveSyncCard extends StatefulWidget {
  const GoogleDriveSyncCard({super.key});

  @override
  State<GoogleDriveSyncCard> createState() => _GoogleDriveSyncCardState();
}

class _GoogleDriveSyncCardState extends State<GoogleDriveSyncCard> {
  final GoogleDriveSync _sync = GoogleDriveSync.i;
  bool _busy = false;
  DateTime? _lastSync;
  String? _email;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final email = await _sync.trySilentSignInEmail();
    final last = await _sync.getLastSync();
    if (!mounted) return;
    setState(() {
      _email = email;
      _lastSync = last;
    });
  }

  Future<void> _run(Future<void> Function() job) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await job();
    } catch (e) {
      if (mounted) toast(context, e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _promptWindowsOAuthConfig() async {
    final idCtrl = TextEditingController();
    final secCtrl = TextEditingController();
    try {
      final saved = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('إعداد دخول Google على ويندوز'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'أدخل Desktop OAuth Client ID من Google Cloud (يُحفظ محلياً على هذا الجهاز فقط):',
                  style: TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: idCtrl,
                  textDirection: TextDirection.ltr,
                  decoration: const InputDecoration(
                    labelText: 'Desktop Client ID',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: secCtrl,
                  textDirection: TextDirection.ltr,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Client Secret (اختياري / موصى به)',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () {
                if (idCtrl.text.trim().isEmpty) return;
                Navigator.pop(ctx, true);
              },
              child: const Text('حفظ والمتابعة'),
            ),
          ],
        ),
      );
      if (saved != true) return false;
      final cid = idCtrl.text.trim();
      if (cid.isEmpty) return false;
      await _sync.saveWindowsOAuthConfig(
        clientId: cid,
        clientSecret: secCtrl.text.trim(),
      );
      return true;
    } finally {
      idCtrl.dispose();
      secCtrl.dispose();
    }
  }

  Future<void> _doSignIn() => _run(() async {
        if (GoogleDriveSync.isWindowsDesktop && !await _sync.hasWindowsOAuthConfig()) {
          final ok = await _promptWindowsOAuthConfig();
          if (!ok) return;
        }
        final email = await _sync.signInEmail();
        if (!mounted) return;
        if (email != null) {
          setState(() => _email = email);
          toast(context, 'تم تسجيل الدخول: $email');
        }
      });

  Future<void> _doSignOut() => _run(() async {
        await _sync.signOut();
        if (!mounted) return;
        setState(() => _email = null);
        toast(context, 'تم تسجيل الخروج من Google Drive');
      });

  Future<void> _doUpload() => _run(() async {
        final msg = await _sync.uploadBackup();
        final last = await _sync.getLastSync();
        if (!mounted) return;
        setState(() => _lastSync = last);
        toast(context, msg);
      });

  Future<void> _doRestore() async {
    final ok = await confirm(
      context,
      'سيتم استبدال بيانات هذا الجهاز بالنسخة المحفوظة في Google Drive. هل تريد المتابعة؟',
    );
    if (!ok) return;
    await _run(() async {
      final msg = await _sync.restoreBackup();
      final last = await _sync.getLastSync();
      if (!mounted) return;
      setState(() => _lastSync = last);
      toast(context, msg);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final email = _email ?? _sync.currentUser?.email;
    final ls = _lastSync;
    final lastText = ls == null
        ? 'لم تتم مزامنة Drive بعد'
        : 'آخر مزامنة: ${fmtDate(ls)} ${ls.hour.toString().padLeft(2, '0')}:${ls.minute.toString().padLeft(2, '0')}';

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.cloud_done_outlined, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'مزامنة Google Drive بدون مفاتيح',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                if (email != null)
                  IconButton(
                    tooltip: 'تسجيل الخروج',
                    onPressed: _busy ? null : _doSignOut,
                    icon: const Icon(Icons.logout_rounded),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            if (email == null) ...[
              Text(
                'سجّل الدخول بحساب Google لمزامنة القضايا والجلسات والأتعاب والبيانات داخل المجلد المخفي في Drive (سريعة وخفيفة دون استهلاك الذاكرة؛ وللمرفقات الكبيرة استخدم النسخة الاحتياطية المحلية).',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 10),
              FilledButton.icon(
                onPressed: _busy ? null : _doSignIn,
                icon: _busy
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.login_rounded),
                label: const Text('تسجيل الدخول بحساب Google'),
              ),
            ] else ...[
              SelectableText(
                email,
                textDirection: TextDirection.ltr,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 2),
              Text(lastText, style: theme.textTheme.bodySmall),
              const SizedBox(height: 2),
              Text(
                'ترفع البيانات والجداول فقط (خفيفة وسريعة بدون المرفقات الثقيلة).',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _busy ? null : _doUpload,
                      icon: const Icon(Icons.cloud_upload_outlined),
                      label: const Text('رفع إلى Drive'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _doRestore,
                      icon: const Icon(Icons.cloud_download_outlined),
                      label: const Text('استعادة من Drive'),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
