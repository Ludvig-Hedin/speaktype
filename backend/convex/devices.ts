import { v } from "convex/values";
import disposableDomains from "disposable-email-domains/index.json";
import { internalMutation, internalQuery, type MutationCtx } from "./_generated/server";
import type { Doc } from "./_generated/dataModel";
import { devicePlatform } from "./schema";
import { day, deviceAccount, loadAccess, touchDevice } from "./lib/access";

const throwaway = new Set(disposableDomains);

const trialCandidate = v.object({
  macHash: v.string(), accountHash: v.string(), legacyHash: v.string(), ipHash: v.optional(v.string()), apple: v.boolean(),
});

async function grantTrial(ctx: MutationCtx, user: Doc<"users">, candidate: Doc<"users">["trialCandidate"], cap: number, now: number) {
  if (!candidate || user.trialUsedAt !== null || cap <= 0) return;
  const paid = await ctx.db.query("entitlements").withIndex("by_user",
    (q) => q.eq("userId", user._id)).filter((q) => q.neq(q.field("source"), "trial")).first();
  if (paid) {
    await ctx.db.patch(user._id, { trialCandidate: undefined });
    return;
  }
  const { macHash, accountHash, legacyHash, ipHash, apple } = candidate;
  const macClaim = await ctx.db.query("trialLedger").withIndex("by_mac", (q) => q.eq("macHash", macHash)).first();
  const accountClaim = async (hash: string) => ctx.db.query("trialLedger")
    .withIndex("by_account", (q) => q.eq("accountHash", hash)).first();
  if (macClaim || await accountClaim(accountHash) || (legacyHash !== accountHash && await accountClaim(legacyHash))) {
    await ctx.db.patch(user._id, { trialCandidate: undefined });
    return;
  }
  const today = new Date(now).toISOString().slice(0, 10);
  const month = today.slice(0, 7);
  const budget = await ctx.db.query("trialMonths").withIndex("by_month", (q) => q.eq("month", month)).unique();
  if ((budget?.spentUsd ?? 0) + (budget?.reservedUsd ?? 0) + 0.003 > cap) return;
  const limits = [];
  if (ipHash) {
    limits.push({ key: "ip:" + ipHash, max: 5 });
    if (apple) limits.push({ key: "apple:" + ipHash, max: 1 });
  }
  if (apple) limits.push({ key: "apple", max: 25 });
  const counters = await Promise.all(limits.map(async ({ key, max }) => ({
    key, max, row: await ctx.db.query("trialRate").withIndex("by_day_key", (q) => q.eq("day", today).eq("key", key)).unique(),
  })));
  if (counters.some(({ max, row }) => (row?.count ?? 0) >= max)) return;
  for (const { key, row } of counters) {
    if (row) await ctx.db.patch(row._id, { count: row.count + 1 });
    else await ctx.db.insert("trialRate", { day: today, key, count: 1 });
  }
  await ctx.db.insert("trialLedger", { macHash, accountHash, userId: user._id, month, spentUsd: 0 });
  await ctx.db.patch(user._id, { trialUsedAt: now, trialCandidate: undefined });
  await ctx.db.insert("entitlements", {
    userId: user._id, source: "trial", status: "active", periodStart: now, periodEnd: now + 14 * day, externalId: null,
  });
}

export const startLink = internalMutation({
  args: {
    clerkUserId: v.string(), email: v.string(), signInMethod: v.string(),
    challenge: v.string(), codeHash: v.string(),
  },
  handler: async (ctx, { clerkUserId, email, signInMethod, challenge, codeHash }) => {
    const now = Date.now();
    const existing = await ctx.db.query("users").withIndex("by_clerk", (q) => q.eq("clerkUserId", clerkUserId)).unique();
    if (existing && (existing.deletedAt !== null || existing.deletionStartedAt !== undefined)) return false;
    const userId = existing?._id ?? await ctx.db.insert("users", {
      clerkUserId, email, signInMethod, createdAt: now, trialUsedAt: null, deletedAt: null,
    });
    if (existing) await ctx.db.patch(userId, { email, signInMethod });
    const recent = await ctx.db.query("linkCodes").withIndex("by_user", (q) => q.eq("userId", userId))
      .order("desc").take(12);
    if (recent.filter((row) => row.expiresAt > now).length >= 12) return false;
    await ctx.db.insert("linkCodes", { codeHash, userId, challenge, expiresAt: now + 60_000, usedAt: null });
    return true;
  },
});

