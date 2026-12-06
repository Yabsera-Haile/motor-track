import '../format.dart';

enum Frequency { daily, weekly, monthly }

class Vehicle {
  const Vehicle({
    required this.id,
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
    this.onOwnershipPlan = false,
  });

  final String id;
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

  /// The driver is buying the bike; only then can excused days be postponed.
  final bool onOwnershipPlan;

  factory Vehicle.fromRow(Map<String, dynamic> r) => Vehicle(
    id: r['id'] as String,
    driverName: r['driver_name'] as String,
    plate: r['plate'] as String,
    phone: (r['phone'] as String?) ?? '',
    momoUsernames: ((r['momo_usernames'] as List?) ?? const []).cast<String>(),
    amount: r['amount'] as int,
    frequency: Frequency.values.byName(r['frequency'] as String),
    firstDueDate: r['first_due_date'] == null ? null : parseDate(r['first_due_date'] as String),
    restWeekdays: ((r['rest_weekdays'] as List?) ?? const []).cast<int>(),
    startDate: parseDate(r['start_date'] as String),
    isActive: r['is_active'] as bool,
    onOwnershipPlan: r['on_ownership_plan'] as bool? ?? false,
  );

  /// "6,000 RWF / day · Rest day Sun"
  String get terms {
    final per = switch (frequency) {
      Frequency.daily => 'day',
      Frequency.weekly => 'week',
      Frequency.monthly => 'month',
    };
    final base = '${rwf(amount)} RWF / $per';
    if (frequency != Frequency.daily) {
      final d = firstDueDate;
      if (d == null) return base;
      return frequency == Frequency.weekly
          ? '$base · due ${weekdayShort[d.weekday - 1]}'
          : '$base · due on the ${d.day}${ordinal(d.day)}';
    }
    return '$base · ${restWeekdays.isEmpty ? 'No rest days' : restDaysLabel(restWeekdays)}';
  }

  String get periodWord => switch (frequency) {
    Frequency.daily => 'today',
    Frequency.weekly => 'this week',
    Frequency.monthly => 'this month',
  };
}

String ordinal(int n) {
  if (n % 100 >= 11 && n % 100 <= 13) return 'th';
  return switch (n % 10) {
    1 => 'st',
    2 => 'nd',
    3 => 'rd',
    _ => 'th',
  };
}

/// One row of v_vehicle_today: where a vehicle stands right now.
class VehicleToday {
  const VehicleToday({
    required this.vehicleId,
    required this.currentKind,
    required this.currentDueDate,
    required this.currentDue,
    required this.currentPaid,
    required this.sentToday,
    required this.overdue,
    required this.oldestUnpaid,
    required this.credit,
    required this.lastPaidAt,
    this.currentExcuseReason,
    this.currentExcuseKind,
    this.assignmentId,
    this.driverId,
    this.driverName,
    int? receivedToday,
  }) : receivedToday = receivedToday ?? sentToday;

  final String vehicleId;
  final String? currentKind;
  final DateTime? currentDueDate;
  final int currentDue;
  final int currentPaid;

  /// The current driver's payments received today (Kigali date).
  final int sentToday;

  /// Every payment received on this bike today, from any driver (0.12.3):
  /// Home's "Collected today" and the Payments page. Older servers: [sentToday].
  final int receivedToday;
  final int overdue;
  final DateTime? oldestUnpaid;
  final int credit;
  final DateTime? lastPaidAt;

  /// When today is excused (currentKind 'excused'): its reason and kind, as in the database.
  final String? currentExcuseReason;
  final String? currentExcuseKind;

  /// The bike's current driver (0.11.0). Null: no driver now.
  final String? assignmentId;
  final String? driverId;
  final String? driverName;
  bool get hasDriver => assignmentId != null;

  factory VehicleToday.fromRow(Map<String, dynamic> r) => VehicleToday(
    vehicleId: r['vehicle_id'] as String,
    currentKind: r['current_kind'] as String?,
    currentDueDate: r['current_due_date'] == null ? null : parseDate(r['current_due_date'] as String),
    currentDue: r['current_due'] as int,
    currentPaid: r['current_paid'] as int,
    sentToday: r['sent_today'] as int,
    overdue: r['overdue'] as int,
    oldestUnpaid: r['oldest_unpaid'] == null ? null : parseDate(r['oldest_unpaid'] as String),
    credit: r['credit'] as int,
    lastPaidAt: r['last_paid_at'] == null ? null : DateTime.parse(r['last_paid_at'] as String),
    currentExcuseReason: r['current_excuse_reason'] as String?,
    currentExcuseKind: r['current_excuse_kind'] as String?,
    assignmentId: r['assignment_id'] as String?,
    driverId: r['driver_id'] as String?,
    driverName: r['driver_name'] as String?,
    receivedToday: r['received_today'] as int?,
  );
}

