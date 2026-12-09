// @vitest-environment edge-runtime
import { convexTest } from "convex-test";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import schema from "../convex/schema";
import { internal } from "../convex/_generated/api";
import { day } from "../convex/lib/access";
import { clerkIssuer, clerkSecret, humDevSite, openRouterKey } from "../convex/lib/config";
import { digest } from "../convex/lib/crypto";
import { devConfig } from "../../site/account/config.js";

const modules = import.meta.glob("../convex/**/*.ts");
const origin = "http://localhost:8765";
const issuer = "https://example-test.clerk.accounts.dev";
const verifier = "x".repeat(43);
const config = {
  HUM_ENV: "development", CONVEX_SITE_URL: humDevSite, ACCOUNT_DEV_ORIGIN: origin,
  CLERK_DEV_ISSUER: issuer, CLERK_DEV_SECRET: "sk_test_fixture",
  TRIAL_ACCOUNT_PEPPER: "fixture-pepper", TRIAL_MONTHLY_CAP_USD: "5", OPENROUTER_SANDBOX_KEY: "fixture-openrouter",
  POLAR_SANDBOX_ORGANIZATION: "fixture-org", POLAR_SANDBOX_ACCESS_TOKEN: "fixture-polar",
  POLAR_SANDBOX_MONTH_PRODUCT: "fixture-month", POLAR_SANDBOX_YEAR_PRODUCT: "fixture-year",
  POLAR_SANDBOX_WEBHOOK_SECRET: "fixture-webhook",
};
const noNetwork = vi.fn(async () => { throw new Error("Unmocked network request"); });

beforeEach(() => {
  for (const [key, value] of Object.entries(config)) vi.stubEnv(key, value);
  vi.stubGlobal("fetch", noNetwork);
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-12-09T12:00:00Z"));
});
afterEach(() => {
  vi.clearAllTimers();
  vi.useRealTimers();
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
  vi.clearAllMocks();
});

const create = () => convexTest(schema, modules);
type Harness = ReturnType<typeof create>;

function browser(t: Harness, subject = "clerk-fixture", email = subject + "@example.com") {
  return t.withIdentity({ subject, email, issuer, emailVerified: true, sign_in_method: "google" });
}

function request(method = "GET", data?: object, token?: string, headers?: HeadersInit): RequestInit {
  const requestHeaders = new Headers(headers);
  if (data) requestHeaders.set("Content-Type", "application/json");
  if (token) requestHeaders.set("Authorization", "Bearer " + token);
  return { method, headers: requestHeaders, body: data ? JSON.stringify(data) : undefined };
}

async function link(t = create(), subject?: string, email?: string) {
  const web = browser(t, subject, email);
  const challenge = await digest(verifier);
  const result = await web.fetch("/web/devices/link", request("POST", { challenge }, undefined, { Origin: origin }));
  expect(result.status).toBe(200);
  const { code } = await result.json();
  return { t, web, code: code as string };
}

function redeemBody(code: string, macHash = "a".repeat(64), proof = verifier) {
  return { code, verifier: proof, deviceName: "Test Mac", macHash };
}

async function account(t = create(), subject?: string, macHash?: string, email?: string) {
  const { web, code } = await link(t, subject, email);
  const result = await t.fetch("/v1/devices/redeem", request("POST", redeemBody(code, macHash)));
  expect(result.status).toBe(200);
  const { token, expiresAt } = await result.json();
  const user = await t.run((ctx) => ctx.db.query("users").withIndex("by_clerk", (q) => q.eq("clerkUserId", subject ?? "clerk-fixture")).unique());
  if (!user) throw new Error("Fixture user missing");
  return { t, web, token: token as string, expiresAt, userId: user._id };
}

async function paid(a: Awaited<ReturnType<typeof account>>, periodStart = Date.now() - day, periodEnd = periodStart + 30 * day) {
  return a.t.run((ctx) => ctx.db.insert("entitlements", {
    userId: a.userId, source: "polar", status: "active", periodStart, periodEnd, interval: "month", externalId: "subscription",
  }));
}

