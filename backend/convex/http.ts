import { httpRouter } from "convex/server";
import { internal } from "./_generated/api";
import { httpAction, type ActionCtx } from "./_generated/server";
import { accountOrigin, clerkIssuer, setting, isDev, isProduction, trialCap } from "./lib/config";
import { canonicalTrialEmail, digest, keyedHash, opaque32, pkceVerifier, randomToken } from "./lib/crypto";
import { deviceHash, failure, HttpError, json, readJson, record } from "./lib/http";
import { createCheckout, createPortal, refreshBilling, webhook } from "./lib/polar";
import { relay } from "./relay";
import { meetingWriteBatch, parseMeetings } from "./sync";

const http = httpRouter();
type Handler = (ctx: ActionCtx, request: Request) => Promise<Response>;
type Method = "GET" | "POST" | "PUT" | "DELETE";

function route(method: Method, path: string, handler: Handler, browser = false) {
  function cors(request: Request) {
    const origin = accountOrigin(process.env);
    if (!origin || request.headers.get("Origin") !== origin) return null;
    return {
      "Access-Control-Allow-Origin": origin, "Access-Control-Allow-Methods": method,
      "Access-Control-Allow-Headers": "Authorization, Content-Type", Vary: "Origin",
    };
  }
  if (browser) http.route({
    method: "OPTIONS", path,
    handler: httpAction(async (_, request) => {
      const headers = cors(request);
      return headers ? new Response(null, { status: 204, headers }) : failure("invalid_token");
    }),
  });
  http.route({ method, path, handler: httpAction(async (ctx, request) => {
    if (!isDev(process.env) && !isProduction(process.env)) return failure("offline");
    const headers = browser ? cors(request) : null;
    if (browser && !headers) return failure("invalid_token");
    let response: Response;
    try {
      response = await handler(ctx, request);
    } catch (error) {
      response = failure(error instanceof HttpError ? error.code : "upstream");
    }
    if (!headers) return response;
    const wrapped = new Response(response.body, response);
    for (const [name, value] of Object.entries(headers)) wrapped.headers.set(name, value);
    return wrapped;
  }) });
}

const empty = () => new Response(null, { status: 204, headers: { "Cache-Control": "no-store" } });

async function clerkAccount(ctx: ActionCtx, displayMethod?: unknown) {
  const identity = await ctx.auth.getUserIdentity();
  const issuer = clerkIssuer(process.env);
  if (!identity || !issuer || identity.issuer !== issuer || identity.emailVerified !== true ||
    !identity.email || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(identity.email) || identity.email.length > 254) {
    throw new HttpError("invalid_token");
  }
  const method = identity.sign_in_method;
  return {
    clerkUserId: identity.subject,
    email: identity.email.trim().toLowerCase(),
    signInMethod: method === "apple" || method === "google" || method === "email" ? method
      : displayMethod === "apple" || displayMethod === "google" ? displayMethod : "email",
  };
}

async function webUser(ctx: ActionCtx) {
  const user = await ctx.runMutation(internal.accounts.open, await clerkAccount(ctx));
  if (!user) throw new HttpError("invalid_token");
  return user;
}

async function deviceUser(ctx: ActionCtx, request: Request) {
  const user = await ctx.runMutation(internal.devices.useToken, { tokenHash: await deviceHash(request) });
  if (!user) throw new HttpError("invalid_token");
  return user;
}

route("POST", "/web/devices/link", async (ctx, request) => {
  const { challenge, signInMethod } = await readJson(request);
  const identity = await clerkAccount(ctx, signInMethod);
  if (typeof challenge !== "string" || !opaque32.test(challenge)) return failure("invalid_request");
  const code = randomToken();
  const created = await ctx.runMutation(internal.devices.startLink, { ...identity, challenge, codeHash: await digest(code) });
  return created ? json({ code }) : failure("busy");
}, true);

