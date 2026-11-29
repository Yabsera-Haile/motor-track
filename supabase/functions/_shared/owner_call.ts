// Shared by create-account and disable-account: request checks, the caller's
// identity, and the two Supabase APIs they use (Auth admin and the database).
//
// The service role key lives only in this function's environment
// (SUPABASE_SERVICE_ROLE_KEY, set by Supabase itself). It is never sent back.
//
// Only the phone app calls these. Browsers always send an Origin header, so a
// request with one is refused, and no CORS headers are ever sent.

const MAX_BODY = 4096;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export type Json = Record<string, unknown>;

export class Refusal extends Error {
  constructor(readonly http: number, readonly status: string) {
    super(status);
  }
}

export function reply(http: number, body: Json): Response {
  return new Response(JSON.stringify(body), {
    status: http,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff" },
  });
}

export function isUuid(v: unknown): v is string {
  return typeof v === "string" && UUID.test(v);
}

function env(name: string): string {
  const v = Deno.env.get(name);
  if (!v) throw new Error(`${name} is not set`);
  return v;
}

const url = () => env("SUPABASE_URL").replace(/\/+$/, "");
const serviceKey = () => env("SUPABASE_SERVICE_ROLE_KEY");

function serviceHeaders(): HeadersInit {
  const key = serviceKey();
  const h: Record<string, string> = { apikey: key, "Content-Type": "application/json" };
  // A legacy service_role JWT also goes in Authorization; a new sb_secret_ key goes in apikey only.
  if (key.split(".").length === 3) h.Authorization = `Bearer ${key}`;
  return h;
}

/** Checks the request itself and returns its JSON body. */
export async function readRequest(req: Request): Promise<Json> {
  if (req.method !== "POST") throw new Refusal(405, "method_not_allowed");
  if (req.headers.get("origin") !== null) throw new Refusal(403, "not_from_a_browser");
  if (!(req.headers.get("content-type") ?? "").toLowerCase().startsWith("application/json")) {
    throw new Refusal(415, "json_required");
  }
  const text = await req.text();
  if (text.length > MAX_BODY) throw new Refusal(413, "too_large");
  let body: unknown;
  try {
    body = JSON.parse(text);
  } catch {
    throw new Refusal(400, "invalid_json");
  }
  if (body === null || typeof body !== "object" || Array.isArray(body)) throw new Refusal(400, "invalid_json");
  return body as Json;
}

/** The signed-in caller's user id. Auth checks the token and that its session still exists. */
export async function callerId(req: Request): Promise<string> {
  const auth = req.headers.get("authorization") ?? "";
  const m = /^Bearer\s+(\S+)$/i.exec(auth);
  if (!m) throw new Refusal(401, "not_signed_in");
  const res = await fetch(`${url()}/auth/v1/user`, {
    headers: { apikey: serviceKey(), Authorization: `Bearer ${m[1]}` },
  });
  if (!res.ok) {
    await res.body?.cancel();
    throw new Refusal(401, "not_signed_in");
  }
  const user = await res.json() as { id?: unknown };
  if (!isUuid(user.id)) throw new Refusal(401, "not_signed_in");
  return user.id;
}

/** Calls a database function as the service role. */
export async function rpc(fn: string, args: Json): Promise<Json> {
  const res = await fetch(`${url()}/rest/v1/rpc/${fn}`, {
    method: "POST",
    headers: serviceHeaders(),
    body: JSON.stringify(args),
  });
  if (!res.ok) {
    console.error(`rpc ${fn} failed: ${res.status} ${await res.text()}`);
    throw new Refusal(500, "server_error");
  }
  return await res.json() as Json;
}

/** Calls the Auth admin API as the service role. Returns the status and parsed body. */
export async function authAdmin(method: string, path: string, body?: Json): Promise<{ status: number; body: Json }> {
  const res = await fetch(`${url()}/auth/v1/admin/${path}`, {
    method,
    headers: serviceHeaders(),
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let parsed: Json = {};
  try {
    parsed = text ? JSON.parse(text) : {};
  } catch {
    parsed = {};
  }
  return { status: res.status, body: parsed };
}

/** HTTP status for a database refusal. */
export function httpFor(status: string): number {
  switch (status) {
    case "not_owner":
      return 403;
    case "invalid_email":
    case "invalid_role":
    case "name_required":
      return 400;
    case "member_not_found":
    case "not_found":
      return 404;
    case "email_taken":
    case "name_taken":
    case "has_web_account":
    case "member_removed":
      return 409;
    case "too_many":
      return 429;
    default:
      return 500;
  }
}

/** Runs a handler and turns refusals and crashes into JSON replies. */
export function serve(handler: (req: Request) => Promise<Response>): void {
  Deno.serve(async (req) => {
    try {
      return await handler(req);
    } catch (e) {
      if (e instanceof Refusal) return reply(e.http, { status: e.status });
      console.error(e);
      return reply(500, { status: "server_error" });
    }
  });
}
