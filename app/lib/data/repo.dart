import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../format.dart';
import '../prefs.dart';
import '../push/push_service.dart';
import '../reader/reader_service.dart';
import 'day_payments.dart';
import 'excuses.dart';
import 'history.dart';
import 'manager_repo.dart';
import 'messages.dart';
import 'models.dart';
import 'owner_reports.dart';
import 'report.dart';

export 'history.dart' show DueRow, PaymentRow, PaymentSource;

class VehicleHistory {
  const VehicleHistory({required this.dues, required this.open, required this.payments, this.excuses = const []});
  final Map<DateTime, DueRow> dues;
  final List<DueRow> open;
  final List<PaymentRow> payments;

  /// The excused-days log, newest first (undone ones too).
  final List<ExcusedDay> excuses;

  /// The live excuse for [day], if any.
  ExcusedDay? excuseOn(DateTime day) => excuses.where((e) => e.live && e.day == day).firstOrNull;
}

/// Everything the screens read and write. Holds the team's data in memory and
/// reloads it whenever another phone changes something (Supabase Realtime).
class Repo extends ChangeNotifier {
  Repo(this.client);

  final SupabaseClient client;

  Member? me;
  List<Member> members = const [];
  List<MemberBalance> balances = const [];
  List<Vehicle> vehicles = const [];

  /// Everyone who drives or drove a bike, and who drove which bike when (0.11.0).
  List<Driver> drivers = const [];
  List<Assignment> assignments = const [];
  Map<String, VehicleToday> today = const {};
  Map<String, List<DueDay>> recentDues = const {};
  List<Device> devices = const [];
  TeamSettings settings = TeamSettings.fallback;
  int openAlerts = 0;
  Map<MessageKind, MessageTemplate> messageTemplates = MessageTemplate.defaults;
  bool loaded = false;
  String? loadError;

  /// A manager's phone: no amounts anywhere. Loaded through the manager_* functions only.
  bool get isManager => me?.role == 'manager';

  /// A manager's data (shared with the website, lib/main_web.dart).
  late final manager = ManagerRepo(SupabaseManagerApi(client));

  RealtimeChannel? _channel;
  Timer? _debounce;

  String? get deviceId => client.auth.currentUser?.id;

  /// Signs this phone in (invisibly) and finds out whether it joined the team.
  Future<Member?> start() async {
    if (client.auth.currentSession == null) {
      await client.auth.signInAnonymously();
    }
    // Name the link: with a second devices -> members link the bare members(*) is refused (PGRST201).
    final row = await client
        .from('devices')
        .select('member_id, members!devices_member_id_fkey(*)')
        .eq('id', deviceId!)
        .maybeSingle();
    me = row == null ? null : Member.fromRow(row['members'] as Map<String, dynamic>);
    return me;
  }

  /// Returns null on success, or an error code from join_team.
  Future<String?> join(String code, {String? name, String? memberId}) async {
    final res =
        await client.rpc('join_team', params: {'p_code': code, 'p_name': name, 'p_member_id': memberId})
            as Map<String, dynamic>;
    if (res['ok'] != true) return res['error'] as String? ?? 'unknown';
    me = Member.fromRow(res['member'] as Map<String, dynamic>);
    return null;
  }

  /// Signs this phone out of the team (any role). The app goes back to Join.
  Future<void> leaveThisPhone() async {
    await client.rpc('leave_this_phone');
    manager.stop();
    me = null;
    await client.auth.signOut();
  }

  // ---- Owner payment reports (money: owners and members only) ----

  /// Per bike and week or month ([grain]: week, month), from [from] to [to].
  Future<List<PeriodRow>> ownerReport(DateTime from, DateTime to, {String grain = 'week'}) async {
    final rows = await client.rpc(
      'owner_report',
      params: {'p_from': isoDate(from), 'p_to': isoDate(to), 'p_grain': grain},
    );
    return [for (final r in (rows as List? ?? const [])) PeriodRow.parse((r as Map).cast())];
  }

  /// Who owes, how much, since when, and what was paid back since [since].
  Future<List<ArrearsRow>> ownerArrears({DateTime? since}) async {
    final rows = await client.rpc('owner_arrears', params: {'p_since': since == null ? null : isoDate(since)});
    return [for (final r in (rows as List? ?? const [])) ArrearsRow.fromJson((r as Map).cast())];
  }

  /// One bike's day outcomes (v_day_ledger), for the driver detail calendar:
  /// only [assignmentId]'s days when given.
  Future<List<LedgerDay>> ledgerDays(String vehicleId, DateTime from, DateTime to, {String? assignmentId}) async {
    var q = client
        .from('v_day_ledger')
        .select('day, outcome, arrears_cleared_at')
        .eq('vehicle_id', vehicleId)
        .gte('day', isoDate(from))
        .lte('day', isoDate(to));
    if (assignmentId != null) q = q.eq('assignment_id', assignmentId);
    final rows = await q.order('day');
    return [for (final r in rows) LedgerDay.fromJson(r)];
  }

  // ---- The team (owners) ----

  /// Every phone on the team (owners only; empty for anyone else).
  Future<List<TeamPhone>> teamPhones() async {
    final rows = await client.rpc('team_phones');
    return [for (final r in (rows as List? ?? const [])) TeamPhone.fromJson((r as Map).cast())];
  }

  /// Open requests: new phones asking to sign in as someone, demote/remove an owner.
  Future<List<TeamRequest>> teamRequests() async {
    final rows = await client
        .from('team_requests')
        .select()
        .isFilter('decided_at', null)
        .gt('expires_at', DateTime.now().toUtc().toIso8601String())
        .order('created_at', ascending: false);
    return [for (final r in rows) TeamRequest.fromJson(r)];
  }

  /// The team log, newest first.
  Future<List<TeamLogEntry>> teamLog() async {
    final rows = await client.from('team_log').select().order('at', ascending: false).limit(100);
    return [for (final r in rows) TeamLogEntry.fromJson(r)];
  }

