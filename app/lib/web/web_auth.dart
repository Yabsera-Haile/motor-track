// Signing in on the website: Google only, for accounts an owner created in
// Manage team → Website accounts. Supabase Auth refuses any other Google
// account (the before_user_created hook), and the database decides what a
// signed-in account may see (its session must be live, used in the last 7
// days, not switched off). This file only finds out which of those it is.
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/models.dart';

/// Where a browser stands.
sealed class WebAccess {
  const WebAccess();
}

/// No session (never signed in, signed out, or the session ended: Sign out
/// now, 7 days without use, or switched off). Show Sign in.
class SignedOut extends WebAccess {
  const SignedOut();
}

/// Signed in, but not a manager's website account the database lets in
/// (not invited, switched off, an owner or member). Show No access (one message for all).
class NoAccess extends WebAccess {
  const NoAccess({this.email});
  final String? email;
}

/// A manager's website account, let in.
class Allowed extends WebAccess {
  const Allowed(this.me, {this.email});
  final Member me;
  final String? email;
}

abstract class WebAuth {
  /// A refusal Supabase Auth sent back in the address after Google (not
  /// invited, switched off), read once at start.
  String? get refusal;

  /// Fires when the session starts or ends (another tab signed out, refresh failed).
  Stream<void> get changes;

  Future<WebAccess> check();
  Future<void> signIn();
  Future<void> signOut();
}

/// The error Supabase Auth put in the address after a refused Google sign-in, or null.
String? refusalIn(Uri uri) {
  final fragment = Uri.splitQueryString(uri.fragment.contains('=') ? uri.fragment : '');
  final q = {...fragment, ...uri.queryParameters};
  if (q['error'] == null && q['error_description'] == null && q['error_code'] == null) return null;
  return q['error_description'] ?? q['error_code'] ?? q['error'];
}

class SupabaseWebAuth implements WebAuth {
  SupabaseWebAuth(this.client, {this.refusal});
  final SupabaseClient client;

  @override
  final String? refusal;

  @override
  Stream<void> get changes => client.auth.onAuthStateChange
      .where((s) => s.event == AuthChangeEvent.signedIn || s.event == AuthChangeEvent.signedOut)
      .map((_) {});

  @override
  Future<WebAccess> check() async {
    if (client.auth.currentSession == null) return const SignedOut();
    var row = await _me();
    if (row == null) {
      // Nothing back: the session may have ended (Sign out now, 7 days without
      // use, switched off), or this account isn't let in. Auth knows which.
      try {
        await client.auth.refreshSession();
      } on AuthException {
        await _forget();
        return const SignedOut();
      }
      row = await _me();
    }
    final email = client.auth.currentUser?.email;
    final member = row?['members'];
    if (row == null || row['kind'] != 'web' || member is! Map || member['role'] != 'manager') {
      return NoAccess(email: email);
    }
    return Allowed(Member.fromRow(member.cast()), email: email);
  }

  Future<Map<String, dynamic>?> _me() async {
    final uid = client.auth.currentUser?.id;
    if (uid == null) return null;
    try {
      // Name the link: with a second devices -> members link the bare members(*) is refused (PGRST201).
      return await client.from('devices').select('kind, members!devices_member_id_fkey(*)').eq('id', uid).maybeSingle();
    } on PostgrestException catch (e) {
      // An expired or revoked token: treat as nothing back, so check() asks Auth.
      debugPrint('access check: ${e.code} ${e.message}');
      return null;
    }
  }

  Future<void> _forget() async {
    try {
      await client.auth.signOut(scope: SignOutScope.local);
    } catch (_) {
      // Already gone on the server; the local session is cleared either way.
    }
  }

  @override
  Future<void> signIn() => client.auth.signInWithOAuth(
    OAuthProvider.google,
    redirectTo: '${Uri.base.origin}/',
    queryParams: const {'prompt': 'select_account'},
  );

  @override
  Future<void> signOut() async {
    try {
      await client.auth.signOut();
    } catch (_) {
      await _forget();
    }
  }
}
