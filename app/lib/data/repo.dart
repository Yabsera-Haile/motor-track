import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../format.dart';
import '../prefs.dart';
import '../push/push_service.dart';
import '../reader/reader_service.dart';
import 'excuses.dart';
import 'history.dart';
import 'messages.dart';
import 'models.dart';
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
  Map<String, VehicleToday> today = const {};
  Map<String, List<DueDay>> recentDues = const {};
  List<Device> devices = const [];
  TeamSettings settings = TeamSettings.fallback;
  int openAlerts = 0;
  Map<MessageKind, MessageTemplate> messageTemplates = MessageTemplate.defaults;
  bool loaded = false;
  String? loadError;

  RealtimeChannel? _channel;
  Timer? _debounce;

  String? get deviceId => client.auth.currentUser?.id;

  /// Signs this phone in (invisibly) and finds out whether it joined the team.
  Future<Member?> start() async {
    if (client.auth.currentSession == null) {
      await client.auth.signInAnonymously();
    }
    final row = await client.from('devices').select('member_id, members(*)').eq('id', deviceId!).maybeSingle();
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

  /// Names already on the team, for "I've joined before". Throws [JoinError].
  Future<List<Member>> teamMembers(String code) async {
    final res = await client.rpc('team_members', params: {'p_code': code}) as Map<String, dynamic>;
    if (res['ok'] != true) throw JoinError(res['error'] as String? ?? 'unknown');
    return (res['members'] as List).map((m) => Member.fromRow(m as Map<String, dynamic>)).toList();
  }

  Future<void> load() async {
    final day = kigaliToday();
    try {
      final results = await Future.wait<dynamic>([
        client.from('vehicles').select().isFilter('deleted_at', null),
        client.from('v_vehicle_today').select(),
        client
            .from('v_dues')
            .select('vehicle_id, due_date, status')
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

  /// Minutes since the most recent Reader check, or null if there is no Reader.
  int? get readerMinutesAgo {
    final checks = devices.where((d) => d.isReader && d.lastCheckedAt != null).map((d) => d.lastCheckedAt!);
    if (checks.isEmpty) return null;
    final latest = checks.reduce((a, b) => a.isAfter(b) ? a : b);
    return DateTime.now().difference(latest).inMinutes;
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

  Future<void> saveVehicle(VehicleDraft d, {String? id}) async {
    final row = d.toRow();
    try {
      if (id == null) {
        await client.from('vehicles').insert(row);
      } else {
        await client.from('vehicles').update(row).eq('id', id);
      }
    } on PostgrestException catch (e) {
      if (e.code == '23505') throw SaveError('Another vehicle already has the plate ${d.plate.toUpperCase()}.');
      rethrow;
    }
    await load();
  }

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
          .select(
            'id, amount, paid_at, source, tx_id, held_by_member_id, recorded_by_member_id, note, for_date, for_arrears, '
            'allocations(amount, dues(due_date))',
          )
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

  /// Unpaid dues for one vehicle, by date (for the payment preview).
  Future<List<DueRow>> openDues(String vehicleId) async {
    final rows = await client
        .from('v_dues')
        .select()
        .eq('vehicle_id', vehicleId)
        .inFilter('status', ['open', 'partial_open', 'partial', 'unpaid'])
        .order('due_date', ascending: true);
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
  }) async {
    assert(source != PaymentSource.momo);
    final tx = (txId ?? '').trim();
    try {
      await client.from('payments').insert({
        'vehicle_id': vehicleId,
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
        .update({'for_date': day == null ? null : isoDate(day), 'for_arrears': false})
        .eq('id', paymentId);
    await load();
  }

  /// "Count for arrears": the payment pays the oldest day that was arrears when it was sent, first.
  Future<void> setPaymentForArrears(String paymentId) async {
    await client.from('payments').update({'for_date': null, 'for_arrears': true}).eq('id', paymentId);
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
  List<String> get allUsernames => {for (final v in vehicles) ...v.momoUsernames}.toList();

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
    required String vehicleId,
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

  Map<String, dynamic> toRow() => {
    'driver_name': driverName,
    'plate': plate,
    'phone': phone,
    'momo_usernames': momoUsernames,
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

  /// inserted, duplicate, unmatched, ambiguous, before_start, invalid or not_a_member.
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
  _ => 'Something went wrong. Check your connection and try again.',
};