  /// Each returns the database's status: ok / approved / rejected, needs_approval,
  /// not_allowed, last_owner, expired, not_owner or not_found.
  Future<String> setMemberRole(String memberId, String role) =>
      _teamCall('set_member_role', {'p_member_id': memberId, 'p_role': role});
  Future<String> removeMember(String memberId) => _teamCall('remove_member', {'p_member_id': memberId});
  Future<String> signOutDevice(String deviceId) => _teamCall('sign_out_device', {'p_device_id': deviceId});

  /// Lets a paused Reader (its person was made a manager) upload again.
  Future<String> allowReader(String deviceId) => _teamCall('allow_reader', {'p_device_id': deviceId});
  Future<String> decideRequest(String requestId, {required bool approve, bool signOutOld = false}) =>
      _teamCall('decide_team_request', {'p_request_id': requestId, 'p_approve': approve, 'p_sign_out_old': signOutOld});

  Future<String> _teamCall(String fn, Map<String, dynamic> params) async {
    final res = await client.rpc(fn, params: params);
    await load();
    return (res as Map)['status'] as String? ?? 'unknown';
  }

  // ---- Website accounts (owners) ----

  /// The website accounts (owners only; empty for anyone else).
  Future<List<WebAccount>> webAccounts() async {
    final rows = await client.rpc('web_accounts');
    return [for (final r in (rows as List? ?? const [])) WebAccount.fromJson((r as Map).cast())];
  }

  /// A website account for [email]: for [memberId] (a manager already on the
  /// team) or a new manager called [name]. Returns the status: ok,
  /// email_taken, invalid_email, name_taken, has_web_account, too_many...
  Future<String> createWebAccount({required String email, String? memberId, String? name}) =>
      _ownerFunction('create-account', {
        'email': email,
        if (memberId != null) 'member_id': memberId else ...{'name': name, 'role': 'manager'},
      });

  /// Switches a website account off for good (signed out, can't sign in again).
  Future<String> disableWebAccount(String userId) => _ownerFunction('disable-account', {'user_id': userId});

  /// Turns a switched-off website account back on, for the same person.
  Future<String> enableWebAccount(String userId) => _ownerFunction('enable-account', {'user_id': userId});

  /// Signs a website account out everywhere, now. It can sign in again.
  Future<String> signOutWebAccount(String userId) => _teamCall('sign_out_web_account', {'p_user_id': userId});

  Future<String> _ownerFunction(String name, Map<String, dynamic> body) async {
    try {
      final res = await client.functions.invoke(name, body: body);
      return (res.data as Map?)?['status'] as String? ?? 'unknown';
    } on FunctionException catch (e) {
      final details = e.details;
      return details is Map ? details['status'] as String? ?? 'error' : 'error';
    }
  }

  /// For a phone waiting after "I've joined before": pending, approved, rejected, expired or none.
  Future<String> linkRequestStatus() async {
    final res = await client.rpc('my_link_request');
    return (res as Map)['status'] as String? ?? 'none';
  }

  /// Names already on the team, for "I've joined before". Throws [JoinError].
  Future<List<Member>> teamMembers(String code) async {
    final res = await client.rpc('team_members', params: {'p_code': code}) as Map<String, dynamic>;
    if (res['ok'] != true) throw JoinError(res['error'] as String? ?? 'unknown');
    return (res['members'] as List).map((m) => Member.fromRow(m as Map<String, dynamic>)).toList();
  }

  Future<void> load() async {
    if (isManager) {
      manager.me = me;
      return manager.load();
    }
    final day = kigaliToday();
    try {
      final results = await Future.wait<dynamic>([
        client.from('vehicles').select().isFilter('deleted_at', null),
        client.from('v_vehicle_today').select(),
        client
            .from('v_dues')
            .select('vehicle_id, due_date, status, arrears_cleared_at')
            .gte('due_date', isoDate(day.subtract(const Duration(days: 6))))
            .lte('due_date', isoDate(day)),
        client.from('members').select().order('name', ascending: true),
        client.from('devices').select('id, member_id, is_reader, last_checked_at, reader_sender, unreadable_count'),
        client.from('settings').select().maybeSingle(),
        client
            .from('alerts')
            .select('created_at')
            .isFilter('resolved_at', null)
            .gt('created_at', DateTime.now().toUtc().subtract(const Duration(days: 2)).toIso8601String()),
        // Before the alerts migration this table doesn't exist: use the built-in wording.
        client.from('message_templates').select().then<List<dynamic>>((r) => r, onError: (Object _) => const []),
        client.from('v_member_balances').select(),
        client.from('v_drivers').select().order('name', ascending: true),
        client.from('v_assignments').select().order('start_date', ascending: true),
      ]);
      // Active vehicles first, then by plate.
      vehicles = (results[0] as List).map((r) => Vehicle.fromRow(r)).toList()
        ..sort((a, b) => a.isActive != b.isActive ? (a.isActive ? -1 : 1) : a.plate.compareTo(b.plate));
      today = {for (final r in results[1] as List) r['vehicle_id'] as String: VehicleToday.fromRow(r)};
      final dues = (results[2] as List).map((r) => DueDay.fromRow(r));
      recentDues = {};
      for (final d in dues) {
        (recentDues[d.vehicleId] ??= []).add(d);
      }
      members = (results[3] as List).map((r) => Member.fromRow(r)).toList();
      balances = (results[8] as List).map((r) => MemberBalance.fromRow(r as Map<String, dynamic>)).toList()
        ..sort((a, b) => b.held.compareTo(a.held));
      devices = (results[4] as List).map((r) => Device.fromRow(r)).toList();
      drivers = (results[9] as List).map((r) => Driver.fromRow(r as Map<String, dynamic>)).toList();
      assignments = (results[10] as List).map((r) => Assignment.fromRow(r as Map<String, dynamic>)).toList();
      final s = results[5] as Map<String, dynamic>?;
      settings = s == null ? TeamSettings.fallback : TeamSettings.fromRow(s);
      // Compared here, not in the query: the list may have been opened while this loaded.
      _recentOpenAlerts = [for (final r in results[6] as List) DateTime.parse(r['created_at'] as String)];
      openAlerts = _unseenCount;
      messageTemplates = {
        ...MessageTemplate.defaults,
        for (final r in results[7] as List)
          if (MessageTemplate.fromRow(r as Map<String, dynamic>) case final t?) t.kind: t,
      };
      loadError = null;
      // Keep this phone's Reader looking for the current usernames.
      if (ReaderService.supported && myDevice?.isReader == true) {
        unawaited(ReaderService.updateUsernames(allUsernames, rates: allRates).catchError((Object _) {}));
        // Every Reader knows MTN's current wordings, next to any it made with Fix.
        unawaited(ReaderService.ensureTemplates().then<void>((_) {}).catchError((Object _) {}));
      }
    } catch (e) {
      loadError = 'Couldn\'t load the latest data. Pull down to try again.';
      debugPrint('load failed: $e');
    }
    loaded = true;
    notifyListeners();
  }