/// Status of one due, as computed by v_dues.
enum DueStatus { onTime, late, partialOpen, open, partial, missed, rest, excused, writtenOff }

DueStatus dueStatusFromDb(String s) => switch (s) {
  'on_time' => DueStatus.onTime,
  'late' => DueStatus.late,
  'partial_open' => DueStatus.partialOpen,
  'open' => DueStatus.open,
  'partial' => DueStatus.partial,
  'missed' || 'unpaid' => DueStatus.missed, // 'unpaid' before 0.9.1
  'excused' => DueStatus.excused,
  'written_off' => DueStatus.writtenOff,
  _ => DueStatus.rest,
};

class DueDay {
  const DueDay({required this.vehicleId, required this.dueDate, required this.status, this.paidLaterAt});
  final String vehicleId;
  final DateTime dueDate;
  final DueStatus status;

  /// A missed day paid in full later: when (v_dues.arrears_cleared_at).
  final DateTime? paidLaterAt;

  factory DueDay.fromRow(Map<String, dynamic> r) => DueDay(
    vehicleId: r['vehicle_id'] as String,
    dueDate: parseDate(r['due_date'] as String),
    status: dueStatusFromDb(r['status'] as String),
    paidLaterAt: r['arrears_cleared_at'] == null ? null : DateTime.parse(r['arrears_cleared_at'] as String),
  );
}

/// A person who drives, or drove, one of the bikes (v_drivers, 0.11.0).
class Driver {
  const Driver({
    required this.id,
    required this.name,
    required this.phone,
    required this.momoUsernames,
    this.currentAssignmentId,
    this.currentVehicleId,
    this.currentPlate,
    this.lastAssignmentId,
    this.lastPlate,
    this.lastEndDate,
    this.owed = 0,
    this.daysOwed = 0,
    this.owedOnEnded = 0,
    this.daysOwedOnEnded = 0,
    this.credit = 0,
  });

  final String id;
  final String name;
  final String phone;
  final List<String> momoUsernames;

  /// The bike he drives now (or starts on soon). Null: a former driver.
  final String? currentAssignmentId;
  final String? currentVehicleId;
  final String? currentPlate;

  /// His most recent assignment, ended or not.
  final String? lastAssignmentId;
  final String? lastPlate;
  final DateTime? lastEndDate;

  /// Unpaid days before today, on every bike he drove, and on the ended ones only.
  final int owed;
  final int daysOwed;
  final int owedOnEnded;
  final int daysOwedOnEnded;
  final int credit;

  bool get isFormer => currentAssignmentId == null;

  static int _int(Object? v) => (v as num?)?.toInt() ?? 0;

  factory Driver.fromRow(Map<String, dynamic> r) => Driver(
    id: r['id'] as String,
    name: r['name'] as String,
    phone: (r['phone'] as String?) ?? '',
    momoUsernames: ((r['momo_usernames'] as List?) ?? const []).cast<String>(),
    currentAssignmentId: r['current_assignment_id'] as String?,
    currentVehicleId: r['current_vehicle_id'] as String?,
    currentPlate: r['current_plate'] as String?,
    lastAssignmentId: r['last_assignment_id'] as String?,
    lastPlate: r['last_plate'] as String?,
    lastEndDate: r['last_end_date'] == null ? null : parseDate(r['last_end_date'] as String),
    owed: _int(r['owed']),
    daysOwed: _int(r['days_owed']),
    owedOnEnded: _int(r['owed_on_ended']),
    daysOwedOnEnded: _int(r['days_owed_on_ended']),
    credit: _int(r['credit']),
  );
}

enum AssignmentState { current, upcoming, ended }

/// Who drove which bike when, on what terms, and its money (v_assignments, 0.11.0).
class Assignment {
  const Assignment({
    required this.id,
    required this.vehicleId,
    required this.plate,
    required this.driverId,
    required this.driverName,
    required this.startDate,
    required this.state,
    this.driverPhone = '',
    this.endDate,
    this.amount = 0,
    this.frequency = Frequency.daily,
    this.isActive = true,
    this.owed = 0,
    this.daysOwed = 0,
    this.oldestOwed,
    this.paidToDays = 0,
    this.credit = 0,
    this.expected = 0,
    this.daysDue = 0,
    this.onTime = 0,
    this.late = 0,
    this.partial = 0,
    this.missed = 0,
    this.excusedDays = 0,
    this.writtenOffDays = 0,
    this.writtenOff = 0,
  });