route("POST", "/v1/devices/redeem", async (ctx, request) => {
  const { code, verifier, deviceName, macHash, platform = "macos" } = await readJson(request);
  if (platform !== "macos" && platform !== "ios") return failure("invalid_request");
  if (typeof code !== "string" || !opaque32.test(code) || typeof verifier !== "string" || !pkceVerifier.test(verifier) ||
    typeof deviceName !== "string" || !deviceName.trim() || deviceName.length > 120 || typeof macHash !== "string" ||
    !(/^[a-f0-9]{64}$/i.test(macHash) || opaque32.test(macHash))) return failure("invalid_code");
  const codeHash = await digest(code);
  const link = await ctx.runQuery(internal.devices.accountForLink, { codeHash });
  if (!link) return failure("invalid_code");
  const pepper = platform === "macos" ? setting(process.env, "TRIAL_ACCOUNT_PEPPER") : undefined;
  const ip = pepper ? (await ctx.meta.getRequestMetadata()).ip?.trim() : undefined;
  const normalizedMac = macHash.length === 64 ? macHash.toLowerCase() : macHash;
  const candidate = pepper ? {
    macHash: normalizedMac,
    accountHash: await keyedHash(pepper, canonicalTrialEmail(link.email)),
    legacyHash: await keyedHash(pepper, link.email),
    ipHash: ip ? await keyedHash(pepper, "trial-ip:" + ip) : undefined,
    apple: link.email.endsWith("@privaterelay.appleid.com"),
  } : undefined;
  const token = randomToken();
  const result = await ctx.runMutation(internal.devices.redeem, {
    codeHash, challenge: await digest(verifier), tokenHash: await digest(token), name: deviceName.trim(),
    macHash: normalizedMac, platform, email: link.email, candidate,
    trialCap: pepper ? trialCap(process.env) : 0,
  });
  return result ? json({ token, expiresAt: result.expiresAt }) : failure("invalid_code");
});

route("POST", "/v1/devices/signout", async (ctx, request) => {
  const revoked = await ctx.runMutation(internal.devices.revoke, { tokenHash: await deviceHash(request) });
  return revoked ? empty() : failure("invalid_token");
});

route("GET", "/v1/me", async (ctx, request) => {
  const tokenHash = await deviceHash(request);
  const user = await ctx.runQuery(internal.devices.deviceUser, { tokenHash });
  if (!user) return failure("invalid_token");
  await refreshBilling(ctx, user._id);
  const secret = setting(process.env, "DEVICE_ROTATION_SECRET") ?? setting(process.env, "TRIAL_ACCOUNT_PEPPER");
  const rotatedToken = secret ? await keyedHash(secret, "rotate-device:" + tokenHash) : undefined;
  const result = await ctx.runMutation(internal.devices.me, {
    tokenHash, nextHash: rotatedToken ? await digest(rotatedToken) : undefined, trialCap: trialCap(process.env),
  });
  if (!result) return failure("invalid_token");
  const { rotated, ...snapshot } = result;
  return json({ ...snapshot, ...(rotated ? { rotatedToken } : {}) });
});

route("POST", "/v1/transcribe", (ctx, request) => relay(ctx, request, "transcribe"));
route("POST", "/v1/polish", (ctx, request) => relay(ctx, request, "polish"));

route("POST", "/v1/checkout", async (ctx, request) => {
  const user = await deviceUser(ctx, request);
  const { interval } = await readJson(request);
  if (interval !== "month" && interval !== "year") return failure("invalid_request");
  return json(await createCheckout(ctx, user, interval));
});
route("POST", "/v1/portal", async (ctx, request) => json(await createPortal(await deviceUser(ctx, request))));
route("POST", "/polar/webhook", webhook);

type SyncSnapshot = {
  settings: { key: string; value: unknown; updatedAt: number }[];
  dictionary: { word: string; deleted: boolean; updatedAt: number }[];
  historyEnabled: boolean;
  historyEnabledUpdatedAt: number;
};

function syncResponse(result: SyncSnapshot) {
  return json({
    settings: Object.fromEntries(result.settings.map(({ key, ...entry }) => [key, entry])),
    dictionary: Object.fromEntries(result.dictionary.map(({ word, ...entry }) => [word, entry])),
    historyEnabled: result.historyEnabled,
    historyEnabledUpdatedAt: result.historyEnabledUpdatedAt,
  });
}

route("GET", "/v1/sync", async (ctx, request) => {
  const result = await ctx.runMutation(internal.sync.read, { tokenHash: await deviceHash(request) });
  return "error" in result ? failure(result.error) : syncResponse(result);
});

route("PUT", "/v1/sync", async (ctx, request) => {
  const tokenHash = await deviceHash(request);
  const body = await readJson(request, 96_000);
  const settings = Object.entries(record(body.settings ?? {})).map(([key, raw]) => {
    const { value, updatedAt } = record(raw);
    if (typeof updatedAt !== "number" || value === undefined) throw new HttpError("invalid_request");
    if (value && typeof value === "object" && (Array.isArray(value) || Object.entries(value)
      .some(([field, part]) => !/^[a-zA-Z][a-zA-Z0-9_]{0,31}$/.test(field) || typeof part === "object"))) {
      throw new HttpError("invalid_request");
    }
    return { key, value, updatedAt };
  });
  const dictionary = Object.entries(record(body.dictionary ?? {})).map(([word, raw]) => {
    const { deleted, updatedAt } = record(raw);
    if (typeof deleted !== "boolean" || typeof updatedAt !== "number") throw new HttpError("invalid_request");
    return { word, deleted, updatedAt };
  });
  const { historyEnabled } = body;
  if (historyEnabled !== undefined && typeof historyEnabled !== "boolean") return failure("invalid_request");
  const { historyEnabledUpdatedAt } = body;
  if (historyEnabledUpdatedAt !== undefined && typeof historyEnabledUpdatedAt !== "number") return failure("invalid_request");
  const result = await ctx.runMutation(internal.sync.merge, { tokenHash, settings, dictionary, historyEnabled, historyEnabledUpdatedAt });
  return "error" in result ? failure(result.error) : syncResponse(result);
});