  void subscribe() {
    if (_channel != null) return;
    var channel = client.channel('team-changes');
    for (final table in [
      'vehicles',
      'payments',
      'dues',
      'alerts',
      'deposits',
      'members',
      'devices',
      'settings',
      'message_templates',
      'excused_days',
      'team_requests',
      'drivers',
      'assignments',
      'write_offs',
    ]) {
      channel = channel.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: table,
        callback: (_) => _scheduleReload(),
      );
    }
    _channel = channel..subscribe();
  }

  void _scheduleReload() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), load);
  }

  /// This phone's member is the team's owner (excused days, ownership plans).
  bool get isOwner => (members.where((m) => m.id == me?.id).firstOrNull ?? me)?.isOwner ?? false;

  /// Excuses [from]..[to] for [vehicleId]. Returns the database's answer:
  /// status ok (with excused and skipped counts), not_owner, daily_only, not_on_plan, invalid or not_found.
  Future<Map<String, dynamic>> excuseDays(
    String vehicleId, {
    required DateTime from,
    required DateTime to,
    required ExcuseReason reason,
    ExcuseKind kind = ExcuseKind.forgiven,
    String? note,
  }) async {
    final res = await client.rpc(
      'excuse_days',
      params: {
        'p_vehicle_id': vehicleId,
        'p_from': isoDate(from),
        'p_to': isoDate(to),
        'p_reason': reason.db,
        'p_kind': kind.db,
        'p_note': (note ?? '').trim().isEmpty ? null : note!.trim(),
      },
    );
    await load();
    return (res as Map).cast<String, dynamic>();
  }

  /// Undoes one excused day: it owes its amount again. Returns ok, not_owner or not_found.
  Future<String> undoExcuse(String excuseId) async {
    final res = await client.rpc('undo_excuse', params: {'p_excuse_id': excuseId});
    await load();
    return (res as Map)['status'] as String? ?? 'unknown';
  }

  /// Adds a bike with its first driver (a new one, or [existingDriverId]), or
  /// saves a bike's plate and terms. A driver changes only through
  /// [changeDriver] and [updateDriver].
  Future<void> saveVehicle(VehicleDraft d, {String? id, String? existingDriverId}) async {
    try {
      if (id == null) {
        final res = (await client.rpc('add_vehicle', params: d.addParams(existingDriverId)) as Map)
            .cast<String, dynamic>();
        switch (res['status']) {
          case 'ok':
            break;
          case 'plate_taken':
            throw SaveError('Another vehicle already has the plate ${d.plate.toUpperCase()}.');
          case 'driver_busy':
            throw SaveError(
              res['plate'] == null
                  ? 'That driver already drives another bike.'
                  : 'That driver drives ${res['plate']}. An owner can move him with Change driver on that bike.',
            );
          case 'not_owner':
            throw SaveError('Only an owner can set an ownership plan.');
          default:
            throw SaveError('Couldn\'t add the vehicle (${res['status']}).');
        }
      } else {
        await client.from('vehicles').update(d.termsRow()).eq('id', id);
      }
    } on PostgrestException catch (e) {
      if (e.code == '23505') throw SaveError('Another vehicle already has the plate ${d.plate.toUpperCase()}.');
      rethrow;
    }
    await load();
  }

  // ---- Drivers (0.11.0) ----

  Driver? driver(String? id) => drivers.where((d) => d.id == id).firstOrNull;

  /// Every driver a bike had, oldest first.
  List<Assignment> assignmentsOfVehicle(String vehicleId) => [
    for (final a in assignments)
      if (a.vehicleId == vehicleId) a,
  ];

  /// Every bike a driver drove, oldest first.
  List<Assignment> assignmentsOfDriver(String driverId) => [
    for (final a in assignments)
      if (a.driverId == driverId) a,
  ];

  /// The bike's driver now (or the one starting soon). Null: no driver.
  Assignment? currentAssignment(String vehicleId) {
    final list = assignmentsOfVehicle(vehicleId).where((a) => !a.ended).toList();
    return list.where((a) => a.state == AssignmentState.current).firstOrNull ?? list.firstOrNull;
  }

  /// Drivers known by this phone number, a MoMo name or the same name.
  Future<List<DriverMatch>> driverMatches({String? phone, List<String>? usernames, String? name}) async {
    final res = await client.rpc(
      'driver_matches',
      params: {'p_phone': phone, 'p_usernames': usernames, 'p_name': name},
    );
    return [for (final r in (res as List?) ?? const []) DriverMatch.fromRow((r as Map).cast<String, dynamic>())];
  }

  /// Owners: a new driver for [vehicleId] from [start] (a new person, or
  /// [driverId], who leaves his bike if he drives one). Returns the database's
  /// answer: status ok, not_owner, not_found, invalid, too_early (earliest),
  /// same_driver, driver_busy (plate) or overlap.
  Future<Map<String, dynamic>> changeDriver(
    String vehicleId, {
    required DateTime start,
    String? driverId,
    String? name,
    String? phone,
    List<String>? usernames,
    int? amount,
    Frequency? frequency,
    DateTime? firstDueDate,
    List<int>? restWeekdays,
  }) async {
    final res = await client.rpc(
      'change_driver',
      params: {
        'p_vehicle_id': vehicleId,
        'p_start': isoDate(start),
        'p_driver_id': driverId,
        'p_name': name?.trim(),
        'p_phone': phone?.trim(),
        'p_usernames': usernames,
        'p_amount': amount,
        'p_frequency': frequency?.name,
        'p_first_due_date': firstDueDate == null ? null : isoDate(firstDueDate),
        'p_rest_weekdays': restWeekdays,
      },
    );
    await load();
    return (res as Map).cast<String, dynamic>();
  }

  /// Owners: the bike has no driver after [lastDay]. Returns ok, not_owner, not_found or invalid.
  Future<String> endAssignment(String vehicleId, DateTime lastDay) async {
    final res = await client.rpc('end_assignment', params: {'p_vehicle_id': vehicleId, 'p_last_day': isoDate(lastDay)});
    await load();
    return (res as Map)['status'] as String? ?? 'unknown';
  }

  /// Owners: a driver's name, phone and MoMo names. Returns ok, not_owner, not_found or invalid.
  Future<String> updateDriver(
    String driverId, {
    required String name,
    required String phone,
    required List<String> usernames,
  }) async {
    final res = await client.rpc(
      'update_driver',
      params: {'p_driver_id': driverId, 'p_name': name.trim(), 'p_phone': phone.trim(), 'p_usernames': usernames},
    );
    await load();
    return (res as Map)['status'] as String? ?? 'unknown';
  }

  /// Unpaid days of one assignment, oldest first (to pick days to write off).
  Future<List<DueRow>> unpaidDays(String assignmentId) async {
    final rows = await client
        .from('v_dues')
        .select()
        .eq('assignment_id', assignmentId)
        .inFilter('status', _openStatuses)
        .order('due_date', ascending: true);
    return rows.map(DueRow.fromRow).toList();
  }

  /// Owners: writes off [days] of an ended assignment. Returns the database's
  /// answer: status ok (days, amount), not_owner, not_found, not_ended, invalid or nothing_owed.
  Future<Map<String, dynamic>> writeOffDays(String assignmentId, List<DateTime> days, String reason) async {
    final res = await client.rpc(
      'write_off_days',
      params: {
        'p_assignment_id': assignmentId,
        'p_days': [for (final d in days) isoDate(d)],
        'p_reason': reason.trim(),
      },
    );
    await load();
    return (res as Map).cast<String, dynamic>();
  }

  Future<List<WriteOff>> writeOffs(String assignmentId) async {
    final rows = await client
        .from('write_offs')
        .select(WriteOff.columns)
        .eq('assignment_id', assignmentId)
        .order('created_at', ascending: false);
    return rows.map(WriteOff.fromRow).toList();
  }

  /// Owners: the written-off days are owed again. Returns ok, not_owner or not_found.
  Future<String> undoWriteOff(String writeOffId) async {
    final res = await client.rpc('undo_write_off', params: {'p_write_off_id': writeOffId});
    await load();
    return (res as Map)['status'] as String? ?? 'unknown';
  }

  /// A driver's payments on every bike he drove, newest first.
  Future<List<PaymentRow>> driverPayments(String driverId) async {
    final ids = [for (final a in assignmentsOfDriver(driverId)) a.id];
    if (ids.isEmpty) return const [];
    final rows = await client
        .from('payments')
        .select(PaymentRow.columns)
        .inFilter('assignment_id', ids)
        .isFilter('deleted_at', null)
        .order('paid_at', ascending: false)
        .limit(100);
    return rows.map(PaymentRow.fromRow).toList();
  }

  /// Every payment received on the Kigali [day] (the Payments page), with the
  /// days it paid. Payments on deleted bikes are dropped by the page, as Home does.
  Future<List<DayPayment>> paymentsOnDay(DateTime day) async {
    // Kigali midnight is 22:00 UTC the day before.
    final from = DateTime.utc(day.year, day.month, day.day).subtract(const Duration(hours: 2));
    final rows = await client
        .from('payments')
        .select(DayPayment.columns)
        .isFilter('deleted_at', null)
        .gte('paid_at', from.toIso8601String())
        .lt('paid_at', from.add(const Duration(days: 1)).toIso8601String())
        .order('paid_at', ascending: false)
        .limit(1000);
    return rows.map(DayPayment.fromRow).toList();
  }

  /// "Count for an earlier bike": the payment pays that assignment's unpaid
  /// days first (the same driver's), oldest first. Null: back to automatic.
  Future<void> setPaymentForAssignment(String paymentId, String? assignmentId) async {
    await client
        .from('payments')
        .update({'for_assignment_id': assignmentId, 'for_date': null, 'for_arrears': false})
        .eq('id', paymentId);
    await load();
  }

  static const _openStatuses = ['open', 'partial_open', 'partial', 'unpaid'];

  Future<void> setActive(Vehicle v, bool active) async {
    // Show the change straight away; the reload confirms it.
    vehicles = [
      for (final x in vehicles) x.id == v.id ? Vehicle.fromRow({..._rowOf(x), 'is_active': active}) : x,
    ];
    notifyListeners();
    await client.from('vehicles').update({'is_active': active}).eq('id', v.id);
    await load();
  }

  /// For a vehicle added by mistake: it leaves the list, reports and held
  /// money, with its payments. Switching it off is how to pause one.
  Future<void> deleteVehicle(Vehicle v) async {
    await client
        .from('vehicles')
        .update({'deleted_at': DateTime.now().toUtc().toIso8601String(), 'is_active': false})
        .eq('id', v.id);
    await load();
  }

  /// Calendar dues between [from] and [to], unpaid dues, and recent payments.
  Future<VehicleHistory> history(String vehicleId, {required DateTime from, required DateTime to}) async {
    final results = await Future.wait([
      client
          .from('v_dues')
          .select()
          .eq('vehicle_id', vehicleId)
          .gte('due_date', isoDate(from))
          .lte('due_date', isoDate(to)),
      client
          .from('v_dues')
          .select()
          .eq('vehicle_id', vehicleId)
          .inFilter('status', ['open', 'partial_open', 'partial', 'unpaid'])
          .order('due_date', ascending: true),
      client
          .from('payments')
          .select(PaymentRow.columns)
          .eq('vehicle_id', vehicleId)
          .isFilter('deleted_at', null)
          .order('paid_at', ascending: false)
          .limit(60),
      client
          .from('excused_days')
          .select(ExcusedDay.columns)
          .eq('vehicle_id', vehicleId)
          .order('created_at', ascending: false)
          .limit(200),
    ]);
    return VehicleHistory(
      dues: {for (final r in results[0] as List) parseDate(r['due_date'] as String): DueRow.fromRow(r)},
      open: (results[1] as List).map((r) => DueRow.fromRow(r)).toList(),
      payments: (results[2] as List).map((r) => PaymentRow.fromRow(r)).toList(),
      excuses: (results[3] as List).map((r) => ExcusedDay.fromRow(r)).toList(),
    );
  }

  /// Unpaid dues of one driver's time on a bike, by date (for the payment
  /// preview): [assignmentId], else the bike's current driver.
  Future<List<DueRow>> openDues(String vehicleId, {String? assignmentId}) async {
    final a = assignmentId ?? currentAssignment(vehicleId)?.id;
    var q = client.from('v_dues').select().eq('vehicle_id', vehicleId).inFilter('status', _openStatuses);
    if (a != null) q = q.eq('assignment_id', a);
    final rows = await q.order('due_date', ascending: true);
    return rows.map(DueRow.fromRow).toList();
  }

  /// A cash (or other non-MoMo) payment. MoMo payments only come from Readers.
  Future<void> recordPayment({
    required String vehicleId,
    required int amount,
    required DateTime paidAt,
    required PaymentSource source,
    String? heldById,
    String? note,
    String? txId,
    String? assignmentId,
  }) async {
    assert(source != PaymentSource.momo);
    final tx = (txId ?? '').trim();
    try {
      await client.from('payments').insert({
        'vehicle_id': vehicleId,
        // A former driver's payment: for his time on this bike, not the driver there now.
        'assignment_id': ?assignmentId,
        'amount': amount,
        'paid_at': paidAt.toUtc().toIso8601String(),
        'source': source.name,
        'held_by_member_id': heldById,
        'note': (note ?? '').trim().isEmpty ? null : note!.trim(),
        // The MoMo FT Id, if this is MoMo money typed in by hand: the Reader then skips its SMS.
        'tx_id': tx.isEmpty ? null : tx,
      });
    } on PostgrestException catch (e) {
      if (e.code == '23505') throw SaveError('A payment with FT Id $tx is already recorded.');
      rethrow;
    }
    await load();
  }

  /// Makes a payment count for [day] first (null: back to automatic). The
  /// database places it again, with every later payment of that vehicle.
  Future<void> setPaymentDay(String paymentId, DateTime? day) async {
    await client
        .from('payments')
        .update({'for_date': day == null ? null : isoDate(day), 'for_arrears': false, 'for_assignment_id': null})
        .eq('id', paymentId);
    await load();
  }

  /// "Count for arrears": the payment pays the oldest day that was arrears when it was sent, first.
  Future<void> setPaymentForArrears(String paymentId) async {
    await client
        .from('payments')
        .update({'for_date': null, 'for_arrears': true, 'for_assignment_id': null})
        .eq('id', paymentId);
    await load();
  }

  /// Removes a payment recorded by mistake. The days it paid become open again.
  Future<void> removePayment(String paymentId) async {
    await client.from('payments').update({'deleted_at': DateTime.now().toUtc().toIso8601String()}).eq('id', paymentId);
    await load();
  }

  String memberName(String? id) => members.where((m) => m.id == id).map((m) => m.name).firstOrNull ?? 'someone';

  // ---- Reports ----

  /// Dues, payments and deposits from [from] to [to] (Kigali dates), and every
  /// vehicle that isn't deleted (switched-off ones included).
  Future<ReportData> reportData(DateTime from, DateTime to) async {
    final fromIso = isoDate(from), toIso = isoDate(to);
    // Kigali midnight at both ends, as UTC instants.
    final start = DateTime.utc(from.year, from.month, from.day).subtract(const Duration(hours: 2));
    final end = DateTime.utc(to.year, to.month, to.day + 1).subtract(const Duration(hours: 2));
    final results = await Future.wait<List<Map<String, dynamic>>>([
      client.from('vehicles').select(ReportVehicle.columns).isFilter('deleted_at', null),
      _allPages(
        (a, b) => client
            .from('v_dues')
            .select(ReportDue.columns)
            .gte('due_date', fromIso)
            .lte('due_date', toIso)
            .order('due_date')
            .order('vehicle_id')
            .range(a, b),
      ),
      _allPages(
        (a, b) => client
            .from('payments')
            .select('id, ${ReportPayment.columns}')
            .isFilter('deleted_at', null)
            .gte('paid_at', start.toIso8601String())
            .lt('paid_at', end.toIso8601String())
            .order('paid_at')
            .order('id')
            .range(a, b),
      ),
      _allPages(
        (a, b) => client
            .from('deposits')
            .select(Deposit.columns)
            .isFilter('deleted_at', null)
            .gte('deposited_on', fromIso)
            .lte('deposited_on', toIso)
            .order('deposited_on', ascending: false)
            .order('id')
            .range(a, b),
      ),
    ]);
    return ReportData(
      vehicles: results[0].map(ReportVehicle.fromRow).toList(),
      dues: results[1].map(ReportDue.fromRow).toList(),
      payments: results[2].map(ReportPayment.fromRow).toList(),
      deposits: results[3].map(Deposit.fromRow).toList(),
    );
  }

  /// The server returns at most 1,000 rows per request; a year of days for
  /// three bikes is more than that.
  Future<List<Map<String, dynamic>>> _allPages(
    Future<List<Map<String, dynamic>>> Function(int from, int to) page,
  ) async {
    const size = 1000;
    final all = <Map<String, dynamic>>[];
    for (var i = 0; ; i += size) {
      final rows = await page(i, i + size - 1);
      all.addAll(rows);
      if (rows.length < size) return all;
    }
  }

  // ---- Reader ----

  Device? get myDevice => devices.where((d) => d.id == deviceId).firstOrNull;

  /// Every MoMo username of the team's vehicles: the only senders a Reader uploads.
  /// MoMo names of drivers with a bike now (or soon). Former drivers' SMS go to Needs review.
  List<String> get allUsernames => drivers.isEmpty
      ? {for (final v in vehicles) ...v.momoUsernames}.toList()
      : {
          for (final d in drivers)
            if (!d.isFormer) ...d.momoUsernames,
        }.toList();

  /// Former drivers who still owe: their payments are checked by hand.
  List<Driver> get formerDriversOwing => [
    for (final d in drivers)
      if (d.isFormer && d.owed > 0) d,
  ];

  /// Every bike's rate (per day, week or month), for the Reader's "looks like a driver" check.
  List<int> get allRates => {
    for (final v in vehicles)
      if (v.amount > 0) v.amount,
  }.toList();

  /// Saves the message format (reusing an identical one) and returns its id.
  Future<String> saveTemplate({required String sender, required String pattern, required String sample}) async {
    final existing = await client
        .from('sms_templates')
        .select('id')
        .eq('sender', sender)
        .eq('pattern', pattern)
        .limit(1);
    if (existing.isNotEmpty) return existing.first['id'] as String;
    final row = await client
        .from('sms_templates')
        .insert({'sender': sender, 'pattern': pattern, 'sample': sample, 'created_by_member_id': me?.id})
        .select('id')
        .single();
    return row['id'] as String;
  }

  /// Makes this phone a Reader and returns its key (shown only once).
  Future<String> enableReader({required String sender, required String templateId}) async =>
      await client.rpc('enable_reader', params: {'p_sender': sender, 'p_template_id': templateId}) as String;

  Future<void> disableReader() async {
    await client.rpc('disable_reader');
    await load();
  }

  // ---- Deposits ----

  /// Money collected that no one has deposited yet.
  int get notYetDeposited => balances.fold(0, (t, b) => t + b.held);

  int heldBy(String? memberId) => balances.where((b) => b.memberId == memberId).map((b) => b.held).firstOrNull ?? 0;

  Future<List<Deposit>> deposits({int limit = 200}) async {
    final rows = await client
        .from('deposits')
        .select(Deposit.columns)
        .isFilter('deleted_at', null)
        .order('deposited_on', ascending: false)
        .order('created_at', ascending: false)
        .limit(limit);
    return rows.map(Deposit.fromRow).toList();
  }

  Future<void> recordDeposit({
    required String memberId,
    required int amount,
    required int fee,
    required DateTime depositedOn,
    String? reference,
    String? note,
  }) async {
    String? clean(String? s) => (s ?? '').trim().isEmpty ? null : s!.trim();
    await client.from('deposits').insert({
      'member_id': memberId,
      'amount': amount,
      'fee': fee,
      'deposited_on': isoDate(depositedOn),
      'reference': clean(reference),
      'note': clean(note),
    });
    await load();
  }

  /// Removes a deposit recorded by mistake. The money counts as held again.
  Future<void> removeDeposit(String id) async {
    await client.from('deposits').update({'deleted_at': DateTime.now().toUtc().toIso8601String()}).eq('id', id);
    await load();
  }

  /// Any member's MoMo number (Settings → Team).
  Future<void> setMomoNumber(String memberId, String number) async {
    final n = number.trim();
    await client.from('members').update({'momo_number': n.isEmpty ? null : n}).eq('id', memberId);
    if (memberId == me?.id) me = Member(id: memberId, name: me!.name, momoNumber: n.isEmpty ? null : n);
    await load();
  }

  Future<void> setMyMomoNumber(String number) async {
    final id = me?.id;
    if (id == null) return;
    await client.from('members').update({'momo_number': number.trim().isEmpty ? null : number.trim()}).eq('id', id);
    me = Member(id: id, name: me!.name, momoNumber: number.trim().isEmpty ? null : number.trim());
  }

  /// Uploads one payment found during setup.
  Future<IngestResult> importPayment(CatchUpItem item) async => IngestResult.fromJson(
    await client.rpc(
          'ingest_momo_payment',
          params: {
            'p_amount': item.payment.amount,
            'p_paid_at': item.paidAt.toUtc().toIso8601String(),
            'p_sender_name': item.payment.name,
            'p_sender_phone': item.payment.phone,
            'p_tx_id': item.payment.txId,
          },
        )
        as Map<String, dynamic>,
  );

  /// Uploads a payment someone typed in from an SMS the Reader couldn't read,
  /// for the bike they picked. [addUsername] also saves [senderName] as one of
  /// the bike's MoMo usernames, so its next SMS is matched by itself.
  Future<IngestResult> ingestReviewed({
    String? vehicleId,
    String? driverId,
    required int amount,
    required DateTime paidAt,
    required String senderName,
    String? senderPhone,
    required String txId,
    bool addUsername = false,
  }) async {
    final res = IngestResult.fromJson(
      await client.rpc(
            'ingest_reviewed_payment',
            params: {
              'p_vehicle_id': vehicleId,
              'p_amount': amount,
              'p_paid_at': paidAt.toUtc().toIso8601String(),
              'p_sender_name': senderName.trim(),
              'p_sender_phone': (senderPhone ?? '').trim().isEmpty ? null : senderPhone!.trim(),
              'p_tx_id': txId.trim(),
              'p_add_username': addUsername,
              'p_driver_id': ?driverId,
            },
          )
          as Map<String, dynamic>,
    );
    await load();
    return res;
  }

  /// "Both are real": clears a Maybe counted twice alert without removing either payment.
  Future<void> keepBothPayments(String alertId) async {
    await client.rpc('keep_both_payments', params: {'p_alert_id': alertId});
    await load();
  }

  // ---- Alerts ----

  /// When the open alerts of the last two days were created.
  List<DateTime> _recentOpenAlerts = const [];

  /// The bell counts open alerts this phone hasn't seen in the list yet.
  int get _unseenCount {
    final seen = AppPrefs.alertsSeenAt;
    return seen == null ? _recentOpenAlerts.length : _recentOpenAlerts.where((t) => t.isAfter(seen)).length;
  }

  /// The Alerts list was opened and showed alerts up to [newest].
  void markAlertsSeen(DateTime newest) {
    final seen = AppPrefs.alertsSeenAt;
    if (seen != null && !newest.isAfter(seen)) return;
    AppPrefs.alertsSeenAt = newest;
    final unseen = _unseenCount;
    if (openAlerts != unseen) {
      openAlerts = unseen;
      notifyListeners();
    }
  }

  Vehicle? vehicleById(String? id) => vehicles.where((v) => v.id == id).firstOrNull;

  Future<List<AlertItem>> alerts({int limit = 100}) async {
    final rows = await client
        .from('alerts')
        .select(AlertItem.columns)
        .order('created_at', ascending: false)
        .limit(limit);
    return rows.map(AlertItem.fromRow).toList();
  }

  Future<AlertItem?> alert(String id) async {
    final row = await client.from('alerts').select(AlertItem.columns).eq('id', id).maybeSingle();
    return row == null ? null : AlertItem.fromRow(row);
  }

  /// Tells the database where to send this phone's notifications. Cheap to
  /// repeat: the server only writes when the token changed.
  Future<void> registerPush() async {
    if (me == null) return;
    final token = await PushService.token();
    if (token == null) return;
    try {
      await client.rpc('register_push', params: {'p_token': token, 'p_platform': 'android'});
    } catch (e) {
      debugPrint('register_push failed: $e');
    }
  }

  /// One notification to every phone. Returns (set up on the server, phones that can receive).
  Future<(bool, int)> sendTestPush() async {
    final res = await client.rpc('send_test_push') as Map<String, dynamic>;
    return (res['ready'] == true, (res['phones'] as num?)?.toInt() ?? 0);
  }

  Future<void> updateSettings(Map<String, dynamic> values) async {
    await client.from('settings').update(values).eq('id', true);
    await load();
  }

  Future<void> saveMessageTemplate(MessageTemplate t) async {
    await client
        .from('message_templates')
        .update({'english': t.english.trim(), 'kinyarwanda': t.kinyarwanda.trim()})
        .eq('kind', t.kind.name);
    await load();
  }

  Map<String, dynamic> _rowOf(Vehicle v) => {
    'id': v.id,
    'driver_name': v.driverName,
    'plate': v.plate,
    'phone': v.phone,
    'momo_usernames': v.momoUsernames,
    'amount': v.amount,
    'frequency': v.frequency.name,
    'first_due_date': v.firstDueDate == null ? null : isoDate(v.firstDueDate!),
    'rest_weekdays': v.restWeekdays,
    'start_date': isoDate(v.startDate),
    'is_active': v.isActive,
    'on_ownership_plan': v.onOwnershipPlan,
  };

  @override
  void dispose() {
    manager.dispose();
    _debounce?.cancel();
    _channel?.unsubscribe();
    super.dispose();
  }
}

