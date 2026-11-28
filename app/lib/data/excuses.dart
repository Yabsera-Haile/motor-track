import '../format.dart';

/// Why a day was excused (excused_days.reason).
enum ExcuseReason {
  sick('sick', 'Sick'),
  bikeRepair('bike_repair', 'Bike repair'),
  accident('accident', 'Accident'),
  familyEmergency('family_emergency', 'Family emergency'),
  other('other', 'Other');

  const ExcuseReason(this.db, this.label);
  final String db;
  final String label;

  static ExcuseReason fromDb(String? s) => values.firstWhere((r) => r.db == s, orElse: () => other);
}

/// forgiven: the day is simply not charged. postponed: still owed at the end
/// of the bike's ownership plan (only for bikes on one).
enum ExcuseKind {
  forgiven('forgiven', 'Forgiven'),
  postponed('postponed', 'Postponed');

  const ExcuseKind(this.db, this.label);
  final String db;
  final String label;

  static ExcuseKind fromDb(String? s) => s == 'postponed' ? postponed : forgiven;
}

/// One row of the excused-days log (live or undone).
class ExcusedDay {
  const ExcusedDay({
    required this.id,
    required this.vehicleId,
    required this.day,
    required this.kind,
    required this.reason,
    required this.createdAt,
    this.note,
    this.excusedBy,
    this.undoneAt,
    this.undoneBy,
  });

  final String id;
  final String vehicleId;
  final DateTime day;
  final ExcuseKind kind;
  final ExcuseReason reason;
  final String? note;
  final String? excusedBy;
  final DateTime createdAt;
  final DateTime? undoneAt;
  final String? undoneBy;

  bool get live => undoneAt == null;

  static const columns = 'id, vehicle_id, day, kind, reason, note, excused_by, created_at, undone_at, undone_by';

  factory ExcusedDay.fromRow(Map<String, dynamic> r) => ExcusedDay(
    id: r['id'] as String,
    vehicleId: r['vehicle_id'] as String,
    day: parseDate(r['day'] as String),
    kind: ExcuseKind.fromDb(r['kind'] as String?),
    reason: ExcuseReason.fromDb(r['reason'] as String?),
    note: r['note'] as String?,
    excusedBy: r['excused_by'] as String?,
    createdAt: DateTime.parse(r['created_at'] as String),
    undoneAt: r['undone_at'] == null ? null : DateTime.parse(r['undone_at'] as String),
    undoneBy: r['undone_by'] as String?,
  );
}

/// "Excused · Sick", or "Excused · Sick · postponed" for a postponed day.
String excuseLabel(ExcuseReason reason, ExcuseKind kind) =>
    'Excused · ${reason.label}${kind == ExcuseKind.postponed ? ' · postponed' : ''}';

/// "By Aline, Wed 18 Nov 15:02 · "Malaria" · Undone by Aline, Thu 19 Nov 09:10"
String excuseLogLine(ExcusedDay e, String Function(String? memberId) memberName) => [
  'By ${memberName(e.excusedBy)}, ${shortDate(toKigali(e.createdAt))} ${kigaliTime(e.createdAt)}',
  if ((e.note ?? '').isNotEmpty) '"${e.note}"',
  if (e.undoneAt case final u?) 'Undone by ${memberName(e.undoneBy)}, ${shortDate(toKigali(u))} ${kigaliTime(u)}',
].join(' · ');
