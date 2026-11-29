// Wording and rules for Settings → Team (owners). The database decides; this
// only says it in plain words and hides buttons that would be refused.
import '../format.dart';
import 'repo.dart';

const roleLabels = {'owner': 'Owner', 'member': 'Member', 'manager': 'Manager'};

String roleLabel(String role) => roleLabels[role] ?? role;

/// "A new phone wants to sign in as Kevin", "Aline asks to make Bob a member".
String requestText(TeamRequest r, String Function(String? id) name) => switch (r.kind) {
  'link' => 'A new phone wants to sign in as ${name(r.memberId)}',
  'demote' =>
    '${name(r.requestedBy)} asks to make ${name(r.memberId)} a ${roleLabel(r.newRole ?? 'member').toLowerCase()}',
  'remove' => '${name(r.requestedBy)} asks to remove ${name(r.memberId)} from the team',
  _ => r.kind,
};

/// Why this owner can't decide [r], or null if they can. Mirrors decide_team_request().
String? cannotDecide(TeamRequest r, String? myMemberId) {
  if (r.kind == 'link' && r.memberId == myMemberId) {
    return 'This phone claims to be you, so another owner has to approve it.';
  }
  if (r.requestedBy != null && r.requestedBy == myMemberId) return 'Waiting for another owner to approve.';
  return null;
}

/// What the database answered, for a snackbar.
String teamResultText(String status) => switch (status) {
  'ok' || 'approved' => 'Done.',
  'rejected' => 'Turned down.',
  'needs_approval' => 'Sent to the other owner to approve.',
  'not_allowed' => 'Another owner has to approve this.',
  'last_owner' => 'The team needs at least one owner.',
  'expired' => 'That request expired.',
  'not_owner' => 'Only an owner can do this.',
  'not_found' => 'That has already changed. Pull down to refresh.',
  _ => 'Couldn\'t do that. Check your connection and try again.',
};

/// One line of the team log, in plain words.
String teamLogText(TeamLogEntry e, String Function(String? id) name) {
  final who = name(e.memberId);
  final by = e.actor == null ? '' : ' (by ${name(e.actor)})';
  final what = switch (e.action) {
    'joined' => '$who joined the team',
    'link_requested' => 'A new phone asked to sign in as $who',
    'link_approved' => 'A new phone was approved for $who$by',
    'link_rejected' => 'A new phone for $who was turned down$by',
    'role_changed' => '$who is now ${roleLabel(e.detail ?? '').toLowerCase()}$by',
    'demote_requested' => '${name(e.actor)} asked to make $who ${roleLabel(e.detail ?? '').toLowerCase()}',
    'demote_approved' => 'Approved: $who\'s new role$by',
    'demote_rejected' => 'Turned down: $who\'s new role$by',
    'remove_requested' => '${name(e.actor)} asked to remove $who',
    'remove_approved' => 'Approved: removing $who$by',
    'remove_rejected' => 'Turned down: removing $who$by',
    'removed' => '$who was removed from the team$by',
    'signed_out' => 'A phone of $who was signed out$by',
    _ => '${e.action} · $who',
  };
  return '${shortDate(toKigali(e.at))} ${kigaliTime(e.at)} · $what';
}