class VehicleDraft {
  VehicleDraft({
    required this.driverName,
    required this.plate,
    required this.phone,
    required this.momoUsernames,
    required this.amount,
    required this.frequency,
    required this.firstDueDate,
    required this.restWeekdays,
    required this.startDate,
    required this.isActive,
    this.onOwnershipPlan,
  });

  final String driverName;
  final String plate;
  final String phone;
  final List<String> momoUsernames;
  final int amount;
  final Frequency frequency;
  final DateTime? firstDueDate;
  final List<int> restWeekdays;
  final DateTime startDate;
  final bool isActive;

  /// Null: leave as it is.
  final bool? onOwnershipPlan;

  /// add_vehicle's parameters: with [driverId], that known driver instead of a new one.
  Map<String, dynamic> addParams(String? driverId) => {
    'p_plate': plate,
    'p_start': isoDate(startDate),
    'p_amount': amount,
    'p_frequency': frequency.name,
    'p_first_due_date': frequency == Frequency.daily || firstDueDate == null ? null : isoDate(firstDueDate!),
    'p_rest_weekdays': frequency == Frequency.daily ? restWeekdays : <int>[],
    'p_on_ownership_plan': onOwnershipPlan ?? false,
    'p_driver_id': driverId,
    'p_name': driverId == null ? driverName : null,
    'p_phone': driverId == null ? phone : null,
    'p_usernames': driverId == null ? momoUsernames : null,
  };

