// Owner-only: switches a website account off for good. Its sessions end at
// once (it sees nothing from the next request), and the auth user is banned
// so it can't sign in again. The person stays on the team; to take them off,
// use Remove in Settings → Team.
//
// POST, from the phone app, with the owner's session: { user_id }
// Replies { status }:
//   200 ok   400 invalid_json   401 not_signed_in   403 not_owner / not_from_a_browser
//   404 not_found (no website account with that id)
//   502 ban_failed (switched off in the database, but the ban didn't go through: try again)
import { authAdmin, callerId, httpFor, isUuid, readRequest, Refusal, reply, rpc, serve } from "../_shared/owner_call.ts";

serve(async (req) => {
  const body = await readRequest(req);
  const caller = await callerId(req);
  if (!isUuid(body.user_id)) throw new Refusal(404, "not_found");

  // Database first: access ends even if the ban below fails.
  const off = await rpc("web_account_disable", { p_caller: caller, p_user_id: body.user_id });
  if (off.status !== "ok") throw new Refusal(httpFor(String(off.status)), String(off.status));

  const ban = await authAdmin("PUT", `users/${body.user_id}`, { ban_duration: "876000h" });
  if (ban.status !== 200) {
    console.error(`ban failed: ${ban.status} ${JSON.stringify(ban.body)}`);
    return reply(502, { status: "ban_failed" });
  }
  return reply(200, { status: "ok" });
});