  final String id;
  final String vehicleId;
  final String plate;
  final String driverId;
  final String driverName;
  final String driverPhone;
  final DateTime startDate;

  /// His last day on the bike. Null: still driving it.
  final DateTime? endDate;
  final AssignmentState state;
  final int amount;
  final Frequency frequency;

  /// False: switched off.
  final bool isActive;

  /// Unpaid days before today: what, how many, the oldest.
  final int owed;
  final int daysOwed;
  final DateTime? oldestOwed;

  /// Money that reached this assignment's days (from any of his payments).
  final int paidToDays;

  /// Money of his payments here that no day used (overpaid).
  final int credit;
  final int expected;
  final int daysDue;
  final int onTime;
  final int late;
  final int partial;
  final int missed;
  final int excusedDays;
  final int writtenOffDays;
  final int writtenOff;

  /// Everything that counts for this assignment: its paid days and its credit.
  int get collected => paidToDays + credit;
  bool get ended => state == AssignmentState.ended;

  /// "27 Oct – 29 Nov", "From 7 Dec"
  String get dates =>
      endDate == null ? 'From ${shortDate(startDate)}' : '${shortDate(startDate)} – ${shortDate(endDate!)}';

  static int _int(Object? v) => (v as num?)?.toInt() ?? 0;

  factory Assignment.fromRow(Map<String, dynamic> r) => Assignment(
    id: r['id'] as String,
    vehicleId: r['vehicle_id'] as String,
    plate: r['plate'] as String,
    driverId: r['driver_id'] as String,
    driverName: r['driver_name'] as String,
    driverPhone: (r['driver_phone'] as String?) ?? '',
    startDate: parseDate(r['start_date'] as String),
    endDate: r['end_date'] == null ? null : parseDate(r['end_date'] as String),
    state: AssignmentState.values.byName(r['state'] as String? ?? 'current'),
    amount: _int(r['amount']),
    frequency: Frequency.values.byName(r['frequency'] as String? ?? 'daily'),
    isActive: r['is_active'] as bool? ?? true,
    owed: _int(r['owed']),
    daysOwed: _int(r['days_owed']),
    oldestOwed: r['oldest_owed'] == null ? null : parseDate(r['oldest_owed'] as String),
    paidToDays: _int(r['paid_to_days']),
    credit: _int(r['credit']),
    expected: _int(r['expected']),
    daysDue: _int(r['days_due']),
    onTime: _int(r['on_time']),
    late: _int(r['late']),
    partial: _int(r['partial']),
    missed: _int(r['missed']),
    excusedDays: _int(r['excused_days']),
    writtenOffDays: _int(r['written_off_days']),
    writtenOff: _int(r['written_off']),
  );
}

/// A driver already known by the phone number, a MoMo name or the name typed
/// in for a new one (driver_matches): so the same person isn't added twice.
class DriverMatch {
  const DriverMatch({
    required this.id,
    required this.name,
    this.phone = '',
    this.currentPlate,
    this.lastPlate,
    this.samePhone = false,
    this.sameNames = const [],
    this.daysOwed = 0,
  });

  final String id;
  final String name;
  final String phone;
  final String? currentPlate;
  final String? lastPlate;
  final bool samePhone;
  final List<String> sameNames;
  final int daysOwed;

  /// "Same phone number", "Same MoMo name: MUGABO", "Same name"
  String get why => [
    if (samePhone) 'same phone number',
    if (sameNames.isNotEmpty) 'same MoMo name: ${sameNames.join(', ')}',
    if (!samePhone && sameNames.isEmpty) 'same name',
  ].join(' · ');

  /// "Drives RD 101 A", "Drove RD 202 B", "No bike yet"
  String get where => currentPlate != null
      ? 'Drives $currentPlate'
      : lastPlate != null
      ? 'Drove $lastPlate'
      : 'No bike yet';

  factory DriverMatch.fromRow(Map<String, dynamic> r) => DriverMatch(
    id: r['id'] as String,
    name: r['name'] as String,
    phone: (r['phone'] as String?) ?? '',
    currentPlate: r['current_plate'] as String?,
    lastPlate: r['last_plate'] as String?,
    samePhone: r['same_phone'] as bool? ?? false,
    sameNames: ((r['same_names'] as List?) ?? const []).cast<String>(),
    daysOwed: (r['days_owed'] as num?)?.toInt() ?? 0,
  );
}