  /// The bike's plate and terms (they go to its current driver's assignment).
  Map<String, dynamic> termsRow() => {
    'plate': plate,
    'amount': amount,
    'frequency': frequency.name,
    'first_due_date': frequency == Frequency.daily || firstDueDate == null ? null : isoDate(firstDueDate!),
    'rest_weekdays': frequency == Frequency.daily ? restWeekdays : <int>[],
    'start_date': isoDate(startDate),
    'is_active': isActive,
    // Only sent when the owner set it (the database refuses it from anyone else).
    'on_ownership_plan': ?onOwnershipPlan,
  };
}

class JoinError implements Exception {
  JoinError(this.code);
  final String code;
}

/// What the server did with an uploaded MoMo payment.
class IngestResult {
  const IngestResult(this.status, {this.possibleDuplicate = false});

  /// inserted, duplicate, unmatched, ambiguous, before_start, invalid, not_a_member,
  /// not_owner (adding a MoMo name) or needs_review (a former driver's name).
  final String status;

  /// It was stored, but looks like a payment already typed in by hand ("Maybe counted twice").
  final bool possibleDuplicate;

  bool get inserted => status == 'inserted';

  factory IngestResult.fromJson(Map<String, dynamic> j) =>
      IngestResult(j['status'] as String? ?? 'unknown', possibleDuplicate: j['possible_duplicate'] != null);
}

