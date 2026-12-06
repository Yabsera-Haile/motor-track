// What a manager sees, for the phone app and the website alike: bikes,
// statuses, day colours, percentages and alerts, from the manager_* database
// functions. No amount is ever loaded, so none can be shown.
//
// Only Supabase and the manager's own data: no Reader, no notifications, so
// the website can use it (lib/main_web.dart never imports lib/reader or lib/push).
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../format.dart';
import '../prefs.dart';
import 'manager.dart';
import 'models.dart';

/// The database calls a manager may make. [bikes] and [alerts] return null
/// when the database doesn't count the caller as on the team (signed out by
/// an owner, idle for 7 days, switched off, or never let in).
abstract class ManagerApi {
  Future<List<ManagerBike>?> bikes();
  Future<List<ManagerAlert>?> alerts();
  Future<TeamSettings> settings();
  Future<Map<DateTime, ManagerDay>> calendar(String vehicleId, DateTime from, DateTime to);
  Future<List<DateTime>> paymentTimes(String vehicleId);
  Future<List<ManagerReportRow>> report(DateTime from, DateTime to);
  Future<List<ManagerFormerDriver>> formerDrivers();
}

class SupabaseManagerApi implements ManagerApi {
  SupabaseManagerApi(this.client);
  final SupabaseClient client;

  @override
  Future<List<ManagerBike>?> bikes() async {
    final rows = await client.rpc('manager_bikes');
    if (rows == null) return null;
    return [for (final b in rows as List) ManagerBike.fromJson((b as Map).cast())];
  }

  @override
  Future<List<ManagerAlert>?> alerts() async {
    final rows = await client.rpc('manager_alerts');
    if (rows == null) return null;
    return [for (final a in rows as List) ManagerAlert.fromJson((a as Map).cast())];
  }

  @override
  Future<TeamSettings> settings() async {
    final s = await client.from('settings').select().maybeSingle();
    return s == null ? TeamSettings.fallback : TeamSettings.fromRow(s);
  }

  @override
  Future<Map<DateTime, ManagerDay>> calendar(String vehicleId, DateTime from, DateTime to) async {
    final rows = await client.rpc(
      'manager_calendar',
      params: {'p_vehicle_id': vehicleId, 'p_from': isoDate(from), 'p_to': isoDate(to)},
    );
    return {
      for (final r in (rows as List? ?? const []))
        if (ManagerDay.fromJson((r as Map).cast()) case final d) d.date: d,
    };
  }

  @override
  Future<List<DateTime>> paymentTimes(String vehicleId) async {
    final rows = await client.rpc('manager_payment_times', params: {'p_vehicle_id': vehicleId});
    return [for (final t in (rows as List? ?? const [])) DateTime.parse(t as String)];
  }

  @override
  Future<List<ManagerReportRow>> report(DateTime from, DateTime to) async {
    final rows = await client.rpc('manager_report', params: {'p_from': isoDate(from), 'p_to': isoDate(to)});
    return [for (final r in (rows as List? ?? const [])) ManagerReportRow.fromJson((r as Map).cast())];
  }

  @override
  Future<List<ManagerFormerDriver>> formerDrivers() async {
    final rows = await client.rpc('manager_former_drivers');
    return [for (final r in (rows as List? ?? const [])) ManagerFormerDriver.fromJson((r as Map).cast())];
  }
}

/// A manager's data in memory. Realtime sends a manager no changes (the
/// tables are closed to her), so it refreshes every minute while running.
class ManagerRepo extends ChangeNotifier {
  ManagerRepo(this.api);

  final ManagerApi api;

  /// Who is signed in (shown in Settings).
  Member? me;

  List<ManagerBike> bikes = const [];
  List<ManagerAlert> alerts = const [];

  /// Drivers with no bike now, and how many days each still owes.
  List<ManagerFormerDriver> formerDrivers = const [];
  TeamSettings settings = TeamSettings.fallback;

  /// Unresolved alerts newer than the last visit to Alerts (the bell).
  int openAlerts = 0;
  String? loadError;

  /// The database stopped counting this sign-in as on the team (a load came
  /// back empty-handed). The website then checks the session again.
  bool accessLost = false;

  Timer? _poll;
  bool _disposed = false;

  Future<void> load() async {
    try {
      final results = await Future.wait<dynamic>([
        api.bikes(),
        api.alerts(),
        api.settings(),
        // Before the drivers migration the function doesn't exist: no former drivers.
        api.formerDrivers().catchError((Object _) => const <ManagerFormerDriver>[]),
      ]);
      final b = results[0] as List<ManagerBike>?;
      final a = results[1] as List<ManagerAlert>?;
      if (b == null || a == null) {
        accessLost = true;
        bikes = const [];
        alerts = const [];
      } else {
        accessLost = false;
        bikes = b;
        alerts = a;
      }
      settings = results[2] as TeamSettings;
      formerDrivers = accessLost ? const [] : results[3] as List<ManagerFormerDriver>;
      openAlerts = alerts
          .where((x) => x.resolvedAt == null && x.createdAt.isAfter(AppPrefs.alertsSeenAt ?? DateTime(2000)))
          .length;
      loadError = null;
    } catch (e) {
      loadError = 'Couldn\'t load the latest data. Pull down to try again.';
      debugPrint('manager load failed: $e');
    }
    if (_disposed) return;
    _poll ??= Timer.periodic(const Duration(minutes: 1), (_) => load());
    notifyListeners();
  }

  /// Stops the minute-by-minute refresh (signed out).
  void stop() {
    _poll?.cancel();
    _poll = null;
  }

  ManagerBike? bike(String? id) => bikes.where((b) => b.id == id).firstOrNull;

  /// The driver page calendar: statuses and excuse reasons, no amounts.
  Future<Map<DateTime, ManagerDay>> calendar(String vehicleId, DateTime from, DateTime to) =>
      api.calendar(vehicleId, from, to);

  /// When money arrived for a bike (newest first), without amounts.
  Future<List<DateTime>> paymentTimes(String vehicleId) => api.paymentTimes(vehicleId);

  /// Percentages per bike.
  Future<List<ManagerReportRow>> report(DateTime from, DateTime to) => api.report(from, to);

  @override
  void dispose() {
    _disposed = true;
    stop();
    super.dispose();
  }
}
