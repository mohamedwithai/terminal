import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ssh_app/providers/app_lock_providers.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opens a link from the terminal in the browser. Returns whether it opened.
/// Tests replace it.
final openUrlProvider = Provider<Future<bool> Function(Uri uri)>((ref) {
  return (uri) => ref
      .read(appLockProvider.notifier)
      .runExternal(() => launchUrl(uri, mode: LaunchMode.externalApplication));
});