class SaveError implements Exception {
  SaveError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Plain-language messages for join_team / team_members error codes.
String joinErrorMessage(String code) => switch (code) {
  'wrong_team_code' => 'That team code isn\'t right. Check it with a team member.',
  'name_taken' => 'Someone on the team already uses that name. If it\'s you, choose "I\'ve joined before".',
  'name_required' => 'Enter your name.',
  'too_many_attempts' => 'Too many wrong codes. Wait an hour, then try again.',
  'team_code_not_set' => 'The team code hasn\'t been set up yet.',
  'member_not_found' => 'That name is no longer on the team.',
  'approval_needed' => 'An owner has to approve this phone. Ask them to open Settings → Team.',
  'request_pending_elsewhere' => 'Another phone is already waiting to sign in with that name. Ask an owner.',
  'name_pending' => 'Another new phone is already waiting to join with that name. Ask an owner.',
  'rejected' => 'An owner turned this phone down. Ask them if it was a mistake.',
  'expired' => 'Nobody approved this phone within a day. Try again, and tell an owner.',
  _ => 'Something went wrong. Check your connection and try again.',
};

/// A phone on the team (team_phones()).
class TeamPhone {
  const TeamPhone({
    required this.id,
    required this.memberId,
    required this.isReader,
    required this.thisPhone,
    required this.createdAt,
    this.lastSeen,
    this.readerPaused = false,
    this.readerAllowed = false,
  });
  final String id;
  final String memberId;
  final bool isReader;
  final bool thisPhone;
  final DateTime createdAt;
  final DateTime? lastSeen;

