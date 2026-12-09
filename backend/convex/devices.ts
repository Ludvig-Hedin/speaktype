import { v } from "convex/values";
import disposableDomains from "disposable-email-domains/index.json";
import { internalMutation, internalQuery } from "./_generated/server";
import { day, deviceAccount, loadAccess, touchDevice } from "./lib/access";

const throwaway = new Set(disposableDomains);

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
    macHash: v.string(), email: v.string(), accountHash: v.string(), trialCap: v.number(),
  },
  handler: async (ctx, args) => {
    const now = Date.now();
    const link = await ctx.db.query("linkCodes").withIndex("by_hash", (q) => q.eq("codeHash", args.codeHash)).unique();
    if (!link || link.usedAt !== null || link.expiresAt <= now || link.challenge !== args.challenge) return null;
    const user = await ctx.db.get(link.userId);
    if (!user || user.deletedAt !== null || user.deletionStartedAt !== undefined || user.email !== args.email) return null;
    await ctx.db.patch(link._id, { usedAt: now });
    const expiresAt = now + 90 * day;
    await ctx.db.insert("devices", {
      userId: user._id, tokenHash: args.tokenHash, name: args.name, createdAt: now, lastSeenAt: now,
      rotatedAt: now, expiresAt, platform: "macos", macHash: args.macHash, revokedAt: null,
    });

    const domainParts = user.email.split("@").at(-1)?.toLowerCase().split(".") ?? [];
    const disposable = domainParts.some((_, index) => throwaway.has(domainParts.slice(index).join(".")));
    const month = new Date(now).toISOString().slice(0, 7);
    // Keep only an HMAC of the verified email in trial records so revoking the
    // account does not let the same address start another trial.
    const { accountHash } = args;
    if (args.trialCap > 0 && user.trialUsedAt === null && !disposable &&
      !(await loadAccess(ctx, user, now)).snapshot.syncEnabled) {
      const macClaim = await ctx.db.query("trialLedger").withIndex("by_mac", (q) => q.eq("macHash", args.macHash)).first();
      const emailClaim = await ctx.db.query("trialLedger").withIndex("by_account", (q) => q.eq("accountHash", accountHash)).first();
      const budget = await ctx.db.query("trialMonths").withIndex("by_month", (q) => q.eq("month", month)).unique();
      if (!macClaim && !emailClaim && (budget ? budget.spentUsd + budget.reservedUsd : 0) < args.trialCap) {
        await ctx.db.insert("trialLedger", { macHash: args.macHash, accountHash, userId: user._id, month, spentUsd: 0 });
        await ctx.db.patch(user._id, { trialUsedAt: now });
        await ctx.db.insert("entitlements", {
          userId: user._id, source: "trial", status: "active", periodStart: now, periodEnd: now + 14 * day, externalId: null,
        });
      }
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
  args: { tokenHash: v.string(), nextHash: v.string() },
  handler: async (ctx, { tokenHash, nextHash }) => {
    const now = Date.now();
    const account = await deviceAccount(ctx, tokenHash, now);
    if (!account) return null;
    const { user, device } = account;
    const rotated = now - device.rotatedAt >= 30 * day;
    await ctx.db.patch(device._id, {
      lastSeenAt: now, expiresAt: now + 90 * day,
      ...(rotated ? { tokenHash: nextHash, rotatedAt: now } : {}),
    });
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
    await touchDevice(ctx, account.device, now);
    return account.user;
  },
});
