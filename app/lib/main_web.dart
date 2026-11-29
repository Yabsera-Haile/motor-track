// The website's entry point (managers only):
//   flutter build web -t lib/main_web.dart --no-web-resources-cdn --pwa-strategy=none \
//     --dart-define-from-file=env/web.json
// The build gets only SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY. No analytics or tracking.
//
// Must never import lib/reader, lib/push or data/repo.dart, directly or not:
// test/web_imports_test.dart and tools/check_web_build.sh fail if it does.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';
import 'data/manager_repo.dart';
import 'prefs.dart';
import 'web/web_app.dart';
import 'web/web_auth.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppPrefs.load();
  if (!Config.isConfigured) {
    runApp(
      const MaterialApp(
        home: Scaffold(body: Center(child: Text('This build has no server settings.'))),
      ),
    );
    return;
  }
  // After Google: ?code=… (Supabase finishes the sign-in) or ?error=… (refused).
  final refusal = refusalIn(Uri.base);
  try {
    await Supabase.initialize(url: Config.supabaseUrl, publishableKey: Config.supabasePublishableKey);
  } catch (e) {
    debugPrint('supabase init: $e');
  }
  if (Uri.base.hasQuery || Uri.base.fragment.isNotEmpty) {
    // Keep the address clean (no code or error left behind for a reload).
    await SystemNavigator.routeInformationUpdated(uri: Uri(path: '/'), replace: true);
  }
  final client = Supabase.instance.client;
  runApp(
    WebApp(
      auth: SupabaseWebAuth(client, refusal: refusal),
      api: SupabaseManagerApi(client),
    ),
  );
}
