// @vitest-environment edge-runtime
import { convexTest } from "convex-test";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import schema from "../convex/schema";
import { internal } from "../convex/_generated/api";
import { day } from "../convex/lib/access";
import { clerkIssuer, clerkSecret, humDevSite, openRouterKey } from "../convex/lib/config";
import { digest } from "../convex/lib/crypto";
import { accountConfig, devConfig } from "../../site/account/config.js";

const modules = import.meta.glob("../convex/**/*.ts");
const origin = "http://localhost:8767";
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
type Harness = ReturnType<ReturnType<typeof create>["withRequestMetadata"]>;

function browser(t: Harness, subject = "clerk-fixture", email = subject + "@example.com") {
  return t.withIdentity({ subject, email, issuer, emailVerified: true, sign_in_method: "google" });
}

function request(method = "GET", data?: object, token?: string, headers?: HeadersInit): RequestInit {
  const requestHeaders = new Headers(headers);
  if (data) requestHeaders.set("Content-Type", "application/json");
  if (token) requestHeaders.set("Authorization", "Bearer " + token);
  return { method, headers: requestHeaders, body: data ? JSON.stringify(data) : undefined };
}

async function link(t: Harness = create(), subject?: string, email?: string) {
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

async function account(t: Harness = create(), subject?: string, macHash?: string, email?: string) {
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

const meetingPath = "/v1/sync/meetings";
function meeting(index = 1, updatedAt = Date.now()) {
  return {
    clientId: "00000000-0000-0000-0000-" + index.toString(16).padStart(12, "0"),
    title: "Planning", transcript: "Discussed next steps", summary: null, notes: "Follow up",
    createdAt: Date.now() - 10_000, durationSeconds: 30.5, folder: null, updatedAt, deleted: false,
  };
}

describe("meeting sync", () => {
  async function setup() {
    const a = await account();
    const setHistory = (historyEnabled: boolean, at = Date.now()) =>
      a.t.fetch("/v1/sync", request("PUT", { historyEnabled, historyEnabledUpdatedAt: at }, a.token));
    return {
      ...a, setHistory,
      put: (items: object[]) => a.t.fetch(meetingPath, request("PUT", { items }, a.token)),
      get: (cursor?: string) => a.t.fetch(meetingPath + (cursor ? "?cursor=" + encodeURIComponent(cursor) : ""),
        request("GET", undefined, a.token)),
      clear: (path = meetingPath) => a.t.fetch(path, request("DELETE", undefined, a.token)),
    };
  }

  it("uses the history opt-in and keeps data when the switch alone is off", async () => {
    const a = await setup();
    await error(await a.put([meeting()]), 403, "history_disabled");
    await error(await a.put([]), 403, "history_disabled");
    expect(await (await a.get()).json()).toEqual({ items: [], cursor: null });
    await a.setHistory(true);
    expect((await a.put([meeting()])).status).toBe(204);
    await a.setHistory(false, Date.now() + 1);
    expect(await (await a.get()).json()).toEqual({ items: [], cursor: null });
    await a.setHistory(true, Date.now() + 2);
    expect((await (await a.get()).json()).items).toEqual([meeting()]);
  });

  it("merges duplicates by UUID and timestamp with deletion winning ties", async () => {
    const a = await setup();
    await a.setHistory(true);
    const old = meeting();
    const next = { ...old, clientId: meeting(15).clientId.toUpperCase(), updatedAt: old.updatedAt + 1 };
    const stale = { ...next, title: "Stale", updatedAt: old.updatedAt };
    const deleted = { ...next, deleted: true };
    expect((await a.put([next, stale, deleted, next, old])).status).toBe(204);
    const { items } = await (await a.get()).json();
    expect(items).toHaveLength(2);
    expect(items).toContainEqual({ ...deleted, clientId: next.clientId.toLowerCase(), title: null,
      summary: null, notes: null, transcript: "" });
    const restored = { ...next, updatedAt: next.updatedAt + 1, title: "Restored" };
    expect((await a.put([restored])).status).toBe(204);
    expect((await (await a.get()).json()).items).toContainEqual({ ...restored, clientId: next.clientId.toLowerCase() });
  });

  it("validates the whole batch before saving and rejects oversized UTF-16 and JSON payloads", async () => {
    const a = await setup();
    await a.setHistory(true);
    const good = meeting();
    for (const bad of [
      { ...good, clientId: "not-a-uuid" }, { ...good, durationSeconds: -1 }, { ...good, summary: undefined },
      { ...good, audio: "never accepted" }, { ...good, title: "x".repeat(201) }, { ...good, folder: "x".repeat(61) },
      { ...good, transcript: "x".repeat(400_001) }, { ...good, notes: "x".repeat(100_001) },
      { ...good, summary: "x".repeat(100_001) }, { ...good, transcript: "界".repeat(300_000) },
      { ...good, transcript: "\u0000".repeat(130_000) },
    ]) {
      await error(await a.put([good, bad]), 400, "invalid_request");
    }
    await error(await a.put(Array.from({ length: 51 }, () => good)), 400, "invalid_request");
    expect((await (await a.get()).json()).items).toEqual([]);
    expect((await a.put([{ ...good, transcript: "x".repeat(400_000) }])).status).toBe(204);
  });

  it("paginates through all notes, scoped to the signed-in user", async () => {
    const a = await setup();
    await a.setHistory(true);
    const items = Array.from({ length: 50 }, (_, index) => meeting(index));
    expect((await a.put(items)).status).toBe(204);
    const other = await account(a.t, "other-account", "c".repeat(64));
    await a.t.fetch("/v1/sync", request("PUT", { historyEnabled: true }, other.token));
    expect((await a.t.fetch(meetingPath, request("PUT", { items: [meeting(100)] }, other.token))).status).toBe(204);
    const pulled = [];
    let cursor: string | null = null;
    do {
      const page = await (await a.get(cursor ?? undefined)).json();
      pulled.push(...page.items);
      cursor = page.cursor;
    } while (cursor && pulled.length <= 50);
    expect(new Set(pulled.map(({ clientId }) => clientId))).toEqual(new Set(items.map(({ clientId }) => clientId)));
    expect(cursor).toBeNull();
  });

  it("clears meetings immediately, prevents stale retries and purges storage in batches", async () => {
    const a = await setup();
    await a.setHistory(true);
    const items = Array.from({ length: 9 }, (_, index) => meeting(index));
    await a.put(items);
    expect((await a.clear()).status).toBe(204);
    await error(await a.put(items), 403, "history_disabled");
    const { historyEnabledUpdatedAt } = await (await a.t.fetch("/v1/sync", request("GET", undefined, a.token))).json();
    vi.setSystemTime(Math.ceil(historyEnabledUpdatedAt) + 1_000);
    expect(await (await a.setHistory(true)).json()).toMatchObject({ historyEnabled: true });
    expect((await a.put(items)).status).toBe(204);
    expect((await (await a.get()).json()).items).toEqual([]);
    expect((await a.put([meeting(1, Date.now() + 2)])).status).toBe(204);
    await a.t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await a.t.run((ctx) => ctx.db.query("meetings").collect())).toHaveLength(1);
    expect((await a.clear("/v1/sync/history")).status).toBe(204);
    await a.t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await a.t.run((ctx) => ctx.db.query("meetings").collect())).toHaveLength(0);
  });
});

