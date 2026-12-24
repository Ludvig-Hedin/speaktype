import { v } from "convex/values";
import { internal } from "./_generated/api";
import { internalAction, internalMutation, internalQuery } from "./_generated/server";
import { loadAccess } from "./lib/access";
import { clerkSecret } from "./lib/config";
import { HttpError } from "./lib/http";
import { closeCustomer } from "./lib/polar";

export const open = internalMutation({
  args: { clerkUserId: v.string(), email: v.string(), signInMethod: v.string() },
  handler: async (ctx, { clerkUserId, email, signInMethod }) => {
    const now = Date.now();
    const existing = await ctx.db.query("users").withIndex("by_clerk", (q) => q.eq("clerkUserId", clerkUserId)).unique();
    if (existing?.deletedAt || existing?.deletionStartedAt !== undefined) return null;
    if (existing) {
      await ctx.db.patch(existing._id, { email });
      return { ...existing, email };
    }
    const id = await ctx.db.insert("users", {
      clerkUserId, email, signInMethod, createdAt: now, trialUsedAt: null, deletedAt: null,
    });
    return ctx.db.get(id);
  },
});

export const snapshot = internalQuery({
  args: { userId: v.id("users") },
  handler: async (ctx, { userId }) => {
    const now = Date.now();
    const user = await ctx.db.get(userId);
    if (!user || user.deletedAt !== null || user.deletionStartedAt !== undefined) return null;
    const devices = await ctx.db.query("devices").withIndex("by_user", (q) => q.eq("userId", userId)).order("desc").take(100);
    const billing = await ctx.db.query("entitlements").withIndex("by_user_source",
      (q) => q.eq("userId", userId).eq("source", "polar")).first();
    return {
      hasBilling: Boolean(billing),
      ...(await loadAccess(ctx, user, now)).snapshot,
      devices: devices.filter((entry) => entry.revokedAt === null && entry.expiresAt > now)
        .map((entry) => ({ id: entry._id, name: entry.name, lastSeenAt: entry.lastSeenAt })),
    };
  },
});

export const revokeDevice = internalMutation({
  args: { userId: v.id("users"), id: v.string() },
  handler: async (ctx, { userId, id }) => {
    const deviceId = ctx.db.normalizeId("devices", id);
    const device = deviceId ? await ctx.db.get(deviceId) : null;
    if (!device || device.userId !== userId) return false;
    await ctx.db.patch(device._id, { revokedAt: Date.now() });
    return true;
  },
});

export const beginDeletion = internalMutation({
  args: { clerkUserId: v.string() },
  handler: async (ctx, { clerkUserId }) => {
    const user = await ctx.db.query("users").withIndex("by_clerk", (q) => q.eq("clerkUserId", clerkUserId)).unique();
    if (!user || user.deletedAt !== null) return null;
    if (user.deletionStartedAt === undefined) {
      const deletedAt = Date.now();
      await ctx.db.patch(user._id, {
        deletionStartedAt: deletedAt, checkoutUntil: undefined, checkoutId: undefined, checkoutUrl: undefined,
        checkoutInterval: undefined, trialCandidate: undefined,
      });
      await ctx.db.insert("deletedBillingAccounts", { externalId: user._id, deletedAt });
      await ctx.scheduler.runAfter(60_000, internal.accounts.finishDeletion, { userId: user._id, attempt: 1 });
    }
    return { userId: user._id };
  },
});

export const deleting = internalQuery({
  args: { userId: v.id("users") },
  handler: async (ctx, { userId }) => {
    const user = await ctx.db.get(userId);
    return user && user.deletedAt === null && user.deletionStartedAt !== undefined ? user : null;
  },
});

export const finishDeletion = internalAction({
  args: { userId: v.id("users"), attempt: v.number() },
  handler: async (ctx, { userId, attempt }) => {
    const user = await ctx.runQuery(internal.accounts.deleting, { userId });
    if (!user) return true;
    try {
      const secret = clerkSecret(process.env);
      if (!secret) throw new HttpError("offline");
      await closeCustomer(userId);
      const response = await fetch("https://api.clerk.com/v1/users/" + encodeURIComponent(user.clerkUserId), {
        method: "DELETE", headers: { Authorization: "Bearer " + secret },
        redirect: "error", signal: AbortSignal.timeout(20_000),
      });
      if (!response.ok && response.status !== 404) throw new HttpError("upstream");
      await ctx.runMutation(internal.accounts.finalizeDeletion, { userId });
      return true;
    } catch {
      if (attempt > 0) {
        const delay = Math.min(24 * 60, 2 ** Math.min(attempt, 11)) * 60_000;
        await ctx.scheduler.runAfter(delay, internal.accounts.finishDeletion, { userId, attempt: attempt + 1 });
      }
      return false;
    }
  },
});

export const finalizeDeletion = internalMutation({
  args: { userId: v.id("users") },
  handler: async (ctx, { userId }) => {
    const user = await ctx.db.get(userId);
    if (!user || user.deletedAt !== null || user.deletionStartedAt === undefined) return;
    await ctx.db.patch(userId, { deletedAt: Date.now(), email: "", signInMethod: "", checkoutUntil: undefined });
    await ctx.scheduler.runAfter(0, internal.accounts.purge, { userId });
  },
});

export const purge = internalMutation({
  args: { userId: v.id("users") },
  handler: async (ctx, { userId }) => {
    if ((await ctx.db.get(userId))?.deletedAt == null) return;
    const results = await Promise.all([
      ctx.db.query("devices").withIndex("by_user", (q) => q.eq("userId", userId)).take(100),
      ctx.db.query("linkCodes").withIndex("by_user", (q) => q.eq("userId", userId)).take(100),
      ctx.db.query("usage").withIndex("by_user_period", (q) => q.eq("userId", userId)).take(100),
      ctx.db.query("entitlements").withIndex("by_user", (q) => q.eq("userId", userId)).take(10),
      ctx.db.query("meetings").withIndex("by_user_client", (q) => q.eq("userId", userId)).take(8),
      ctx.db.query("history").withIndex("by_user_created", (q) => q.eq("userId", userId)).take(100),
      ctx.db.query("settings").withIndex("by_user_key", (q) => q.eq("userId", userId)).take(100),
      ctx.db.query("dictionary").withIndex("by_user_word", (q) => q.eq("userId", userId)).take(100),
      ctx.db.query("syncState").withIndex("by_user", (q) => q.eq("userId", userId)).take(10),
    ]);
    const trial = await ctx.db.query("trialLedger").withIndex("by_user", (q) => q.eq("userId", userId)).unique();
    if (trial) await ctx.db.patch(trial._id, { userId: undefined });
    const batch = results.flat();
    for (const row of batch) await ctx.db.delete(row._id);
    if (batch.length > 0) await ctx.scheduler.runAfter(0, internal.accounts.purge, { userId });
    else await ctx.scheduler.runAfter(10 * 60_000, internal.accounts.removeRedactedUser, { userId });
  },
});

export const removeRedactedUser = internalMutation({
  args: { userId: v.id("users") },
  handler: async (ctx, { userId }) => {
    const user = await ctx.db.get(userId);
    if (user && user.deletedAt !== null) await ctx.db.delete(userId);
  },
});