route("POST", "/v1/sync/history", async (ctx, request) => {
  const tokenHash = await deviceHash(request);
  const { items } = await readJson(request, 1_000_000);
  if (!Array.isArray(items) || items.length > 50) return failure("invalid_request");
  const entries = items.map((item) => {
    const { clientId, text, createdAt, appName, wordCount, ...extra } = record(item);
    if (Object.keys(extra).length || typeof clientId !== "string" || typeof text !== "string" ||
      typeof createdAt !== "number" || typeof appName !== "string" || typeof wordCount !== "number") {
      throw new HttpError("invalid_request");
    }
    return { clientId, text, createdAt, appName, wordCount };
  });
  const result = await ctx.runMutation(internal.sync.uploadHistory, { tokenHash, items: entries });
  return result.error ? failure(result.error) : empty();
});

route("GET", "/v1/sync/history", async (ctx, request) => {
  const tokenHash = await deviceHash(request);
  const cursor = new URL(request.url).searchParams.get("cursor");
  if (cursor && cursor.length > 4096) return failure("invalid_request");
  const result = await ctx.runMutation(internal.sync.readHistory, { tokenHash, cursor });
  return "error" in result ? failure(result.error) : json(result);
});

route("DELETE", "/v1/sync/history", async (ctx, request) => {
  const result = await ctx.runMutation(internal.sync.deleteHistory, { tokenHash: await deviceHash(request) });
  return result.error ? failure(result.error) : empty();
});

route("GET", "/v1/sync/meetings", async (ctx, request) => {
  const tokenHash = await deviceHash(request);
  const cursor = new URL(request.url).searchParams.get("cursor");
  if (cursor && cursor.length > 4096) return failure("invalid_request");
  const result = await ctx.runMutation(internal.sync.readMeetings, { tokenHash, cursor });
  return "error" in result ? failure(result.error) : json(result);
});

route("PUT", "/v1/sync/meetings", async (ctx, request) => {
  const tokenHash = await deviceHash(request);
  const body = await readJson(request, 5_000_000).catch((error) => {
    if (error instanceof HttpError && error.code === "too_large") throw new HttpError("invalid_request");
    throw error;
  });
  const items = parseMeetings(body.items, Date.now());
  if (!items || Object.keys(body).length !== 1) return failure("invalid_request");
  // Bound transaction reads even when every existing document is near the byte limit.
  // Validate the entire request first. Idempotent merges allow safe retries.
  for (let start = 0; start < Math.max(items.length, 1); start += meetingWriteBatch) {
    const result = await ctx.runMutation(internal.sync.uploadMeetings, {
      tokenHash, items: items.slice(start, start + meetingWriteBatch),
    });
    if (result.error) return failure(result.error);
  }
  return empty();
});

route("DELETE", "/v1/sync/meetings", async (ctx, request) => {
  const result = await ctx.runMutation(internal.sync.deleteMeetings, { tokenHash: await deviceHash(request) });
  return result.error ? failure(result.error) : empty();
});

route("GET", "/web/account", async (ctx) => {
  const user = await webUser(ctx);
  const snapshot = await ctx.runQuery(internal.accounts.snapshot, { userId: user._id });
  return snapshot ? json(snapshot) : failure("invalid_token");
}, true);

route("POST", "/web/account/portal", async (ctx) => json(await createPortal(await webUser(ctx))), true);

route("POST", "/web/account/devices/revoke", async (ctx, request) => {
  const user = await webUser(ctx);
  const { id } = await readJson(request);
  if (typeof id !== "string") return failure("invalid_request");
  return await ctx.runMutation(internal.accounts.revokeDevice, { userId: user._id, id }) ? empty() : failure("invalid_request");
}, true);

route("DELETE", "/web/account/delete", async (ctx, request) => {
  const identity = await clerkAccount(ctx);
  const { confirm } = await readJson(request);
  if (confirm !== true) return failure("invalid_request");
  const job = await ctx.runMutation(internal.accounts.beginDeletion, { clerkUserId: identity.clerkUserId });
  if (!job) return empty();
  return await ctx.runAction(internal.accounts.finishDeletion, { userId: job.userId, attempt: 0 })
    ? empty() : json({ deletionPending: true }, 202);
}, true);

export default http;