export const redeem = internalMutation({
  args: {
    codeHash: v.string(), challenge: v.string(), tokenHash: v.string(), name: v.string(),
    macHash: v.string(), platform: v.optional(devicePlatform), email: v.string(), candidate: v.optional(trialCandidate), trialCap: v.number(),
  },
  handler: async (ctx, args) => {
    const now = Date.now();
    const link = await ctx.db.query("linkCodes").withIndex("by_hash", (q) => q.eq("codeHash", args.codeHash)).unique();
    if (!link || link.usedAt !== null || link.expiresAt <= now || link.challenge !== args.challenge) return null;
    const user = await ctx.db.get(link.userId);
    if (!user || user.deletedAt !== null || user.deletionStartedAt !== undefined || user.email !== args.email) return null;
    const platform = args.platform ?? "macos";
    await ctx.db.patch(link._id, { usedAt: now });
    const expiresAt = now + 90 * day;
    await ctx.db.insert("devices", {
      userId: user._id, tokenHash: args.tokenHash, name: args.name, createdAt: now, lastSeenAt: now,
      rotatedAt: now, expiresAt, platform, macHash: args.macHash, revokedAt: null,
    });

    const domainParts = user.email.split("@").at(-1)?.toLowerCase().split(".") ?? [];
    const disposable = domainParts.some((_, index) => throwaway.has(domainParts.slice(index).join(".")));
    if (platform === "macos" && !disposable && args.candidate && user.trialUsedAt === null && !user.trialCandidate) {
      await ctx.db.patch(user._id, { trialCandidate: args.candidate });
      await grantTrial(ctx, user, args.candidate, args.trialCap, now);
    }
    return { expiresAt };
  },
});

export const accountForLink = internalQuery({
  args: { codeHash: v.string() },
  handler: async (ctx, { codeHash }) => {
    const link = await ctx.db.query("linkCodes").withIndex("by_hash", (q) => q.eq("codeHash", codeHash)).unique();
    if (!link || link.usedAt !== null || link.expiresAt <= Date.now()) return null;
    const user = await ctx.db.get(link.userId);
    return user && user.deletedAt === null ? { email: user.email } : null;
  },
});

export const deviceUser = internalQuery({
  args: { tokenHash: v.string() },
  handler: async (ctx, { tokenHash }) => (await deviceAccount(ctx, tokenHash, Date.now()))?.user ?? null,
});

export const me = internalMutation({
  args: { tokenHash: v.string(), nextHash: v.optional(v.string()), trialCap: v.number() },
  handler: async (ctx, { tokenHash, nextHash, trialCap }) => {
    const now = Date.now();
    const account = await deviceAccount(ctx, tokenHash, now);
    if (!account) return null;
    const { user, device } = account;
    if (device.previousHash === tokenHash) {
      const snapshot = (await loadAccess(ctx, user, now)).snapshot;
      return { ...snapshot, rotated: nextHash === device.tokenHash };
    }
    const rotated = Boolean(nextHash && now - device.rotatedAt >= 30 * day);
    await ctx.db.patch(device._id, {
      lastSeenAt: now, expiresAt: now + 90 * day,
      previousHash: rotated ? tokenHash : undefined,
      previousUntil: rotated ? now + day : undefined,
      ...(rotated ? { tokenHash: nextHash, rotatedAt: now } : {}),
    });
    if (device.platform === "macos") await grantTrial(ctx, user, user.trialCandidate, trialCap, now);
    return { ...(await loadAccess(ctx, user, now)).snapshot, rotated };
  },
});

export const revoke = internalMutation({
  args: { tokenHash: v.string() },
  handler: async (ctx, { tokenHash }) => {
    const now = Date.now();
    const account = await deviceAccount(ctx, tokenHash, now);
    if (!account) return false;
    await ctx.db.patch(account.device._id, { revokedAt: now });
    return true;
  },
});

export const pruneLinkCodes = internalMutation({
  args: {},
  handler: async (ctx) => {
    const expired = await ctx.db.query("linkCodes").withIndex("by_expiry", (q) => q.lt("expiresAt", Date.now())).take(500);
    for (const code of expired) await ctx.db.delete(code._id);
  },
});

export const useToken = internalMutation({
  args: { tokenHash: v.string() },
  handler: async (ctx, { tokenHash }) => {
    const now = Date.now();
    const account = await deviceAccount(ctx, tokenHash, now);
    if (!account) return null;
    await touchDevice(ctx, account.device, now, tokenHash);
    return account.user;
  },
});

export const pruneTrialRate = internalMutation({
  args: {},
  handler: async (ctx) => {
    const today = new Date().toISOString().slice(0, 10);
    const entries = await ctx.db.query("trialRate").withIndex("by_day_key", (q) => q.lt("day", today)).take(1_000);
    for (const entry of entries) await ctx.db.delete(entry._id);
  },
});