async function error(response: Response, status: number, code: string) {
  expect(response.status).toBe(status);
  expect(await response.json()).toMatchObject({ error: code, message: expect.any(String) });
}

describe("device and browser authentication", () => {
  it("allows only the configured browser origin and verified Clerk JWT", async () => {
    const t = create();
    const challenge = await digest(verifier);
    await error(await t.fetch("/web/devices/link", request("POST", { challenge }, undefined, { Origin: origin })), 401, "invalid_token");
    const web = browser(t);
    const preflight = await web.fetch("/web/devices/link", request("OPTIONS", undefined, undefined, { Origin: origin }));
    expect(preflight.headers.get("Access-Control-Allow-Origin")).toBe(origin);
    await error(await web.fetch("/web/devices/link", request("POST", { challenge }, undefined, { Origin: "https://untrusted.invalid" })), 401, "invalid_token");
    const unverified = t.withIdentity({ subject: "unverified", email: "u@example.com", issuer, emailVerified: false });
    await error(await unverified.fetch("/web/devices/link", request("POST", { challenge }, undefined, { Origin: origin })), 401, "invalid_token");
  });

  it("requires S256, consumes a code once across concurrent requests, and expires at 60 seconds", async () => {
    const { t, code } = await link();
    await error(await t.fetch("/v1/devices/redeem", request("POST", redeemBody(code, undefined, "y".repeat(43)))), 400, "invalid_code");
    const results = await Promise.all([1, 2].map(() => t.fetch("/v1/devices/redeem", request("POST", redeemBody(code)))));
    expect(results.map((result) => result.status).sort()).toEqual([200, 400]);
    const expired = await link(t);
    const codeHash = await digest(expired.code);
    const expiry = await t.run((ctx) => ctx.db.query("linkCodes").withIndex("by_hash", (q) => q.eq("codeHash", codeHash)).unique());
    vi.setSystemTime(Math.ceil(expiry!.expiresAt));
    await error(await t.fetch("/v1/devices/redeem", request("POST", redeemBody(expired.code))), 400, "invalid_code");
    const devices = await t.run((ctx) => ctx.db.query("devices").collect());
    expect(devices).toHaveLength(1);
    expect(devices[0].tokenHash).toBe(await digest((await results.find((result) => result.ok)!.json()).token));
  });

  it("slides expiry, rotates at 30 days, and revokes the new token via signout", async () => {
    const { t, token, expiresAt } = await account();
    expect(expiresAt).toBe(Date.now() + 90 * day);
    vi.setSystemTime(Date.now() + 30 * day);
    const me = await t.fetch("/v1/me", request("GET", undefined, token));
    expect(me.status).toBe(200);
    const { rotatedToken, plan, notice, syncEnabled } = await me.json();
    expect(rotatedToken).toMatch(/^[\w-]{43}$/);
    expect([plan, notice, syncEnabled]).toEqual(["free", "trial_over", false]);
    const device = await t.run((ctx) => ctx.db.query("devices").first());
    expect(device?.expiresAt).toBe(Date.now() + 90 * day);
    await error(await t.fetch("/v1/me", request("GET", undefined, token)), 401, "invalid_token");
    expect((await t.fetch("/v1/devices/signout", request("POST", undefined, rotatedToken))).status).toBe(204);
    await error(await t.fetch("/v1/me", request("GET", undefined, rotatedToken)), 401, "invalid_token");
  });

  it("shows devices, checks ownership, and supports revocation on the web", async () => {
    const a = await account();
    const headers = { Origin: origin };
    const detail = await a.web.fetch("/web/account", request("GET", undefined, undefined, headers));
    const { devices, plan, signInMethod } = await detail.json();
    expect(plan).toBe("trial");
    expect(signInMethod).toBe("google");
    expect(devices).toMatchObject([{ name: "Test Mac" }]);
    await error(await browser(a.t, "other").fetch("/web/account/devices/revoke",
      request("POST", { id: devices[0].id }, undefined, headers)), 400, "invalid_request");
    expect((await a.web.fetch("/web/account/devices/revoke",
      request("POST", { id: devices[0].id }, undefined, headers))).status).toBe(204);
    await error(await a.t.fetch("/v1/me", request("GET", undefined, a.token)), 401, "invalid_token");
  });
});

