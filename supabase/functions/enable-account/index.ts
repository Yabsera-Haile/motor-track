// Owner-only: turns a switched-off website account back on, for the same
// person. The ban is lifted, so they can sign in with Google again (their old
// sessions ended when it was switched off).
//
// POST, from the phone app, with the owner's session: { user_id }
// Replies { status }:
//   200 ok   401 not_signed_in   403 not_owner / not_from_a_browser
//   404 not_found (no website account with that id)
//   400 invalid_role (they are an owner now: owners use the phone app)
//   409 member_removed (the person left the team: add the address again for someone)
//       / has_web_account (they have another website account on)
//   502 unban_failed (on in the database, but the ban is still on: try again)
import { authAdmin, callerId, httpFor, isUuid, readRequest, Refusal, reply, rpc, serve } from "../_shared/owner_call.ts";

serve(async (req) => {
  const body = await readRequest(req);
  const caller = await callerId(req);
  if (!isUuid(body.user_id)) throw new Refusal(404, "not_found");

  const on = await rpc("web_account_enable", { p_caller: caller, p_user_id: body.user_id });
  if (on.status !== "ok") throw new Refusal(httpFor(String(on.status)), String(on.status));

  const unban = await authAdmin("PUT", `users/${body.user_id}`, { ban_duration: "none" });
  if (unban.status !== 200) {
    console.error(`unban failed: ${unban.status} ${JSON.stringify(unban.body)}`);
    return reply(502, { status: "unban_failed" });
  }
  return reply(200, { status: "ok" });
});
