// Wording and rules for Settings → Team (owners). The database decides; this
// only says it in plain words and hides buttons that would be refused.
import '../format.dart';
import 'repo.dart';

const roleLabels = {'owner': 'Owner', 'member': 'Member', 'manager': 'Manager'};

String roleLabel(String role) => roleLabels[role] ?? role;

/// "A new phone wants to sign in as Kevin", "Aline asks to make Bob a member".
String requestText(TeamRequest r, String Function(String? id) name) => switch (r.kind) {
  'join' => 'A new phone wants to join the team as ${r.newName ?? 'someone new'}',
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
    'joined' => e.detail == 'website account' ? '$who was added for the website$by' : '$who joined the team',
    'join_requested' => 'A new phone asked to join as ${e.detail ?? 'someone new'}',
    'join_approved' => '$who joined the team (approved$by)',
    'join_rejected' => 'A new phone for ${e.detail ?? 'someone new'} was turned down$by',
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
    'reader_paused' => "$who's phone stopped reading MoMo payments (made a manager)",
    'reader_allowed' => "$who's phone may read MoMo payments again$by",
    'web_account_created' => '$who got a website account (${e.detail ?? ''})$by',
    'web_account_disabled' => "$who's website account was switched off$by",
    'web_signed_out' => '$who was signed out of the website$by',
    'web_account_enabled' => "$who's website account was turned back on$by",
    'web_account_readded' => '$who got a switched-off website account again (${e.detail ?? ''})$by',
    _ => '${e.action} · $who',
  };
  return '${shortDate(toKigali(e.at))} ${kigaliTime(e.at)} · $what';
}

/// What create-account, disable-account or a website sign-out answered, for a snackbar.
String webAccountResultText(String status) => switch (status) {
  'ok' => 'Done.',
  'email_taken' => 'That address already has an account. Use another one, or ask for help.',
  'invalid_email' => 'That doesn\'t look like an email address.',
  'name_required' => 'Enter their name.',
  'name_taken' => 'Someone on the team already uses that name (or is waiting to join with it).',
  'has_web_account' => 'They already have a website account.',
  'member_not_found' => 'That person is no longer on the team. Pull down to refresh.',
  'invalid_role' => 'Website accounts are for managers.',
  'too_many' => 'Too many new accounts this hour. Try again later.',
  'not_owner' => 'Only an owner can do this.',
  'not_found' => 'That account has already changed. Pull down to refresh.',
  'ban_failed' => 'Switched off, but finishing it failed. Try again.',
  'unban_failed' => 'Turned on, but they can\'t sign in yet. Try again.',
  'member_removed' => 'That person left the team. To use this address for someone else, add it again.',
  _ => 'Couldn\'t do that. Check your connection and try again.',
};

/// "Last used Mon 30 Nov 08:12", "Not signed in yet", "Switched off".
String webAccountStatus(WebAccount a) {
  if (a.disabled) return 'Switched off ${shortDate(toKigali(a.disabledAt!))}';
  final used = a.lastUsedAt;
  if (used == null) return 'Not signed in yet';
  final when = '${shortDate(toKigali(used))} ${kigaliTime(used)}';
  return a.signedIn ? 'Signed in · last used $when' : 'Signed out · last used $when';
}