  /// Its person was made a manager, so its Reader stopped; payments wait on the phone.
  final bool readerPaused;

  /// An owner let its Reader run although its person is a manager.
  final bool readerAllowed;

  factory TeamPhone.fromJson(Map<String, dynamic> j) => TeamPhone(
    id: j['id'] as String,
    memberId: j['member_id'] as String,
    isReader: j['is_reader'] as bool? ?? false,
    thisPhone: j['this_phone'] as bool? ?? false,
    readerPaused: j['reader_paused_at'] != null,
    readerAllowed: j['reader_allowed_at'] != null,
    createdAt: DateTime.parse(j['created_at'] as String),
    lastSeen: [
      j['last_checked_at'],
      j['updated_at'],
    ].whereType<String>().map(DateTime.parse).fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a),
  );
}

/// An open request waiting for an owner (team_requests).
class TeamRequest {
  const TeamRequest({
    required this.id,
    required this.kind,
    required this.createdAt,
    required this.expiresAt,
    this.memberId,
    this.newName,
    this.requestedBy,
    this.newRole,
  });
  final String id;

  /// join (a new phone, "I'm new", as newName), link (a new phone asks to sign
  /// in as memberId), demote or remove (an owner asks).
  final String kind;

  /// Null for join (no member until it is approved).
  final String? memberId;
  final String? newName;
  final String? requestedBy;
  final String? newRole;
  final DateTime createdAt;
  final DateTime expiresAt;