describe("device and browser authentication", () => {
  it("stores the iOS platform and never grants a Mac trial to its per-install hash", async () => {
    const { t, code } = await link();
    const body = redeemBody(code);
    await error(await t.fetch("/v1/devices/redeem", request("POST", { ...body, platform: "iphone" })), 400, "invalid_request");
    const redeemed = await t.fetch("/v1/devices/redeem", request("POST", { ...body, platform: "ios" }));
    expect(redeemed.status).toBe(200);
    const { token } = await redeemed.json();
    expect(await t.run((ctx) => ctx.db.query("devices").unique())).toMatchObject({ platform: "ios" });
    expect(await t.run((ctx) => ctx.db.query("trialLedger").collect())).toEqual([]);
    expect(await t.run((ctx) => ctx.db.query("users").unique())).not.toHaveProperty("trialCandidate");
    expect(await t.run((ctx) => ctx.db.query("entitlements").collect())).toEqual([]);
    await t.mutation(internal.devices.me, { tokenHash: await digest(token), trialCap: 5 });
    expect(await t.run((ctx) => ctx.db.query("trialLedger").collect())).toEqual([]);
    const mac = await link(t);
    expect((await t.fetch("/v1/devices/redeem", request("POST", redeemBody(mac.code)))).status).toBe(200);
    expect((await t.run((ctx) => ctx.db.query("devices").collect())).map(({ platform }) => platform)).toEqual(["ios", "macos"]);
    expect(await t.run((ctx) => ctx.db.query("trialLedger").collect())).toHaveLength(1);
  });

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
    expect([plan, notice, syncEnabled]).toEqual(["free", "trial_over", true]);
    const device = await t.run((ctx) => ctx.db.query("devices").first());
    expect(device?.expiresAt).toBe(Date.now() + 90 * day);
    const retried = await t.fetch("/v1/me", request("GET", undefined, token));
    expect(await retried.json()).toMatchObject({ rotatedToken });
    expect((await t.fetch("/v1/me", request("GET", undefined, rotatedToken))).status).toBe(200);
    await error(await t.fetch("/v1/me", request("GET", undefined, token)), 401, "invalid_token");
    expect((await t.fetch("/v1/devices/signout", request("POST", undefined, rotatedToken))).status).toBe(204);
    await error(await t.fetch("/v1/me", request("GET", undefined, rotatedToken)), 401, "invalid_token");
  });

  it("expires an unconfirmed rotation after 24 hours", async () => {
    const { t, token } = await account();
    vi.setSystemTime(Date.now() + 30 * day + 1_000);
    const rotated = await (await t.fetch("/v1/me", request("GET", undefined, token))).json();
    expect(rotated.rotatedToken).toBeTruthy();
    vi.setSystemTime(Date.now() + day + 1_000);
    await error(await t.fetch("/v1/me", request("GET", undefined, token)), 401, "invalid_token");
    expect((await t.fetch("/v1/me", request("GET", undefined, rotated.rotatedToken))).status).toBe(200);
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
    const forwarded: { name: string; size: number; type: string }[] = [];
    const forwardedJson: unknown[] = [];
    const upstream = vi.fn(async (url: string, init: RequestInit) => {
      expect(new Headers(init.headers).get("Authorization")).toBe("Bearer fixture-openrouter");
      if (url === "https://openrouter.ai/api/v1/audio/transcriptions") {
        if (init.body instanceof Blob) forwardedJson.push(JSON.parse(await init.body.text()));
        if (init.body instanceof FormData) {
          const file = init.body.get("file");
          expect(file).toBeInstanceOf(Blob);
          forwarded.push({ name: (file as File).name, size: (file as Blob).size, type: (file as Blob).type });
        }
        return Response.json(audio);
      }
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
    expect(forwardedJson).toEqual([{
      model: "openai/gpt-transcribe", input_audio: { data: wav.toString("base64"), format: "wav" },
      provider: { options: { openai: { languages: ["sv", "en"] } } },
    }]);
    await error(await t.fetch("/v1/transcribe", request("POST", {
      model: "openai/gpt-transcribe", input_audio: { format: "wav", data: "not\"base64" },
    }, token)), 400, "invalid_request");
    await error(await t.fetch("/v1/transcribe", request("POST", {
      model: "openai/gpt-transcribe", input_audio: { format: "wav", data: "A".repeat(12_000_000) },
    }, token)), 413, "too_large");
    const form = new FormData();
    form.set("model", "openai/gpt-transcribe");
    form.set("file", new Blob([new Uint8Array(wav)], { type: "audio/wav" }), "voice.wav");
    const multipart = await t.fetch("/v1/transcribe", { method: "POST", headers: { Authorization: "Bearer " + token }, body: form });
    expect(await multipart.json()).toEqual(audio);
    // Regression: the live Convex runtime dropped a re-used parsed File, so the relay must forward fresh audio bytes.
    expect(forwarded).toEqual([{ name: "audio.wav", size: wav.length, type: "audio/wav" }]);
    const polished = await t.fetch("/v1/polish", request("POST", polish, token));
    expect(await polished.json()).toEqual(text);
    expect(upstream).toHaveBeenCalledTimes(3);
    const usage = await t.run((ctx) => ctx.db.query("usage").first());
    expect(usage).toMatchObject({ audioSeconds: 2.468, polishTokensIn: 17, polishTokensOut: 8, pendingAudioSeconds: 0 });
    expect(usage?.costUsd).toBeCloseTo(0.0015);
    const month = await t.run((ctx) => ctx.db.query("trialMonths").first());
    expect(month?.spentUsd).toBeCloseTo(0.0015);
  });

  it("caps polish output and fails over without consuming audio on an upstream 5xx", async () => {
    const { t, token } = await account();
    const upstream = vi.fn(async (_url: string, init: RequestInit) => {
      if (typeof init.body === "string" && JSON.parse(init.body).messages) {
        expect(JSON.parse(init.body).max_tokens).toBe(256);
      }
      return Response.json({}, { status: 503 });
    });
    vi.stubGlobal("fetch", upstream);
    await error(await t.fetch("/v1/polish", request("POST", polish, token)), 502, "upstream");
    const audio = { model: "openai/gpt-transcribe", input_audio: { format: "wav", data: fixtureWav().toString("base64") } };
    await error(await t.fetch("/v1/transcribe", request("POST", audio, token)), 502, "upstream");
    const usage = await t.run((ctx) => ctx.db.query("usage").first());
    expect(usage).toMatchObject({ audioSeconds: 0, pendingAudioSeconds: 0, costUsd: 0 });
    expect(upstream).toHaveBeenCalledTimes(2);
  });

  it("bounds audio reservation by payload size even if the format declares a very short duration", async () => {
    const a = await account();
    const periodStart = Date.now() - day;
    await paid(a, periodStart);
    await a.t.run((ctx) => ctx.db.insert("usage", {
      userId: a.userId, periodStart, audioSeconds: 53_999.8, pendingAudioSeconds: 0, costUsd: 0,
      polishTokensIn: 0, polishTokensOut: 0,
    }));
    const wave = fixtureWav();
    wave.writeUInt32LE(192_000, 24);
    wave.writeUInt32LE(384_000, 28);
    const payload = { model: "openai/gpt-transcribe", input_audio: { format: "wav", data: wave.toString("base64") } };
    await error(await a.t.fetch("/v1/transcribe", request("POST", payload, a.token)), 402, "quota_reached");
    expect(noNetwork).not.toHaveBeenCalled();
  });

  it("meters all 15 hours of 32 kbps AAC and typical polish within the Pro budget", async () => {
    const a = await account();
    await paid(a);
    // ADTS fixture at the Mac encoder's 16 kHz, mono, 32 kbps settings.
    // Each 256-byte frame represents 1,024 samples (64 ms). Audio content is
    // synthetic because Convex only parses the frames and OpenRouter is stubbed.
    const clipSeconds = 600;
    const audio = Buffer.alloc(clipSeconds * 4_000);
    const header = [0xff, 0xf1, 0x60, 0x40, 0x10, 0x1f, 0xfc];
    for (let offset = 0; offset < audio.length; offset += 256) audio.set(header, offset);
    const audioBody = { model: "openai/gpt-transcribe", input_audio: { format: "aac", data: audio.toString("base64") } };
    const transcription = request("POST", audioBody, a.token);
    const typicalPolish = request("POST", { ...polish, max_tokens: 4_096, messages: [
      polish.messages[0], { role: "user", content: "A typical dictation. ".repeat(600) },
    ] }, a.token);
    let transcriptions = 0;
    vi.stubGlobal("fetch", async (url: string) => {
      if (url.endsWith("/audio/transcriptions")) {
        transcriptions++;
        return Response.json(transcriptions % 2
          ? { text: "Approved fixture.", usage: { seconds: clipSeconds, cost: 0.045 } }
          : { text: "Approved fixture." });
      }
      if (url.endsWith("/chat/completions")) return Response.json({
        choices: [{ message: { content: "Polished fixture." } }],
        usage: { prompt_tokens: 3_000, completion_tokens: 2_500 },
      });
      throw new Error("Unmocked OpenRouter route");
    });
    for (let i = 0; i < 90; i++) {
      expect((await a.t.fetch("/v1/polish", typicalPolish)).status).toBe(200);
      expect((await a.t.fetch("/v1/transcribe", transcription)).status).toBe(200);
    }
    const usage = await a.t.run((ctx) => ctx.db.query("usage").first());
    expect(usage?.audioSeconds).toBeCloseTo(54_000, 1);
    expect(usage?.costUsd).toBeCloseTo(90 * (0.045 + 0.00155), 6);
    expect(usage?.costUsd).toBeLessThan(6);
    await error(await a.t.fetch("/v1/transcribe", transcription), 402, "quota_reached");
    expect(transcriptions).toBe(90);
  }, 90_000);

  it("rejects polish after paid spending, in-flight reservations, or trial ledger spending reach the cap", async () => {
    const a = await account();
    const claim = await a.t.run((ctx) => ctx.db.query("trialLedger").first());
    await a.t.run((ctx) => ctx.db.patch(claim!._id, { spentUsd: 0.65 }));
    await error(await a.t.fetch("/v1/polish", request("POST", polish, a.token)), 402, "trial_over");
    const periodStart = Date.now() - day;
    await paid(a, periodStart);
    const usageId = await a.t.run((ctx) => ctx.db.insert("usage", {
      userId: a.userId, periodStart, audioSeconds: 0, pendingAudioSeconds: 0, costUsd: 5.9,
      polishTokensIn: 0, polishTokensOut: 0,
    }));
    await a.t.run((ctx) => ctx.db.insert("relayReservations", {
      userId: a.userId, usageId, audioSeconds: 0, reservedUsd: 0.09999,
    }));
    await error(await a.t.fetch("/v1/polish", request("POST", polish, a.token)), 402, "quota_reached");
    await a.t.run((ctx) => ctx.db.patch(usageId, { costUsd: 6 }));
    await error(await a.t.fetch("/v1/polish", request("POST", polish, a.token)), 402, "quota_reached");
    expect(noNetwork).not.toHaveBeenCalled();
  });

  it("blocks Gmail aliases, Apple relay bursts and a sixth trial from one address in a day", async () => {
    const a = await account(create().withRequestMetadata({ ip: "192.0.2.1" }), "gmail", "1".repeat(64), "a.b+first@gmail.com");
    const alias = await account(a.t, "alias", "2".repeat(64), "ab+second@googlemail.com");
    await error(await a.t.fetch("/v1/polish", request("POST", polish, alias.token)), 403, "no_entitlement");
    await account(a.t, "apple1", "3".repeat(64), "one@privaterelay.appleid.com");
    const apple2 = await account(a.t, "apple2", "4".repeat(64), "two@privaterelay.appleid.com");
    await error(await a.t.fetch("/v1/polish", request("POST", polish, apple2.token)), 503, "trial_paused");
    for (const index of [5, 6, 7]) await account(a.t, "normal" + index, String(index).repeat(64));
    const next = await account(a.t, "normal8", "8".repeat(64));
    await error(await a.t.fetch("/v1/polish", request("POST", polish, next.token)), 503, "trial_paused");
    expect(await a.t.run((ctx) => ctx.db.query("trialLedger").collect())).toHaveLength(5);
  });

  it("does not pool unrelated trials in a shared counter when Convex has no IP", async () => {
    const t = create().withRequestMetadata({ ip: null });
    for (let index = 0; index < 6; index++) await account(t, "unknown-ip-" + index, String(index).repeat(64));
    expect(await t.run((ctx) => ctx.db.query("trialLedger").collect())).toHaveLength(6);
    expect(await t.run((ctx) => ctx.db.query("trialRate").collect())).toHaveLength(0);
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

  it("distinguishes usage exhaustion from a temporary global budget pause", async () => {
    const a = await account();
    const trial = await a.t.run((ctx) => ctx.db.query("entitlements").first());
    await a.t.run((ctx) => ctx.db.insert("usage", {
      userId: a.userId, periodStart: trial!.periodStart, audioSeconds: 5_400,
      pendingAudioSeconds: 0, polishTokensIn: 0, polishTokensOut: 0, costUsd: 0,
    }));
    await error(await a.t.fetch("/v1/polish", request("POST", polish, a.token)), 402, "trial_over");
    const b = await account(a.t, "new", "b".repeat(64));
    await a.t.run((ctx) => ctx.db.insert("trialMonths", { month: "2026-12", spentUsd: 5, reservedUsd: 0 }));
    await error(await a.t.fetch("/v1/polish", request("POST", polish, b.token)), 503, "trial_paused");
    const c = await account(a.t, "cap-blocked", "c".repeat(64));
    await error(await a.t.fetch("/v1/polish", request("POST", polish, c.token)), 503, "trial_paused");
    expect(await (await a.t.fetch("/v1/me", request("GET", undefined, c.token))).json()).toMatchObject({ plan: "free" });
    vi.setSystemTime(new Date("2027-01-02T12:00:00Z"));
    expect(await (await a.t.fetch("/v1/me", request("GET", undefined, c.token))).json()).toMatchObject({ plan: "trial" });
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
  it("counts active words separately and prunes deletion markers after 90 days", async () => {
    const a = await account();
    await paid(a);
    for (let start = 0; start < 2_000; start += 250) {
      await a.t.run(async (ctx) => {
        for (let index = start; index < start + 250; index++) {
          await ctx.db.insert("dictionary", {
            userId: a.userId, word: "old-" + index, deleted: true, updatedAt: Date.now() - 91 * day,
          });
        }
      });
    }
    const response = await a.t.fetch("/v1/sync", request("PUT", {
      dictionary: { new: { deleted: false, updatedAt: Date.now() } },
    }, a.token));
    expect(response.status).toBe(200);
    await a.t.mutation(internal.sync.pruneDictionaryMarkers, {});
    await a.t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await a.t.run((ctx) => ctx.db.query("dictionary").collect())).toMatchObject([{ word: "new", deleted: false }]);
  });

  it("allows every account, merges entries, and retains per-word deletion markers", async () => {
    const a = await account();
    // Free accounts sync too (owner, 2026-12-13).
    expect((await a.t.fetch("/v1/sync", request("GET", undefined, a.token))).status).toBe(200);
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
      historyEnabled: false, historyEnabledUpdatedAt: 0,
    });
  });

  it("syncs text after opt-in and blocks cached state or entries from restoring deleted history", async () => {
    const a = await account();
    await paid(a);
    const entry = { clientId: "123", text: "Hello Hum.", createdAt: Date.now() - 1, appName: "Notes", wordCount: 2 };
    const upload = (items: object[]) => a.t.fetch("/v1/sync/history", request("POST", { items }, a.token));
    const change = (updatedAt?: number) => a.t.fetch("/v1/sync", request("PUT", {
      historyEnabled: true, historyEnabledUpdatedAt: updatedAt,
    }, a.token));
    await error(await upload([entry]), 403, "history_disabled");
    expect((await change()).status).toBe(200);
    await error(await upload([{ ...entry, audio: "never accepted" }]), 400, "invalid_request");
    expect((await upload([entry, entry])).status).toBe(204);
    const read = () => a.t.fetch("/v1/sync/history", request("GET", undefined, a.token));
    expect(await (await read()).json()).toEqual({ items: [entry], cursor: null });
    expect((await a.t.fetch("/v1/sync/history", request("DELETE", undefined, a.token))).status).toBe(204);
    expect(await (await change(entry.createdAt)).json()).toMatchObject({ historyEnabled: false });
    const state = await a.t.fetch("/v1/sync", request("GET", undefined, a.token));
    const { historyEnabled, historyEnabledUpdatedAt } = await state.json();
    expect(historyEnabled).toBe(false);
    vi.setSystemTime(Math.ceil(historyEnabledUpdatedAt) + 1_000);
    expect(await (await change()).json()).toMatchObject({ historyEnabled: true });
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
  it("blocks a remotely active subscription and reuses an open checkout for its owner", async () => {
    const a = await account();
    let active: object[] = [{ id: "active-without-webhook" }];
    const remote = vi.fn(async (url: string) => {
      if (url.endsWith("/products/fixture-month")) return Response.json({ organization_id: org, recurring_interval: "month" });
      if (url.endsWith("/state")) return Response.json({
        organization_id: org, external_id: a.userId, id: "buyer", active_subscriptions: active,
      });
      if (url.endsWith("/checkouts/")) return Response.json({
        id: "checkout", organization_id: org, expires_at: new Date(Date.now() + day).toISOString(),
        url: polarFront + "/checkout/" + Date.now(),
      });
      throw new Error("Unmocked Polar route");
    });
    vi.stubGlobal("fetch", remote);
    const checkout = () => a.t.fetch("/v1/checkout", request("POST", { interval: "month" }, a.token));
    await error(await checkout(), 409, "conflict");
    expect(remote.mock.calls.some(([url]) => url.endsWith("/checkouts/"))).toBe(false);
    active = [];
    vi.setSystemTime(Date.now() + 61_000);
    const first = await checkout();
    expect(first.status).toBe(200);
    const { url } = await first.json();
    vi.setSystemTime(Date.now() + 61_000);
    const reopened = await checkout();
    expect(reopened.status).toBe(200);
    expect(await reopened.json()).toEqual({ url });
    expect(remote.mock.calls.filter(([url]) => url.endsWith("/checkouts/"))).toHaveLength(1);
    vi.setSystemTime(Date.now() + day);
    const replacement = await checkout();
    expect(replacement.status).toBe(200);
    expect((await replacement.json()).url).not.toBe(url);
  });

  it("recovers a legacy open checkout only for its matched account", async () => {
    const a = await account();
    const b = await account(a.t, "other-account", "b".repeat(64));
    const expiration = Date.now() + day;
    await a.t.run(async (ctx) => {
      for (const userId of [a.userId, b.userId]) {
        await ctx.db.patch(userId, { checkoutId: "legacy", checkoutUntil: expiration });
      }
    });
    vi.stubGlobal("fetch", async (url: string) => {
      if (url.endsWith("/state")) return new Response(null, { status: 404 });
      if (url.endsWith("/checkouts/legacy")) return Response.json({
        organization_id: org, status: "open", product_id: "fixture-month", metadata: { hum_account: a.userId },
        expires_at: new Date(expiration).toISOString(), url: polarFront + "/checkout/legacy",
      });
      throw new Error("Unmocked Polar route");
    });
    await error(await a.t.fetch("/v1/checkout", request("POST", { interval: "month" }, b.token)), 409, "conflict");
    const checkout = await a.t.fetch("/v1/checkout", request("POST", { interval: "month" }, a.token));
    expect(await checkout.json()).toEqual({ url: polarFront + "/checkout/legacy" });
    expect(await a.t.run((ctx) => ctx.db.get(a.userId))).toMatchObject({ checkoutUrl: polarFront + "/checkout/legacy" });
  });

  it("creates a checkout for a different interval and resumes it on retry", async () => {
    const a = await account();
    const created: string[] = [];
    vi.stubGlobal("fetch", async (url: string, init: RequestInit) => {
      if (url.endsWith("/state")) return new Response(null, { status: 404 });
      if (url.endsWith("/products/fixture-month")) return Response.json({ organization_id: org, recurring_interval: "month" });
      if (url.endsWith("/products/fixture-year")) return Response.json({ organization_id: org, recurring_interval: "year" });
      if (url.endsWith("/checkouts/")) {
        const [product] = JSON.parse(String(init.body)).products;
        created.push(product);
        return Response.json({
          organization_id: org, id: product, expires_at: new Date(Date.now() + day).toISOString(),
          url: polarFront + "/checkout/" + product,
        });
      }
      throw new Error("Unmocked Polar route");
    });
    const checkout = (interval: string) => a.t.fetch("/v1/checkout", request("POST", { interval }, a.token));
    for (const interval of ["month", "year", "year"]) {
      const response = await checkout(interval);
      expect(response.status).toBe(200);
      expect(await response.json()).toEqual({ url: polarFront + "/checkout/fixture-" + interval });
    }
    expect(created).toEqual(["fixture-month", "fixture-year"]);
    expect(await a.t.run((ctx) => ctx.db.get(a.userId))).toMatchObject({ checkoutInterval: "year" });
  });

  it.each(["profile", "cron"])("recovers a missed renewal through %s", async (path) => {
    const a = await account();
    const ended = Date.now() - day;
    await paid(a, ended - 30 * day, ended);
    const nextEnd = ended + 30 * day;
    const remote = vi.fn(async (url: string) => {
      if (url.endsWith("/state")) return Response.json({
        organization_id: org, external_id: a.userId, id: "buyer", active_subscriptions: [{
          product_id: "fixture-month", status: "active", id: "subscription",
          current_period_start: new Date(ended).toISOString(), current_period_end: new Date(nextEnd).toISOString(),
        }],
      });
      if (url.includes("/subscriptions/?")) return Response.json({ items: [] });
      if (url.includes("/orders/?")) return Response.json({ items: [{ status: "paid" }] });
      throw new Error("Unmocked Polar route");
    });
    vi.stubGlobal("fetch", remote);
    if (path === "cron") await a.t.action(internal.billingRefresh.daily, {});
    const profile = () => a.t.fetch("/v1/me", request("GET", undefined, a.token));
    expect(await (await profile()).json()).toMatchObject({ plan: "pro", periodEnd: nextEnd });
    expect(await (await profile()).json()).toMatchObject({ plan: "pro" });
    expect(remote.mock.calls.filter(([url]) => url.endsWith("/state"))).toHaveLength(1);
  });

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
        return Response.json({ organization_id: org, id: "checkout", expires_at: new Date(Date.now() + day).toISOString(), url: polarFront + "/checkout/1" });
      }
      if (path.endsWith("/state")) return Response.json({ organization_id: org, external_id: a.userId, id: "buyer", active_subscriptions: [] });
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

  it.each([false, true])("keeps the oldest Hum subscription and refunds duplicates once (order lookup outage: %s)", async (outage) => {
    const a = await account();
    const now = Date.now();
    const subscription = (id: string, product: string, createdAt: number, periodEnd: number) => ({
      id, product_id: product, status: "active", created_at: new Date(createdAt).toISOString(),
      current_period_start: new Date(now - day).toISOString(), current_period_end: new Date(periodEnd).toISOString(),
    });
    const olderEnd = now + 29 * day;
    const older = subscription("older-month", "fixture-month", now - 60 * day, olderEnd);
    const newer = subscription("newer-year", "fixture-year", now - day, now + 364 * day);
    const other = subscription("other", "unrelated-product", now - 90 * day, now + 29 * day);
    const refundCounts = new Map<string, number>();
    let revoked = 0;
    let failOrders = outage;
    vi.stubGlobal("fetch", async (input: string, init: RequestInit) => {
      expect(input.startsWith(polarApi)).toBe(true);
      const url = new URL(input);
      if (url.pathname.endsWith("/state")) return Response.json({
        organization_id: org, external_id: a.userId, id: "buyer",
        active_subscriptions: revoked ? [other, older] : [newer, other, older],
      });
      if (url.pathname.endsWith("/subscriptions/")) return Response.json({ items: [] });
      if (url.pathname.endsWith("/subscriptions/newer-year")) {
        if (init.method === "DELETE") revoked++;
        return Response.json({ status: revoked ? "canceled" : "active" });
      }
      if (url.pathname.endsWith("/orders/")) {
        const id = url.searchParams.get("subscription_id");
        if (id === "older-month") return Response.json({ items: [{ status: "paid" }] });
        expect(id).toBe("newer-year");
        expect(revoked).toBe(1);
        if (failOrders) {
          failOrders = false;
          return new Response(null, { status: 503 });
        }
        return Response.json({ items: [{ id: "year-order", status: "partially_refunded" }], pagination: { max_page: 1 } });
      }
      if (/\/orders\/(year-order|late-year-order)$/.test(url.pathname)) return Response.json({
        organization_id: org, product_id: "fixture-year", subscription_id: "newer-year",
        status: "partially_refunded", net_amount: 7200, refunded_amount: 200,
        customer: { external_id: a.userId },
      });
      if (url.pathname.endsWith("/refunds/") && init.method === "GET") return Response.json({ items: [] });
      if (url.pathname.endsWith("/refunds/") && init.method === "POST") {
        const body = JSON.parse(String(init.body));
        expect(body).toMatchObject({ amount: 7000, reason: "duplicate", metadata: { hum_duplicate_subscription: true } });
        const count = (refundCounts.get(body.order_id) ?? 0) + 1;
        refundCounts.set(body.order_id, count);
        return Response.json({ id: body.order_id + "-" + count, status: "pending" });
      }
      throw new Error("Unmocked Polar route");
    });

    const send = async (id: string, type = "subscription.active", data: object = {}) => {
      const body = JSON.stringify({ type, data: { organization_id: org, customer: { external_id: a.userId }, ...data } });
      return a.t.fetch("/polar/webhook", await signed(body, id));
    };
    const initial = await send("two-active");
    if (outage) {
      await error(initial, 502, "upstream");
      vi.setSystemTime(Date.now() + 11 * 60_000);
      await a.t.action(internal.billingRefresh.retryDuplicates, {});
    } else expect(initial.status).toBe(204);
    expect(revoked).toBe(1);
    expect(refundCounts.get("year-order")).toBe(1);
    expect((await send("two-active")).status).toBe(204);
    expect((await send("paid-late", "order.paid", { id: "late-year-order", subscription_id: "newer-year" })).status).toBe(204);
    expect((await send("paid-late-replay", "order.paid", { id: "late-year-order", subscription_id: "newer-year" })).status).toBe(204);
    expect(refundCounts.get("late-year-order")).toBe(1);

    expect((await send("refund-failed", "refund.updated", {
      id: "year-order-1", order_id: "year-order", status: "failed", metadata: { hum_duplicate_subscription: true },
    })).status).toBe(204);
    await a.t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(refundCounts).toEqual(new Map([["year-order", 2], ["late-year-order", 1]]));
    expect(revoked).toBe(1);
    const profile = await a.t.fetch("/v1/me", request("GET", undefined, a.token));
    expect(await profile.json()).toMatchObject({ plan: "pro", periodEnd: olderEnd });
  });

  it.each(["deleted", "unknown"])("revokes and refunds a late paid checkout for a %s account once", async (kind) => {
    const a = await account();
    const externalId = kind === "deleted" ? a.userId : "unknown-hum-account";
    if (kind === "deleted") {
      await a.t.run((ctx) => ctx.db.patch(a.userId, { checkoutId: "open-checkout", checkoutUntil: Date.now() + day }));
      expect(await a.t.mutation(internal.accounts.beginDeletion, { clerkUserId: "clerk-fixture" })).toEqual({ userId: a.userId });
      const deleted = await a.t.run((ctx) => ctx.db.get(a.userId));
      expect(deleted).not.toHaveProperty("checkoutUntil");
    }
    const vendor = vi.fn(async (url: string, init: RequestInit) => {
      if (url === polarApi + "/orders/late-order") return Response.json({
        organization_id: org, product_id: "fixture-month", subscription_id: "late-subscription", status: "paid",
        metadata: { hum_account: externalId }, net_amount: 800, customer: { external_id: null },
      });
      if (url === polarApi + "/subscriptions/late-subscription" && init.method === "DELETE") return Response.json({ status: "canceled" });
      if (url.includes("/refunds/?")) return Response.json({ items: [] });
      if (url === polarApi + "/refunds/" && init.method === "POST") {
        expect(JSON.parse(String(init.body))).toMatchObject({ order_id: "late-order", amount: 800 });
        return Response.json({ id: "refund-one", status: "pending" });
      }
      throw new Error("Unmocked Polar route");
    });
    vi.stubGlobal("fetch", vendor);
    vi.setSystemTime(Date.now() + 1_000);
    const body = JSON.stringify({ type: "order.paid", timestamp: new Date().toISOString(), data: {
      organization_id: org, id: "late-order", customer: { external_id: null }, metadata: { hum_account: externalId },
    } });
    for (const id of ["late-paid", "retry-paid"]) expect((await a.t.fetch("/polar/webhook", await signed(body, id))).status).toBe(204);
    expect(vendor.mock.calls.filter(([url]) => url.endsWith("/refunds/"))).toHaveLength(1);
    expect(vendor.mock.calls.filter(([url]) => url.endsWith("/subscriptions/late-subscription"))).toHaveLength(1);
    expect(await a.t.run((ctx) => ctx.db.query("rejectedOrders").first())).toMatchObject({
      refunded: true, refundStatus: "pending", refundId: "refund-one",
    });
    const refundUpdate = (id: string, status: string) => JSON.stringify({ type: "refund.updated", data: {
      id, order_id: "late-order", organization_id: org, status, metadata: { hum_closed_account: true },
    } });
    expect((await a.t.fetch("/polar/webhook", await signed(refundUpdate("different-refund", "failed"), "other-refund"))).status).toBe(204);
    expect(await a.t.run((ctx) => ctx.db.query("rejectedOrders").first())).toMatchObject({ refundStatus: "pending" });
    const terminal = kind === "deleted" ? "succeeded" : "failed";
    expect((await a.t.fetch("/polar/webhook", await signed(refundUpdate("refund-one", terminal), "refund-update"))).status).toBe(204);
    expect(await a.t.run((ctx) => ctx.db.query("rejectedOrders").first())).toMatchObject({
      refunded: terminal === "succeeded", refundStatus: terminal,
    });
  });

  it("retries a signed failed refund immediately, recovers via cron, and alerts once at the retry limit", async () => {
    const t = create();
    await t.run((ctx) => ctx.db.insert("rejectedOrders", {
      orderId: "retry-order", accountId: "closed-account", paidAt: Date.now(),
      leaseUntil: 0, refunded: true, refundStatus: "pending", refundId: "refund-initial",
    }));
    let attempts = 0;
    vi.stubGlobal("fetch", async (url: string) => {
      if (url.endsWith("/orders/retry-order")) return Response.json({
        organization_id: org, product_id: "fixture-month", subscription_id: "closed-subscription", status: "paid",
        metadata: { hum_account: "closed-account" }, net_amount: 800, subscription: { status: "canceled", ended_at: "2026-12-09" },
      });
      if (url.includes("/refunds/?")) return Response.json({ items: [] });
      if (url.endsWith("/refunds/")) {
        attempts++;
        if (attempts === 1) return new Response(null, { status: 503 });
        return Response.json({ id: "refund-retry-" + attempts, status: attempts === 2 ? "failed" : "canceled" });
      }
      throw new Error("Unmocked Polar route");
    });
    const send = async (event: string, refundId: string, status: string) => {
      const body = JSON.stringify({ type: "refund.updated", data: {
        id: refundId, order_id: "retry-order", organization_id: org, status,
        metadata: { hum_closed_account: true },
      } });
      expect((await t.fetch("/polar/webhook", await signed(body, event))).status).toBe(204);
    };
    for (const id of ["failed-refund", "replayed-refund"]) await send(id, "refund-initial", "failed");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(attempts).toBe(1);
    const open = async () => (await t.query(internal.billing.listOpenOwnerAlerts, {
      paginationOpts: { cursor: null, numItems: 20 },
    })).page;
    expect(await open()).toEqual([]);
    for (let dayIndex = 0; dayIndex < 3; dayIndex++) {
      vi.setSystemTime(Date.now() + day);
      await t.action(internal.billingRefresh.retryRefunds, {});
    }
    expect(attempts).toBe(3);
    expect(await t.run((ctx) => ctx.db.query("rejectedOrders").first())).toMatchObject({
      retryCount: 3, refundStatus: "canceled",
    });
    expect(await open()).toEqual([expect.objectContaining({
      kind: "polar_refund_exhausted", account: "closed-account", order: "retry-order",
      createdAt: expect.any(Number), resolvedAt: null,
    })]);
    await send("replayed-cancellation", "refund-retry-3", "canceled");
    expect(await open()).toHaveLength(1);
    vi.setSystemTime(Date.now() + day);
    await send("completed-refund", "refund-retry-3", "succeeded");
    expect(await open()).toEqual([]);
    expect(await t.run((ctx) => ctx.db.query("ownerAlerts").first())).toMatchObject({ resolvedAt: Date.now() });
  });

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

    orders = [{ status: "partially_refunded" }];
    expect((await send("partial-refund")).status).toBe(204);
    expect(await me()).toMatchObject({ plan: "pro" });
    orders = [{ status: "paid" }];
    vi.setSystemTime(periodEnd);
    active = [];
    due = [{
      ...subscription, status: "past_due", past_due_at: null,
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
    expect(await me()).toMatchObject({ plan: "free", notice: "pro_ended", syncEnabled: true });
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
  await a.t.fetch("/v1/sync", request("PUT", { historyEnabled: true }, a.token));
  expect((await a.t.fetch(meetingPath, request("PUT", { items: [meeting()] }, a.token))).status).toBe(204);
  const remote = vi.fn(async (url: string, init: RequestInit) => {
    if (url.startsWith(polarApi) && url.endsWith("/state")) {
      return Response.json({ id: "buyer", organization_id: org, external_id: a.userId, active_subscriptions: [] });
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
  for (const table of ["users", "devices", "linkCodes", "usage", "entitlements", "meetings"] as const) {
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
  const live = { ...production, HUM_ENV: "production", HUM_PROD_SITE_URL: production.CONVEX_SITE_URL,
    CLERK_PROD_ISSUER: "https://clerk.hum.example.com", CLERK_PROD_SECRET: "sk_live_fixture",
    OPENROUTER_PROD_KEY: "fixture-live", ACCOUNT_PROD_ORIGIN: "https://hum.example.com" };
  expect(clerkSecret(live)).toBe("sk_live_fixture");
  expect(openRouterKey(live)).toBe("fixture-live");
  expect(openRouterKey({ ...live, CONVEX_SITE_URL: humDevSite })).toBeUndefined();
  expect(accountConfig(live.ACCOUNT_PROD_ORIGIN, {
    siteOrigin: live.ACCOUNT_PROD_ORIGIN, backendUrl: live.HUM_PROD_SITE_URL, clerkPublishableKey: "pk_live_fixture",
  })).toMatchObject({ polarOrigin: "https://polar.sh" });
  const a = await account();
  vi.stubEnv("CONVEX_SITE_URL", production.CONVEX_SITE_URL);
  await error(await a.t.fetch("/v1/polish", request("POST", {}, a.token)), 503, "offline");
  await error(await a.t.fetch("/v1/portal", request("POST", undefined, a.token)), 503, "offline");
  expect(noNetwork).not.toHaveBeenCalled();
});