/// Days of an ended assignment an owner gave up on (undoable).
class WriteOff {
  const WriteOff({
    required this.id,
    required this.reason,
    required this.createdAt,
    required this.days,
    this.createdBy,
    this.undoneAt,
  });

  final String id;
  final String reason;
  final DateTime createdAt;
  final String? createdBy;
  final DateTime? undoneAt;

  /// Each day and what it still owed then.
  final List<(DateTime, int)> days;

  int get amount => days.fold(0, (s, d) => s + d.$2);
  bool get undone => undoneAt != null;

  static const columns = 'id, reason, created_at, created_by, undone_at, write_off_days(day, amount)';

  factory WriteOff.fromRow(Map<String, dynamic> r) => WriteOff(
    id: r['id'] as String,
    reason: r['reason'] as String,
    createdAt: DateTime.parse(r['created_at'] as String),
    createdBy: r['created_by'] as String?,
    undoneAt: r['undone_at'] == null ? null : DateTime.parse(r['undone_at'] as String),
    days: [
      for (final d in (r['write_off_days'] as List?) ?? const [])
        (parseDate(d['day'] as String), (d['amount'] as num).toInt()),
    ]..sort((a, b) => a.$1.compareTo(b.$1)),
  );
}

/// Totals over several assignments: a bike's (every driver it had) or a driver's (every bike he drove).
class AssignmentTotals {
  const AssignmentTotals(this.of);
  final List<Assignment> of;
  int get collected => of.fold(0, (s, a) => s + a.collected);
  int get expected => of.fold(0, (s, a) => s + a.expected);
  int get owed => of.fold(0, (s, a) => s + a.owed);
  int get daysOwed => of.fold(0, (s, a) => s + a.daysOwed);
  int get credit => of.fold(0, (s, a) => s + a.credit);
  int get writtenOff => of.fold(0, (s, a) => s + a.writtenOff);
}

class Member {
  const Member({required this.id, required this.name, this.momoNumber, this.role = 'member', this.removedAt});
  final String id;
  final String name;
  final String? momoNumber;

  /// owner, manager (reserved) or member.
  final String role;

  bool get isOwner => role == 'owner';

  /// Taken off the team by an owner (the name stays on their history).
  final DateTime? removedAt;
  bool get removed => removedAt != null;

  factory Member.fromRow(Map<String, dynamic> r) => Member(
    id: r['id'] as String,
    name: r['name'] as String,
    momoNumber: r['momo_number'] as String?,
    role: r['role'] as String? ?? 'member',
    removedAt: r['removed_at'] == null ? null : DateTime.parse(r['removed_at'] as String),
  );
}

/// What one member has collected and deposited (view v_member_balances).
class MemberBalance {
  const MemberBalance({
    required this.memberId,
    required this.name,
    required this.received,
    required this.deposited,
    required this.fees,
    required this.held,
  });

  final String memberId;
  final String name;
  final int received;
  final int deposited;
  final int fees;

  /// Collected minus deposited minus fees: money still with this member.
  final int held;

  factory MemberBalance.fromRow(Map<String, dynamic> r) => MemberBalance(
    memberId: r['member_id'] as String,
    name: r['name'] as String,
    received: (r['received'] as num).toInt(),
    deposited: (r['deposited'] as num).toInt(),
    fees: (r['fees'] as num).toInt(),
    held: (r['held'] as num).toInt(),
  );
}

/// One bank deposit.
class Deposit {
  const Deposit({
    required this.id,
    required this.memberId,
    required this.amount,
    required this.fee,
    required this.depositedOn,
    this.reference,
    this.note,
    this.recordedById,
  });

  final String id;
  final String memberId;
  final int amount;
  final int fee;
  final DateTime depositedOn;
  final String? reference;
  final String? note;
  final String? recordedById;

  static const columns = 'id, member_id, amount, fee, deposited_on, reference, note, recorded_by_member_id';

  factory Deposit.fromRow(Map<String, dynamic> r) => Deposit(
    id: r['id'] as String,
    memberId: r['member_id'] as String,
    amount: (r['amount'] as num).toInt(),
    fee: (r['fee'] as num).toInt(),
    depositedOn: parseDate(r['deposited_on'] as String),
    reference: r['reference'] as String?,
    note: r['note'] as String?,
    recordedById: r['recorded_by_member_id'] as String?,
  );
}