describe("relay, trial and usage", () => {
  const polish = {
    model: "anthropic/claude-haiku-5.5", max_tokens: 1024,
    messages: [{ role: "system", content: "Edit this." }, { role: "user", content: "Hello Hum." }],
  };
  function fixtureWav() {
    const samples = 8_000;
    const wave = Buffer.alloc(44 + samples * 2);
    wave.write("RIFF");
    wave.writeUInt32LE(wave.length - 8, 4);
    wave.write("WAVEfmt ", 8);
    wave.writeUInt32LE(16, 16);
    wave.writeUInt16LE(1, 20);
    wave.writeUInt16LE(1, 22);
    wave.writeUInt32LE(samples, 24);
    wave.writeUInt32LE(samples * 2, 28);
    wave.writeUInt16LE(2, 32);
    wave.writeUInt16LE(16, 34);
    wave.write("data", 36);
    wave.writeUInt32LE(samples * 2, 40);
    return wave;
  }

  it("passes both transcription formats and polish through and meters usage exactly", async () => {
    const { t, token } = await account();
    const audio = { text: "Hello Hum.", usage: { seconds: 1.234, cost: 0.0006 } };
    const text = { choices: [{ message: { content: "Hello, Hum." } }], usage: { prompt_tokens: 17, completion_tokens: 8, cost: 0.0003 } };
    const upstream = vi.fn(async (url: string, init: RequestInit) => {
      expect(new Headers(init.headers).get("Authorization")).toBe("Bearer fixture-openrouter");
      if (url === "https://openrouter.ai/api/v1/audio/transcriptions") return Response.json(audio);
      if (url === "https://openrouter.ai/api/v1/chat/completions") return Response.json(text);
      throw new Error("Unexpected URL");
    });
    vi.stubGlobal("fetch", upstream);
    const wav = fixtureWav();
    const transcribe = await t.fetch("/v1/transcribe", request("POST", {
      model: "openai/gpt-transcribe", input_audio: { format: "wav", data: wav.toString("base64") },
      provider: { options: { openai: { languages: ["sv", "en"] } } },
    }, token));
    expect(await transcribe.json()).toEqual(audio);
    const form = new FormData();
    form.set("model", "openai/gpt-transcribe");
    form.set("file", new Blob([new Uint8Array(wav)], { type: "audio/wav" }), "voice.wav");
    const multipart = await t.fetch("/v1/transcribe", { method: "POST", headers: { Authorization: "Bearer " + token }, body: form });
    expect(await multipart.json()).toEqual(audio);
    const polished = await t.fetch("/v1/polish", request("POST", polish, token));
    expect(await polished.json()).toEqual(text);
    expect(upstream).toHaveBeenCalledTimes(3);
    const usage = await t.run((ctx) => ctx.db.query("usage").first());
    expect(usage).toMatchObject({ audioSeconds: 2.468, polishTokensIn: 17, polishTokensOut: 8, pendingAudioSeconds: 0 });
    expect(usage?.costUsd).toBeCloseTo(0.0015);
    const month = await t.run((ctx) => ctx.db.query("trialMonths").first());
    expect(month?.spentUsd).toBeCloseTo(0.0015);
  });

  it("blocks unauthenticated, unentitled, disposable, reused Mac and reused account trials", async () => {
    const a = await account();
    await error(await a.t.fetch("/v1/polish", request("POST", polish)), 401, "invalid_token");
    for (const subject of ["second-on-same-mac", "disposable", "same-email"]) {
      const mac = subject === "second-on-same-mac" ? undefined : "b".repeat(64);
      const email = subject === "disposable" ? "test@mailinator.com" : subject === "same-email" ? "clerk-fixture@example.com" : undefined;
      const b = await account(a.t, subject, mac, email);
      await error(await a.t.fetch("/v1/polish", request("POST", polish, b.token)), 403, "no_entitlement");
    }
    await account(a.t, "clerk-fixture", "c".repeat(64));
    expect(await a.t.run((ctx) => ctx.db.query("trialLedger").collect())).toHaveLength(1);
    expect(noNetwork).not.toHaveBeenCalled();
  });

  it("returns 402 at trial usage, trial time, paid quota and monthly trial budget", async () => {
    const a = await account();
    const trial = await a.t.run((ctx) => ctx.db.query("entitlements").first());
    await a.t.run((ctx) => ctx.db.insert("usage", {
      userId: a.userId, periodStart: trial!.periodStart, audioSeconds: 5_400,
      pendingAudioSeconds: 0, polishTokensIn: 0, polishTokensOut: 0, costUsd: 0,
    }));
    await error(await a.t.fetch("/v1/polish", request("POST", polish, a.token)), 402, "trial_over");
    const b = await account(a.t, "new", "b".repeat(64));
    await a.t.run((ctx) => ctx.db.insert("trialMonths", { month: "2026-12", spentUsd: 5, reservedUsd: 0 }));
    await error(await a.t.fetch("/v1/polish", request("POST", polish, b.token)), 402, "trial_over");
    const c = await account(a.t, "cap-blocked", "c".repeat(64));
    await error(await a.t.fetch("/v1/polish", request("POST", polish, c.token)), 403, "no_entitlement");
    vi.setSystemTime(Date.now() + 14 * day);
    await error(await a.t.fetch("/v1/polish", request("POST", polish, b.token)), 402, "trial_over");
    const periodStart = Date.now() - day;
    await paid(a, periodStart);
    await a.t.run((ctx) => ctx.db.insert("usage", {
      userId: a.userId, periodStart, audioSeconds: 53_999, pendingAudioSeconds: 1,
      polishTokensIn: 0, polishTokensOut: 0, costUsd: 0,
    }));
    await error(await a.t.fetch("/v1/polish", request("POST", polish, a.token)), 402, "quota_reached");
    expect(noNetwork).not.toHaveBeenCalled();
  });
});

