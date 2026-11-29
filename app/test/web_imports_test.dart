// The website (lib/main_web.dart) must never contain the Reader or push code,
// nor the phone's Repo (which uses both). This follows every import from the
// website's entry point and fails if one of them is reachable.
// tools/check_web_build.sh checks the built JavaScript too.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final _import = RegExp(r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]''', multiLine: true);

/// Every file under lib/ that [entry] reaches through import/export.
Set<String> reachable(String entry) {
  final seen = <String>{};
  final todo = [entry];
  while (todo.isNotEmpty) {
    final path = todo.removeLast();
    if (!seen.add(path)) continue;
    final source = File(path).readAsStringSync();
    for (final m in _import.allMatches(source)) {
      final uri = m.group(1)!;
      String? target;
      if (uri.startsWith('package:motor_track/')) {
        target = 'lib/${uri.substring('package:motor_track/'.length)}';
      } else if (!uri.contains(':')) {
        target = File(path).parent.uri.resolve(uri).toFilePath(windows: false);
        target = Uri.file(target).normalizePath().toFilePath(windows: false);
      }
      if (target != null) todo.add(target.replaceAll('\\', '/'));
    }
  }
  return seen;
}

/// Packages [entry] pulls in (package:x/…), apart from the app's own.
Set<String> packages(Set<String> files) => {
  for (final f in files)
    for (final m in _import.allMatches(File(f).readAsStringSync()))
      if (m.group(1)!.startsWith('package:') && !m.group(1)!.startsWith('package:motor_track/'))
        m.group(1)!.split('/').first.substring('package:'.length),
};

String _rel(String p) => p.substring(p.indexOf('lib/'));

void main() {
  final files = reachable('lib/main_web.dart').map(_rel).toSet();

  test('the website reaches its screens', () {
    expect(files, containsAll(['lib/web/web_app.dart', 'lib/ui/manager_screens.dart', 'lib/data/manager_repo.dart']));
  });

  test('the website never imports the Reader, push, or the phone app', () {
    final bad = files.where(
      (f) =>
          f.startsWith('lib/reader/') ||
          f.startsWith('lib/push/') ||
          f == 'lib/data/repo.dart' ||
          f == 'lib/ui/shell.dart' ||
          f == 'lib/ui/manager_shell.dart' ||
          f == 'lib/main.dart',
    );
    expect(bad, isEmpty, reason: 'reachable from lib/main_web.dart: ${bad.join(', ')}');
  });

  test('the website uses only the packages it needs (no analytics, no notifications)', () {
    expect(
      packages(reachable('lib/main_web.dart')),
      everyElement(isIn(['flutter', 'supabase_flutter', 'url_launcher', 'shared_preferences', 'intl'])),
    );
  });

  test('the import check itself sees the phone app reach the Reader', () {
    final phone = reachable('lib/main.dart').map(_rel).toSet();
    expect(phone, contains('lib/reader/reader_service.dart'));
    expect(phone, contains('lib/push/push_service.dart'));
  });
}
