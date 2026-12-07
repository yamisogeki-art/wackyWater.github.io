import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../screens/customer/settings_screen.dart';
import '../theme/app_colors.dart';

/// App update info model
class AppVersionInfo {
  final String version;
  final int versionCode;
  final String versionName;
  final String downloadUrl;
  final List<String> releaseNotes;
  final bool mandatory;

  AppVersionInfo({
    required this.version,
    required this.versionCode,
    required this.versionName,
    required this.downloadUrl,
    required this.releaseNotes,
    this.mandatory = false,
  });

  factory AppVersionInfo.fromJson(Map<String, dynamic> json) {
    final rawNotes = json['release_notes'];
    List<String> notes = [];
    if (rawNotes is List) {
      notes = rawNotes.map((e) => e.toString()).toList();
    } else if (rawNotes is String) {
      notes = [rawNotes];
    }

    return AppVersionInfo(
      version: json['version'] as String? ?? '1.4.0+18',
      versionCode: json['version_code'] as int? ?? 18,
      versionName: json['version_name'] as String? ?? '1.4.0',
      downloadUrl: json['download_url'] as String? ?? 'https://yamisogeki-art.github.io/wackyWater.github.io/app-release.apk',
      releaseNotes: notes,
      mandatory: json['mandatory'] as bool? ?? false,
    );
  }
}

class AppUpdateService {
  AppUpdateService._();
  static final AppUpdateService instance = AppUpdateService._();

  static const String _versionUrl = 'https://yamisogeki-art.github.io/wackyWater.github.io/version.json';
  bool _checkedThisSession = false;

  /// Parses build number from version string e.g. "1.4.0+18" -> 18
  int _parseVersionCode(String versionStr) {
    if (versionStr.contains('+')) {
      final parts = versionStr.split('+');
      return int.tryParse(parts.last) ?? 18;
    }
    return 18;
  }

  /// Automatically check for updates on startup (runs once per session)
  Future<void> checkOnStartup(BuildContext context) async {
    if (_checkedThisSession) return;
    _checkedThisSession = true;

    await checkForUpdates(context, silentIfLatest: true);
  }

  /// Check for updates remotely
  Future<void> checkForUpdates(BuildContext context, {required bool silentIfLatest}) async {
    try {
      final response = await http.get(Uri.parse(_versionUrl)).timeout(const Duration(seconds: 6));
      if (response.statusCode != 200) {
        if (!silentIfLatest && context.mounted) {
          _showSnackBar(context, 'Could not check for updates. Server response: ${response.statusCode}');
        }
        return;
      }

      final jsonMap = json.decode(response.body) as Map<String, dynamic>;
      final info = AppVersionInfo.fromJson(jsonMap);

      final currentCode = _parseVersionCode(kAppVersion);

      if (info.versionCode > currentCode) {
        if (context.mounted) {
          _showUpdateDialog(context, info);
        }
      } else if (!silentIfLatest) {
        if (context.mounted) {
          _showLatestVersionDialog(context);
        }
      }
    } catch (e) {
      if (!silentIfLatest && context.mounted) {
        _showSnackBar(context, 'Network error checking for updates.');
      }
    }
  }

  void _showSnackBar(BuildContext context, String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _showLatestVersionDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.check_circle_rounded, color: Colors.green, size: 28),
            SizedBox(width: 10),
            Text('App is Up to Date'),
          ],
        ),
        content: const Text(
          'You are using the latest version of Wacky Water ($kAppVersion).\n\nAutomatic update checks will notify you when a new release is available.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  void _showUpdateDialog(BuildContext context, AppVersionInfo info) {
    showModalBottomSheet(
      context: context,
      isDismissible: !info.mandatory,
      enableDrag: !info.mandatory,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Container(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.1),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.system_update_rounded, color: AppColors.primary, size: 30),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'New Update Available',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      Text(
                        'Version ${info.versionName} (Build ${info.versionCode})',
                        style: const TextStyle(fontSize: 14, color: AppColors.textMuted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (info.releaseNotes.isNotEmpty) ...[
              const Text('What\'s New:', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
              const SizedBox(height: 6),
              ...info.releaseNotes.map(
                (note) => Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('• ', style: TextStyle(fontWeight: FontWeight.bold, color: AppColors.primary)),
                      Expanded(child: Text(note, style: const TextStyle(fontSize: 13, color: AppColors.textDark))),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
            ],
            Row(
              children: [
                if (!info.mandatory)
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      child: const Text('Later'),
                    ),
                  ),
                if (!info.mandatory) const SizedBox(width: 12),
                Expanded(
                  child: ElevatedButton(
                    onPressed: () async {
                      Navigator.of(ctx).pop();
                      final uri = Uri.parse(info.downloadUrl);
                      if (await canLaunchUrl(uri)) {
                        await launchUrl(uri, mode: LaunchMode.externalApplication);
                      }
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    child: const Text('Update Now', style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
