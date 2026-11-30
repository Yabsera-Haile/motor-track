// End-to-end: the real local Auth server, database and Edge Functions
// (create-account, disable-account) and the before_user_created hook.
//
//   npx supabase@3.0.0 start          (with edge-runtime; the hook is in config.toml)
//   eval "$(npx supabase@3.0.0 status -o env)"; export API_URL PUBLISHABLE_KEY SECRET_KEY
//   node --test 'supabase/tests/functions/*.test.mjs'
//
// Website users get a session through an admin magic link here; on the real
// site it comes from Google, which links to the same account by the address.
import { after, before, describe, test } from "node:test";
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";

const URL_ = (process.env.API_URL ?? "http://127.0.0.1:54321").replace(/\/+$/, "");
const PUB = process.env.PUBLISHABLE_KEY;
const SECRET = process.env.SECRET_KEY;
if (!PUB || !SECRET) throw new Error("Set API_URL, PUBLISHABLE_KEY and SECRET_KEY (supabase status -o env)");

const run = randomUUID().slice(0, 8);
const managerEmail = `e2e-mgr-${run}@example.test`;

async function call(path, { method = "POST", body, token, key = PUB, headers = {} } = {}) {
  const res = await fetch(`${URL_}${path}`, {
    method,
    headers: {
      apikey: key,
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
      ...(body !== undefined ? { "Content-Type": "application/json" } : {}),
      ...headers,
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let json = null;
  try {
    json = text ? JSON.parse(text) : null;
  } catch { /* not JSON */ }
  return { status: res.status, json, text };
}
const service = (path, opts = {}) => call(path, { ...opts, key: SECRET, headers: { Prefer: "return=representation", ...opts.headers } });
const fn = (name, body, token, headers) => call(`/functions/v1/${name}`, { body, token, headers });
const rpc = (name, token, body = {}) => call(`/rest/v1/rpc/${name}`, { body, token });
const select = (table, token) => call(`/rest/v1/${table}?select=*`, { method: "GET", token });

async function anonymousPhone() {
  const r = await call("/auth/v1/signup", { body: {} });
  assert.equal(r.status, 200, r.text);
  return { id: r.json.user.id, token: r.json.access_token };
}

/** A session for a website user (stands in for "Sign in with Google"). */
async function webSignIn(email) {
  const link = await service("/auth/v1/admin/generate_link", { body: { type: "magiclink", email } });
  if (link.status !== 200) return { ok: false, status: link.status, text: link.text };
  const v = await call("/auth/v1/verify", { body: { type: "magiclink", token_hash: link.json.hashed_token } });
  if (v.status !== 200) return { ok: false, status: v.status, text: v.text };
  return { ok: true, token: v.json.access_token, refresh: v.json.refresh_token, userId: v.json.user.id };
}

const created = { users: [], members: [] };
let owner, member, managerUserId, vehicleCount;

before(async () => {
  owner = await anonymousPhone();
  member = await anonymousPhone();
  created.users.push(owner.id, member.id);
  const m = await service("/rest/v1/members", {
    body: [{ name: `E2E Owner ${run}`, role: "owner" }, { name: `E2E Member ${run}`, role: "member" }],
  });
  assert.equal(m.status, 201, m.text);
  created.members.push(...m.json.map((x) => x.id));
  const d = await service("/rest/v1/devices", {
    body: [{ id: owner.id, member_id: m.json[0].id }, { id: member.id, member_id: m.json[1].id }],
  });
  assert.equal(d.status, 201, d.text);
  const v = await service("/rest/v1/vehicles?select=id&deleted_at=is.null", { method: "GET" });
  vehicleCount = v.json.length;
});

after(async () => {
  for (const id of created.users) await service(`/auth/v1/admin/users/${id}`, { method: "DELETE" });
  const ids = created.members.join(",");
  if (ids) {
    await service(`/rest/v1/team_log?member_id=in.(${ids})`, { method: "DELETE" });
    await service(`/rest/v1/team_log?actor=in.(${ids})`, { method: "DELETE" });
    await service(`/rest/v1/members?id=in.(${ids})`, { method: "DELETE" });
  }
});

describe("the hook: only anonymous users may sign up", () => {
  test("a new phone (anonymous) still signs up", async () => {
    const r = await call("/auth/v1/signup", { body: {} });
    assert.equal(r.status, 200);
    created.users.push(r.json.user.id);
  });
  test("email and password sign-up is refused", async () => {
    const r = await call("/auth/v1/signup", { body: { email: `e2e-self-${run}@example.test`, password: "Long-passw0rd!" } });
    assert.equal(r.status, 403, r.text);
    assert.match(r.json.msg, /invitation/);
  });
  test("email code sign-up is refused", async () => {
    const r = await call("/auth/v1/otp", { body: { email: `e2e-otp-${run}@example.test`, create_user: true } });
    assert.equal(r.status, 403, r.text);
  });
  test("a magic link for an address nobody invited makes no account", async () => {
    const r = await call("/auth/v1/magiclink", { body: { email: `e2e-nobody-${run}@example.test` } });
    assert.notEqual(r.status, 200, r.text);
  });
});

describe("create-account", () => {
  const body = () => ({ email: managerEmail, name: `E2E Web ${run}`, role: "manager" });

  test("refuses a call with no session", async () => {
    const r = await fn("create-account", body());
    assert.equal(r.status, 401);
    assert.equal(r.json.status, "not_signed_in");
  });
  test("refuses the publishable key in place of a session", async () => {
    const r = await fn("create-account", body(), PUB);
    assert.equal(r.status, 401);
  });
  test("refuses a member (only owners)", async () => {
    const r = await fn("create-account", body(), member.token);
    assert.equal(r.status, 403);
    assert.equal(r.json.status, "not_owner");
  });
  test("refuses a phone on no team", async () => {
    const stranger = await anonymousPhone();
    created.users.push(stranger.id);
    const r = await fn("create-account", body(), stranger.token);
    assert.equal(r.status, 403);
  });
  test("refuses a browser (Origin header), even an owner's", async () => {
    const r = await fn("create-account", body(), owner.token, { Origin: "https://evil.example" });
    assert.equal(r.status, 403);
    assert.equal(r.json.status, "not_from_a_browser");
  });
  test("refuses GET and a non-JSON body", async () => {
    assert.equal((await call("/functions/v1/create-account", { method: "GET", token: owner.token })).status, 405);
    const r = await fetch(`${URL_}/functions/v1/create-account`, {
      method: "POST",
      headers: { apikey: PUB, Authorization: `Bearer ${owner.token}`, "Content-Type": "text/plain" },
      body: "email=x",
    });
    assert.equal(r.status, 415);
  });
  test("refuses a bad address, an owner role, an unknown member", async () => {
    assert.equal((await fn("create-account", { ...body(), email: "not-an-address" }, owner.token)).json.status, "invalid_email");
    assert.equal((await fn("create-account", { ...body(), role: "owner" }, owner.token)).status, 400);
    const r = await fn("create-account", { email: managerEmail, member_id: randomUUID() }, owner.token);
    assert.equal(r.status, 404);
  });
  test("an owner creates a manager's account", async () => {
    const r = await fn("create-account", body(), owner.token);
    assert.equal(r.status, 201, r.text);
    assert.equal(r.json.email, managerEmail);
    assert.equal(r.json.role, "manager");
    assert.ok(!("access_token" in r.json) && !("action_link" in r.json), "no tokens or links in the reply");
    managerUserId = r.json.user_id;
    created.users.push(managerUserId);
    created.members.push(r.json.member_id);
  });
  test("refuses the same address again, in any letters", async () => {
    const r = await fn("create-account", { ...body(), email: managerEmail.toUpperCase(), name: `E2E Other ${run}` }, owner.token);
    assert.equal(r.status, 409);
    assert.equal(r.json.status, "email_taken");
  });
  test("refuses an address that already has an account of any kind", async () => {
    const email = `e2e-existing-${run}@example.test`;
    const u = await service("/auth/v1/admin/users", { body: { email, email_confirm: true } });
    assert.equal(u.status, 200, u.text);
    created.users.push(u.json.id);
    const r = await fn("create-account", { ...body(), email, name: `E2E Third ${run}` }, owner.token);
    assert.equal(r.status, 409);
    assert.equal(r.json.status, "email_taken");
  });
});

describe("the invited manager on the website", () => {
  let s;
  test("signs in and gets exactly the manager's data", async () => {
    s = await webSignIn(managerEmail);
    assert.ok(s.ok, s.text);
    assert.equal(s.userId, managerUserId, "the same account the owner created");
    const bikes = await rpc("manager_bikes", s.token);
    assert.equal(bikes.status, 200, bikes.text);
    assert.equal(bikes.json.length, vehicleCount);
    assert.doesNotMatch(JSON.stringify(bikes.json), /"amount/);
    for (const t of ["vehicles", "payments", "dues", "deposits", "alerts", "v_vehicle_today", "v_member_balances", "team_log"]) {
      assert.deepEqual((await select(t, s.token)).json, [], `no ${t}`);
    }
    assert.equal((await select("members", s.token)).json.length, 1, "only her own member row");
    assert.equal((await rpc("web_accounts", s.token)).json, null, "no account list");
  });
  test("can't call the owner functions", async () => {
    assert.equal((await fn("create-account", { email: `x-${run}@example.test`, name: "X", role: "manager" }, s.token)).status, 403);
    assert.equal((await fn("disable-account", { user_id: managerUserId }, s.token)).status, 403);
    assert.equal((await rpc("web_account_check", s.token, { p_caller: owner.id, p_email: "a@b.cd" })).status, 403, "the service-role-only function");
  });
  test("the owner signs her out remotely: at once, and the session can't be refreshed", async () => {
    const r = await rpc("sign_out_web_account", owner.token, { p_user_id: managerUserId });
    assert.equal(r.json.status, "ok", r.text);
    assert.equal((await rpc("manager_bikes", s.token)).json, null, "her old token gets nothing");
    const refresh = await call("/auth/v1/token?grant_type=refresh_token", { body: { refresh_token: s.refresh } });
    assert.notEqual(refresh.status, 200);
  });
  test("she can sign in again after a remote sign-out", async () => {
    s = await webSignIn(managerEmail);
    assert.ok(s.ok, s.text);
    assert.equal((await rpc("manager_bikes", s.token)).json.length, vehicleCount);
  });
});

describe("disable-account", () => {
  test("refuses a member and a browser", async () => {
    assert.equal((await fn("disable-account", { user_id: managerUserId }, member.token)).status, 403);
    assert.equal((await fn("disable-account", { user_id: managerUserId }, owner.token, { Origin: "https://x.example" })).status, 403);
  });
  test("refuses a phone's id (website accounts only)", async () => {
    assert.equal((await fn("disable-account", { user_id: member.id }, owner.token)).status, 404);
  });
  test("an owner disables it: nothing at once, and no new sign-in", async () => {
    const s = await webSignIn(managerEmail);
    assert.ok(s.ok, s.text);
    const r = await fn("disable-account", { user_id: managerUserId }, owner.token);
    assert.equal(r.status, 200, r.text);
    assert.equal((await rpc("manager_bikes", s.token)).json, null, "her token gets nothing");
    assert.deepEqual((await select("devices", s.token)).json, [], "not even her own row");
    const again = await webSignIn(managerEmail);
    assert.equal(again.ok, false, "banned: can't sign in again");
  });
});

describe("every owner function refuses a missing or bad token (401)", () => {
  const tampered = () => {
    const [h, p, sig] = owner.token.split(".");
    return `${h}.${p}.${sig.slice(0, -4)}${sig.slice(-4) === "AAAA" ? "BBBB" : "AAAA"}`;
  };
  const forged = () => {
    // A well-formed token claiming to be the owner, signed by nobody.
    const enc = (o) => Buffer.from(JSON.stringify(o)).toString("base64url");
    return `${enc({ alg: "HS256", typ: "JWT" })}.${enc({ sub: owner.id, role: "authenticated", exp: 9999999999 })}.${enc("x")}`;
  };
  for (const name of ["create-account", "disable-account", "enable-account"]) {
    const body = name === "create-account" ? { email: `bad-${run}@example.test`, name: "Bad", role: "manager" } : { user_id: randomUUID() };
    test(`${name}: no token`, async () => {
      const r = await fn(name, body);
      assert.equal(r.status, 401, r.text);
      assert.equal(r.json.status, "not_signed_in");
    });
    test(`${name}: a bad token (garbage, tampered signature, forged, the publishable key)`, async () => {
      for (const token of ["not-a-token", tampered(), forged(), PUB]) {
        const r = await fn(name, body, token);
        assert.equal(r.status, 401, `${token.slice(0, 12)}…: ${r.text}`);
        assert.equal(r.json.status, "not_signed_in");
      }
    });
  }
});

describe("the hook can't be called through the API", () => {
  const event = { user: { is_anonymous: true } };
  test("not with the publishable key, a phone's session or the secret key", async () => {
    for (const [who, token, key] of [["publishable key", undefined, PUB], ["owner's phone", owner.token, PUB], ["secret key", undefined, SECRET]]) {
      const r = await call("/rest/v1/rpc/hook_before_user_created", { body: { event }, token, key });
      assert.ok(r.status === 401 || r.status === 403 || r.status === 404, `${who}: ${r.status} ${r.text}`);
    }
  });
});

describe("turn back on, and add a switched-off address again", () => {
  test("refuses a member and a phone's id", async () => {
    assert.equal((await fn("enable-account", { user_id: managerUserId }, member.token)).status, 403);
    assert.equal((await fn("enable-account", { user_id: member.id }, owner.token)).status, 404);
  });
  test("an owner turns it back on: she can sign in again", async () => {
    const r = await fn("enable-account", { user_id: managerUserId }, owner.token);
    assert.equal(r.status, 200, r.text);
    const s = await webSignIn(managerEmail);
    assert.ok(s.ok, s.text);
    assert.equal((await rpc("manager_bikes", s.token)).json.length, vehicleCount);
  });
  test("an address that is on still can't be added again", async () => {
    const r = await fn("create-account", { email: managerEmail, name: `E2E Again ${run}`, role: "manager" }, owner.token);
    assert.equal(r.status, 409);
  });
  test("switched off, the same address can be added again (for another person)", async () => {
    assert.equal((await fn("disable-account", { user_id: managerUserId }, owner.token)).status, 200);
    assert.equal((await webSignIn(managerEmail)).ok, false, "(switched off: no sign-in)");
    const r = await fn("create-account", { email: managerEmail.toUpperCase(), name: `E2E Again ${run}`, role: "manager" }, owner.token);
    assert.equal(r.status, 201, r.text);
    assert.equal(r.json.readded, true);
    assert.equal(r.json.user_id, managerUserId, "the same account, no new user");
    created.members.push(r.json.member_id);
    const s = await webSignIn(managerEmail);
    assert.ok(s.ok, s.text);
    const me = (await select("members", s.token)).json;
    assert.equal(me.length, 1);
    assert.equal(me[0].name, `E2E Again ${run}`, "linked to the person the owner picked");
    assert.equal((await rpc("manager_bikes", s.token)).json.length, vehicleCount);
  });
});