class Device {
  const Device({
    required this.id,
    required this.memberId,
    required this.isReader,
    this.lastCheckedAt,
    this.readerSender,
    this.unreadableCount = 0,
  });
  final String id;
  final String memberId;
  final bool isReader;
  final DateTime? lastCheckedAt;
  final String? readerSender;

  /// M-Money messages this Reader couldn't read (a sign the wording changed).
  final int unreadableCount;

  factory Device.fromRow(Map<String, dynamic> r) => Device(
    id: r['id'] as String,
    memberId: r['member_id'] as String,
    isReader: r['is_reader'] as bool,
    lastCheckedAt: r['last_checked_at'] == null ? null : DateTime.parse(r['last_checked_at'] as String),
    readerSender: r['reader_sender'] as String?,
    unreadableCount: (r['unreadable_count'] as int?) ?? 0,
  );
}

class TeamSettings {
  const TeamSettings({
    required this.deadline,
    required this.missedAlertOffset,
    this.overpayAlerts = true,
    this.readerSilenceHours = 6,
    this.paymentPush = true,
  });
  final String deadline; // "20:00"
  final String missedAlertOffset; // Postgres interval text, e.g. "07:00:00"
  final bool overpayAlerts;
  final int readerSilenceHours;
  final bool paymentPush;

  static const fallback = TeamSettings(deadline: '20:00', missedAlertOffset: '07:00:00');

  /// The choices for the "Day missed" time, as Postgres intervals from the end
  /// of the day. Until then a payment fills the previous day first (the grace
  /// window); then the day counts as missed and the Day missed alert is sent.
  static const missedChoices = {
    '-01:00:00': '23:00 same day',
    '00:00:00': 'Midnight',
    '03:00:00': '03:00 next day',
    '05:00:00': '05:00 next day',
    '07:00:00': '07:00 next day',
    '08:00:00': '08:00 next day',
    '10:00:00': '10:00 next day',
    '12:00:00': '12:00 next day',
    '14:00:00': '14:00 next day',
  };

  static const silenceChoices = [3, 6, 12, 24];

  String get missedLabel => missedChoices[missedAlertOffset] ?? missedAlertOffset;

  /// The Day missed time as a length after the day ends (negative: before).
  Duration get grace {
    final m = RegExp(r'^(-)?(\d+):(\d{2})').firstMatch(missedAlertOffset);
    if (m == null) return const Duration(hours: 7);
    final d = Duration(hours: int.parse(m.group(2)!), minutes: int.parse(m.group(3)!));
    return m.group(1) == null ? d : -d;
  }

  factory TeamSettings.fromRow(Map<String, dynamic> r) => TeamSettings(
    deadline: (r['deadline_time'] as String).substring(0, 5),
    missedAlertOffset: r['missed_alert_offset'] as String,
    overpayAlerts: r['overpay_alerts'] as bool? ?? true,
    readerSilenceHours: (r['reader_silence_hours'] as num?)?.toInt() ?? 6,
    paymentPush: r['payment_push'] as bool? ?? true,
  );
}

/// One row of the Alerts list.
class AlertItem {
  const AlertItem({
    required this.id,
    required this.type,
    required this.title,
    required this.body,
    required this.createdAt,
    required this.resolvedAt,
    required this.vehicleId,
    required this.data,
  });

  final String id;
  final String type;
  final String title;
  final String body;
  final DateTime createdAt;
  final DateTime? resolvedAt;
  final String? vehicleId;
  final Map<String, dynamic> data;

  static const columns = 'id, type, title, body, created_at, resolved_at, vehicle_id, data';

  /// About one driver, so "Message driver" makes sense.
  bool get aboutDriver =>
      vehicleId != null && const {'unpaid_deadline', 'short_deadline', 'missed_day', 'overpayment'}.contains(type);

  factory AlertItem.fromRow(Map<String, dynamic> r) => AlertItem(
    id: r['id'] as String,
    type: r['type'] as String,
    title: r['title'] as String,
    body: r['body'] as String,
    createdAt: DateTime.parse(r['created_at'] as String),
    resolvedAt: r['resolved_at'] == null ? null : DateTime.parse(r['resolved_at'] as String),
    vehicleId: r['vehicle_id'] as String?,
    data: (r['data'] as Map?)?.cast<String, dynamic>() ?? const {},
  );
}
