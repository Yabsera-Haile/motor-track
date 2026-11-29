// Owner-only: creates a website account (manager or member) for a Gmail
// address. The person then signs in on the website with Google, and Supabase
// links that sign-in to this account by the address.
//
// POST, from the phone app, with the owner's session:
//   { email, role: "manager" | "member", name }   a new person, or
//   { email, member_id }                           someone already on the team
//                                                  (a manager or member)
// Replies { status, ... }:
//   201 ok { user_id, email, member_id, role }
//   400 invalid_email / invalid_role / name_required / invalid_json
//   401 not_signed_in   403 not_owner / not_from_a_browser   404 member_not_found
//   409 email_taken (the address has any account already) / name_taken / has_web_account
//   429 too_many (10 an hour per owner)   500 server_error
import { authAdmin, callerId, httpFor, isUuid, readRequest, Refusal, reply, rpc, serve } from "../_shared/owner_call.ts";

serve(async (req) => {
  const body = await readRequest(req);
  const caller = await callerId(req);

  const email = body.email;
  const memberId = body.member_id ?? null;
  const name = body.name ?? null;
  const role = body.role ?? null;
  if (typeof email !== "string") throw new Refusal(400, "invalid_email");
  if (memberId !== null && !isUuid(memberId)) throw new Refusal(400, "member_not_found");
  if (name !== null && typeof name !== "string") throw new Refusal(400, "name_required");
  if (role !== null && role !== "manager" && role !== "member") throw new Refusal(400, "invalid_role");
  if (memberId === null && role === null) throw new Refusal(400, "invalid_role");

  const args = { p_caller: caller, p_email: email, p_member_id: memberId, p_name: name, p_role: role };

  // 1. Every check, before anything is created.
  const check = await rpc("web_account_check", args);
  if (check.status !== "ok") throw new Refusal(httpFor(String(check.status)), String(check.status));
  const normalised = String(check.email);

  // 2. The auth user: email already confirmed (Google confirms it again), no password.
  const created = await authAdmin("POST", "users", {
    email: normalised,
    email_confirm: true,
    app_metadata: { motor_track: "web" },
  });
  if (created.status === 422 && created.body.error_code === "email_exists") throw new Refusal(409, "email_taken");
  const userId = created.body.id;
  if (created.status !== 200 || !isUuid(userId)) {
    console.error(`createUser failed: ${created.status} ${JSON.stringify(created.body)}`);
    throw new Refusal(500, "server_error");
  }

  // 3. Link it to the team (checks again). If that fails, the auth user goes again.
  let attached: Record<string, unknown>;
  try {
    attached = await rpc("web_account_attach", { ...args, p_email: normalised, p_user_id: userId });
  } catch (e) {
    await authAdmin("DELETE", `users/${userId}`);
    throw e;
  }
  if (attached.status !== "ok") {
    await authAdmin("DELETE", `users/${userId}`);
    throw new Refusal(httpFor(String(attached.status)), String(attached.status));
  }

  return reply(201, {
    status: "ok",
    user_id: userId,
    email: normalised,
    member_id: attached.member_id,
    role: attached.role,
  });
});
