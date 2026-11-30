// End-to-end: the app's own "who am I" lookups, through the real local
// database API, as a real phone session and a real website session.
//
//   npx supabase@3.0.0 start          (with edge-runtime; the hook is in config.toml)
//   eval "$(npx supabase@3.0.0 status -o env)"; export API_URL PUBLISHABLE_KEY SECRET_KEY
//   node --test 'supabase/tests/functions/*.test.mjs'
//
// The select strings are read from the Dart source (Repo.start in
// app/lib/data/repo.dart, the access check in app/lib/web/web_auth.dart), so
// this runs exactly what the app sends. In 0.10.0 a second link from devices to
// members made both ambiguous (PGRST201): phones couldn't start, managers saw
// "no access" (fixed in 20261207000000).
import { after, before, describe, test } from "node:test";
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";

const URL_ = (process.env.API_URL ?? "http://127.0.0.1:54321").replace(/\/+$/, "");
const PUB = process.env.PUBLISHABLE_KEY;
const SECRET = process.env.SECRET_KEY;
if (!PUB || !SECRET) throw new Error("Set API_URL, PUBLISHABLE_KEY and SECRET_KEY (supabase status -o env)");

/** The select string of the app's `.from('devices').select('…members…')` in [file]. */
function devicesLookup(file) {
  const source = readFileSync(new URL(`../../../${file}`, import.meta.url), "utf8");
  const found = [...source.matchAll(/\.from\('devices'\)\s*\.select\('([^']+)'\)/g)].map((m) => m[1])
    .filter((select) => select.includes("members"));
  assert.equal(found.length, 1, `expected one devices lookup with members in ${file}, found ${found.length}`);
  return found[0];
}
const phoneLookup = devicesLookup("app/lib/data/repo.dart");
const webLookup = devicesLookup("app/lib/web/web_auth.dart");

const run = randomUUID().slice(0, 8);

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
/** The lookup as supabase-dart's maybeSingle() sends it. */
const lookup = (select, id, token) =>
  call(`/rest/v1/devices?select=${encodeURIComponent(select)}&id=eq.${id}`, { method: "GET", token });

async function anonymousPhone() {
  const r = await call("/auth/v1/signup", { body: {} });
  assert.equal(r.status, 200, r.text);
  return { id: r.json.user.id, token: r.json.access_token };
}

const created = { users: [], members: [] };
let owner, phone, web, ownerMember;

before(async () => {
  owner = await anonymousPhone();
  phone = await anonymousPhone();
  created.users.push(owner.id, phone.id);
  const m = await service("/rest/v1/members", {
    body: [{ name: `E2E Lookup Owner ${run}`, role: "owner" }, { name: `E2E Lookup Member ${run}`, role: "member" }],
  });
  assert.equal(m.status, 201, m.text);
  created.members.push(...m.json.map((x) => x.id));
  ownerMember = m.json[0];
  const d = await service("/rest/v1/devices", {
    body: [{ id: owner.id, member_id: m.json[0].id }, { id: phone.id, member_id: m.json[1].id }],
  });
  assert.equal(d.status, 201, d.text);

  // A manager's website account, made the way an owner makes it, then signed in
  // (a magic link stands in for Google, which links to the same account).
  const email = `e2e-lookup-${run}@example.test`;
  const c = await call("/functions/v1/create-account", {
    body: { email, name: `E2E Lookup Web ${run}`, role: "manager" },
    token: owner.token,
  });
  assert.equal(c.status, 201, c.text);
  const link = await service("/auth/v1/admin/generate_link", { body: { type: "magiclink", email } });
  assert.equal(link.status, 200, link.text);
  const v = await call("/auth/v1/verify", { body: { type: "magiclink", token_hash: link.json.hashed_token } });
  assert.equal(v.status, 200, v.text);
  web = { id: v.json.user.id, token: v.json.access_token };
  created.users.push(web.id);
  const wm = await service(`/rest/v1/devices?select=member_id&id=eq.${web.id}`, { method: "GET" });
  created.members.push(wm.json[0].member_id);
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

describe("the app's own devices lookups through the database API", () => {
  test("the phone's start-up lookup finds its member", async () => {
    const r = await lookup(phoneLookup, phone.id, phone.token);
    assert.equal(r.status, 200, `${phoneLookup}: ${r.text}`);
    assert.equal(r.json.length, 1, r.text);
    assert.equal(r.json[0].members?.name, `E2E Lookup Member ${run}`, r.text);
  });

  test("an owner's phone finds itself the same way", async () => {
    const r = await lookup(phoneLookup, owner.id, owner.token);
    assert.equal(r.status, 200, r.text);
    assert.equal(r.json[0].members?.id, ownerMember.id, r.text);
  });

  test("the website's access check finds the manager's website account", async () => {
    const r = await lookup(webLookup, web.id, web.token);
    assert.equal(r.status, 200, `${webLookup}: ${r.text}`);
    assert.equal(r.json.length, 1, r.text);
    assert.equal(r.json[0].kind, "web", r.text);
    assert.equal(r.json[0].members?.role, "manager", r.text);
  });

  test("a phone on no team gets nothing back, not an error", async () => {
    const stranger = await anonymousPhone();
    created.users.push(stranger.id);
    const r = await lookup(phoneLookup, stranger.id, stranger.token);
    assert.equal(r.status, 200, r.text);
    assert.deepEqual(r.json, []);
  });
});