  factory TeamRequest.fromJson(Map<String, dynamic> j) => TeamRequest(
    id: j['id'] as String,
    kind: j['kind'] as String,
    memberId: j['member_id'] as String?,
    newName: j['new_name'] as String?,
    requestedBy: j['requested_by'] as String?,
    newRole: j['new_role'] as String?,
    createdAt: DateTime.parse(j['created_at'] as String),
    expiresAt: DateTime.parse(j['expires_at'] as String),
  );
}

/// A website account (web_accounts()): a Gmail address an owner let sign in to the website.
class WebAccount {
  const WebAccount({
    required this.userId,
    required this.email,
    required this.memberId,
    required this.name,
    required this.role,
    required this.createdAt,
    required this.signedIn,
    this.memberRemoved = false,
    this.disabledAt,
    this.lastUsedAt,
  });
  final String userId;
  final String email;
  final String memberId;
  final String name;
  final String role;
  final bool memberRemoved;
  final DateTime createdAt;
  final DateTime? disabledAt;

  /// The last sign-in or use of any of its sessions.
  final DateTime? lastUsedAt;

  /// Has a session used in the last 7 days.
  final bool signedIn;

  bool get disabled => disabledAt != null;

  factory WebAccount.fromJson(Map<String, dynamic> j) => WebAccount(
    userId: j['user_id'] as String,
    email: j['email'] as String? ?? '',
    memberId: j['member_id'] as String,
    name: j['name'] as String? ?? '',
    role: j['role'] as String? ?? 'manager',
    memberRemoved: j['member_removed'] as bool? ?? false,
    createdAt: DateTime.parse(j['created_at'] as String),
    disabledAt: j['disabled_at'] == null ? null : DateTime.parse(j['disabled_at'] as String),
    lastUsedAt: j['last_used_at'] == null ? null : DateTime.parse(j['last_used_at'] as String),
    signedIn: j['signed_in'] as bool? ?? false,
  );
}

/// One line of the team log.
class TeamLogEntry {
  const TeamLogEntry({required this.at, required this.action, this.actor, this.memberId, this.detail});
  final DateTime at;
  final String action;
  final String? actor;
  final String? memberId;
  final String? detail;

  factory TeamLogEntry.fromJson(Map<String, dynamic> j) => TeamLogEntry(
    at: DateTime.parse(j['at'] as String),
    action: j['action'] as String,
    actor: j['actor'] as String?,
    memberId: j['member_id'] as String?,
    detail: j['detail'] as String?,
  );
}