describe("sync", () => {
  it("allows paid accounts, merges entries, and retains per-word deletion markers", async () => {
    const a = await account();
    await error(await a.t.fetch("/v1/sync", request("GET", undefined, a.token)), 403, "no_entitlement");
    await paid(a);
    const now = Date.now();
    const update = (value: object) => a.t.fetch("/v1/sync", request("PUT", value, a.token));
    expect((await update({
      settings: { polishEnabled: { value: true, updatedAt: now } },
      dictionary: { "smörgås": { deleted: false, updatedAt: now } },
    })).status).toBe(200);
    expect((await update({
      settings: { polishEnabled: { value: false, updatedAt: now - 1 }, spokenLanguage: { value: "sv", updatedAt: now } },
      dictionary: { "smörgås": { deleted: true, updatedAt: now + 1 } },
    })).status).toBe(200);
    expect((await update({ dictionary: { "smörgås": { deleted: false, updatedAt: now } } })).status).toBe(200);
    await error(await update({ settings: { apiKey: { value: "placeholder", updatedAt: now } } }), 400, "invalid_request");
    const result = await a.t.fetch("/v1/sync", request("GET", undefined, a.token));
    expect(await result.json()).toEqual({
      settings: { polishEnabled: { value: true, updatedAt: now }, spokenLanguage: { value: "sv", updatedAt: now } },
      dictionary: { "smörgås": { deleted: true, updatedAt: now + 1 } },
      historyEnabled: false,
    });
  });

  it("syncs text after opt-in and blocks cached state or entries from restoring deleted history", async () => {
    const a = await account();
    await paid(a);
    const entry = { clientId: "123", text: "Hello Hum.", createdAt: Date.now() - 1, appName: "Notes", wordCount: 2 };
    const upload = (items: object[]) => a.t.fetch("/v1/sync/history", request("POST", { items }, a.token));
    const change = (headers?: HeadersInit) => a.t.fetch("/v1/sync", request("PUT", { historyEnabled: true }, a.token, headers));
    await error(await upload([entry]), 403, "history_disabled");
    expect((await change()).status).toBe(200);
    await error(await upload([{ ...entry, audio: "never accepted" }]), 400, "invalid_request");
    expect((await upload([entry, entry])).status).toBe(204);
    const read = () => a.t.fetch("/v1/sync/history", request("GET", undefined, a.token));
    expect(await (await read()).json()).toEqual({ items: [entry], cursor: null });
    expect((await a.t.fetch("/v1/sync/history", request("DELETE", undefined, a.token))).status).toBe(204);
    await error(await change(), 409, "conflict");
    const state = await a.t.fetch("/v1/sync", request("GET", undefined, a.token));
    expect((await state.json()).historyEnabled).toBe(false);
    expect((await change({ "X-Hum-History-Revision": state.headers.get("X-Hum-History-Revision")! })).status).toBe(200);
    const revision = Number(state.headers.get("X-Hum-History-Revision"));
    vi.setSystemTime(Math.ceil(revision) + 1_000);
    const fresh = { ...entry, clientId: "456", createdAt: Date.now() };
    expect((await upload([entry, fresh])).status).toBe(204);
    await a.t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await (await read()).json()).toEqual({ items: [fresh], cursor: null });
  });
});

const polarApi = "https://sandbox-api.polar.sh/v1";
const polarFront = "https://sandbox.polar.sh";
const org = "fixture-org";
const webHeaders = { Origin: origin };

describe("sandbox billing", () => {
  it("binds a server-side checkout to the verified account and creates both portal sessions", async () => {
    const a = await account();
    const remote = vi.fn(async (url: string, init: RequestInit) => {
      expect(url.startsWith(polarApi)).toBe(true);
      expect(new Headers(init.headers).get("Authorization")).toBe("Bearer fixture-polar");
      const path = url.slice(polarApi.length);
      if (path === "/products/fixture-month") return Response.json({ organization_id: org, recurring_interval: "month" });
      if (path === "/checkouts/") {
        expect(JSON.parse(String(init.body))).toMatchObject({
          products: ["fixture-month"], external_customer_id: a.userId, customer_email: "clerk-fixture@example.com",
        });
        return Response.json({ organization_id: org, url: polarFront + "/checkout/1" });
      }
      if (path.endsWith("/state")) return Response.json({ organization_id: org, external_id: a.userId, id: "buyer" });
      if (path === "/customer-sessions/") {
        expect(JSON.parse(String(init.body)).customer_id).toBe("buyer");
        return Response.json({ customer_id: "buyer", customer_portal_url: polarFront + "/portal/1" });
      }
      throw new Error("Unmocked Polar route");
    });
    vi.stubGlobal("fetch", remote);
    await error(await a.t.fetch("/v1/checkout", request("POST", { interval: "forever" }, a.token)), 400, "invalid_request");
    const checkout = await a.t.fetch("/v1/checkout", request("POST", { interval: "month" }, a.token));
    expect(await checkout.json()).toEqual({ url: polarFront + "/checkout/1" });
    for (const portal of [
      await a.t.fetch("/v1/portal", request("POST", undefined, a.token)),
      await a.web.fetch("/web/account/portal", request("POST", undefined, undefined, webHeaders)),
    ]) {
      expect(await portal.json()).toEqual({ url: polarFront + "/portal/1" });
    }
  });

  async function signed(body: string, id: string, time = Date.now()) {
    const timestamp = String(Math.floor(time / 1000));
    const key = await crypto.subtle.importKey("raw", new TextEncoder().encode("fixture-webhook"),
      { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
    const bytes = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(id + "." + timestamp + "." + body));
    return {
      method: "POST", body,
      headers: { "webhook-id": id, "webhook-timestamp": timestamp, "webhook-signature": "v1," + Buffer.from(bytes).toString("base64") },
    };
  }

  it("verifies signatures, deduplicates events, and reconciles cancel, grace, reactivation and refund from current Polar state", async () => {
    const a = await account();
    const periodStart = Date.now() - 10 * day;
    const periodEnd = periodStart + 30 * day;
    const subscription = {
      id: "subscription", product_id: "fixture-month", status: "active",
      current_period_start: new Date(periodStart).toISOString(),
      current_period_end: new Date(periodEnd).toISOString(),
      cancel_at_period_end: true,
    };
    let active: object[] = [subscription];
    let due: object[] = [];
    let orders = [{ status: "paid" }];
    const remote = vi.fn(async (url: string) => {
      expect(url.startsWith(polarApi)).toBe(true);
      if (url.endsWith("/state")) return Response.json({
        organization_id: org, external_id: a.userId, id: "buyer", active_subscriptions: active,
      });
      if (url.includes("/subscriptions/?")) return Response.json({ items: due });
      if (url.includes("/orders/?")) return Response.json({ items: orders });
      throw new Error("Unmocked Polar route");
    });
    vi.stubGlobal("fetch", remote);
    const body = JSON.stringify({ type: "subscription.updated", data: {
      organization_id: org, customer: { external_id: a.userId },
    } });
    const send = async (id: string) => a.t.fetch("/polar/webhook", await signed(body, id));
    const me = async () => (await a.t.fetch("/v1/me", request("GET", undefined, a.token))).json();
    await error(await a.t.fetch("/polar/webhook", { method: "POST", body }), 401, "invalid_token");
    await error(await a.t.fetch("/polar/webhook", await signed(body, "old", Date.now() - 301_000)), 401, "invalid_token");
    expect((await send("first")).status).toBe(204);
    expect(await me()).toMatchObject({ plan: "pro", periodEnd, usage: { resetsAt: periodEnd, limitSeconds: 54_000 } });
    const calls = remote.mock.calls.length;
    expect((await send("first")).status).toBe(204);
    expect(remote).toHaveBeenCalledTimes(calls);

    vi.setSystemTime(periodEnd);
    active = [];
    due = [{
      ...subscription, status: "past_due", past_due_at: new Date(periodEnd).toISOString(),
      current_period_start: new Date(periodEnd).toISOString(), current_period_end: new Date(periodEnd + 30 * day).toISOString(),
    }];
    expect((await send("renewal-failed")).status).toBe(204);
    expect(await me()).toMatchObject({ plan: "grace", notice: "payment_failed", periodEnd });
    vi.setSystemTime(periodEnd + 7 * day);
    expect(await me()).toMatchObject({ plan: "free", notice: "pro_ended" });
    due = [];
    active = [{ ...subscription, cancel_at_period_end: false,
      current_period_start: new Date(periodEnd).toISOString(), current_period_end: new Date(periodEnd + 30 * day).toISOString(),
    }];
    expect((await send("old-cancellation-arrived-late")).status).toBe(204);
    expect(await me()).toMatchObject({ plan: "pro", notice: null, periodEnd: periodEnd + 30 * day });

    orders = [{ status: "refunded" }];
    const refund = body.replace("subscription.updated", "order.refunded");
    expect((await a.t.fetch("/polar/webhook", await signed(refund, "refund"))).status).toBe(204);
    expect(await me()).toMatchObject({ plan: "free", notice: "pro_ended", syncEnabled: false });
    expect((await send("late-old-paid-event")).status).toBe(204);
    expect(await me()).toMatchObject({ plan: "free" });
  });

  it("uses a monthly anniversary for an annual subscription", async () => {
    const a = await account();
    vi.setSystemTime(new Date("2027-02-28T12:00:00Z"));
    await a.t.run((ctx) => ctx.db.insert("entitlements", {
      userId: a.userId, source: "polar", status: "active", interval: "year", externalId: "year",
      periodStart: Date.parse("2027-01-31T12:00:00Z"), periodEnd: Date.parse("2028-01-31T12:00:00Z"),
    }));
    // Refresh the existing fixture device without sending its old token through two rotations.
    const result = await a.t.fetch("/v1/me", request("GET", undefined, a.token));
    expect(await result.json()).toMatchObject({
      plan: "pro", interval: "year", usage: { limitSeconds: 54_000, resetsAt: Date.parse("2027-03-31T12:00:00Z") },
    });
  });

  it("rejects older reconciliation writes after a newer snapshot is applied", async () => {
    const a = await account();
    const old = await a.t.mutation(internal.billing.beginReconciliation, { userId: a.userId, eventId: "old" });
    const current = await a.t.mutation(internal.billing.beginReconciliation, { userId: a.userId, eventId: "new" });
    const plan = {
      externalId: "subscription", periodStart: Date.now() - day, periodEnd: Date.now() + day,
      interval: "month", status: "active",
    } as const;
    await a.t.mutation(internal.billing.applyReconciliation, { ...current!, eventId: "new", plan });
    await a.t.mutation(internal.billing.applyReconciliation, { ...old!, eventId: "old", plan: null });
    const me = await a.t.fetch("/v1/me", request("GET", undefined, a.token));
    expect(await me.json()).toMatchObject({ plan: "pro" });
  });
});

it("deletes a confirmed account, revokes tokens immediately, and preserves independent trial limits", async () => {
  const a = await account();
  const remote = vi.fn(async (url: string, init: RequestInit) => {
    if (url.startsWith(polarApi) && url.endsWith("/state")) {
      return Response.json({ id: "buyer", organization_id: org, external_id: a.userId });
    }
    if (url === polarApi + "/customers/buyer" && init.method === "DELETE") return new Response(null, { status: 204 });
    if (url === "https://api.clerk.com/v1/users/clerk-fixture" && init.method === "DELETE") {
      expect(new Headers(init.headers).get("Authorization")).toBe("Bearer sk_test_fixture");
      return Response.json({ deleted: true });
    }
    throw new Error("Unmocked deletion route");
  });
  vi.stubGlobal("fetch", remote);
  await error(await a.web.fetch("/web/account/delete", request("DELETE", {}, undefined, webHeaders)), 400, "invalid_request");
  expect((await a.web.fetch("/web/account/delete", request("DELETE", { confirm: true }, undefined, webHeaders))).status).toBe(204);
  await error(await a.t.fetch("/v1/me", request("GET", undefined, a.token)), 401, "invalid_token");
  await error(await a.web.fetch("/web/account", request("GET", undefined, undefined, webHeaders)), 401, "invalid_token");
  await a.t.finishAllScheduledFunctions(vi.runAllTimers);
  for (const table of ["users", "devices", "linkCodes", "usage", "entitlements"] as const) {
    expect(await a.t.run((ctx) => ctx.db.query(table).collect())).toHaveLength(0);
  }
  expect(await a.t.run((ctx) => ctx.db.query("trialLedger").first())).not.toHaveProperty("userId");
  expect(remote).toHaveBeenCalledTimes(3);
});

it("isolates web and relay dev/test configuration from production URLs and credentials", async () => {
  const production = {
    ...config, CONVEX_SITE_URL: "https://hum-production.convex.site", CLERK_DEV_ISSUER: "https://clerk.example.com",
    CLERK_DEV_SECRET: "sk_live_fixture", OPENROUTER_API_KEY: "production-secret",
  };
  expect(clerkIssuer(production)).toBeUndefined();
  expect(clerkSecret(production)).toBeUndefined();
  expect(openRouterKey(production)).toBeUndefined();
  expect(openRouterKey({ ...config, OPENROUTER_SANDBOX_KEY: undefined, OPENROUTER_API_KEY: "production-secret" })).toBeUndefined();
  expect(() => devConfig("https://hum.example.com", { backendUrl: humDevSite, clerkPublishableKey: "pk_test_example" })).toThrow();
  expect(() => devConfig(origin, { backendUrl: production.CONVEX_SITE_URL, clerkPublishableKey: "pk_test_example" })).toThrow();
  expect(() => devConfig(origin, { backendUrl: humDevSite, clerkPublishableKey: "pk_live_example" })).toThrow();
  const a = await account();
  vi.stubEnv("CONVEX_SITE_URL", production.CONVEX_SITE_URL);
  await error(await a.t.fetch("/v1/polish", request("POST", {}, a.token)), 503, "offline");
  await error(await a.t.fetch("/v1/portal", request("POST", undefined, a.token)), 503, "offline");
  expect(noNetwork).not.toHaveBeenCalled();
});
