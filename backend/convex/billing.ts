import { v } from "convex/values";
import { internalMutation } from "./_generated/server";
import { loadAccess } from "./lib/access";
import { interval, planStatus } from "./schema";

export const beginReconciliation = internalMutation({
  args: { userId: v.string(), eventId: v.string() },
  handler: async (ctx, { userId, eventId }) => {
    const event = await ctx.db.query("webhookEvents").withIndex("by_provider_event",
      (q) => q.eq("provider", "polar").eq("eventId", eventId)).unique();
    if (event) return null;
    const id = ctx.db.normalizeId("users", userId);
    const user = id ? await ctx.db.get(id) : null;
    if (!user || user.deletedAt !== null || user.deletionStartedAt !== undefined) return null;
    const revision = (user.billingRevision ?? 0) + 1;
    await ctx.db.patch(user._id, { billingRevision: revision });
    return { userId: user._id, revision };
  },
});

export const applyReconciliation = internalMutation({
  args: {
    userId: v.id("users"), eventId: v.string(), revision: v.number(),
    plan: v.union(v.null(), v.object({
      status: planStatus, periodStart: v.number(), periodEnd: v.number(),
      externalId: v.string(), interval, graceEndsAt: v.optional(v.number()),
    })),
  },
  handler: async (ctx, { userId, eventId, revision, plan }) => {
    const finished = await ctx.db.query("webhookEvents").withIndex("by_provider_event",
      (q) => q.eq("provider", "polar").eq("eventId", eventId)).unique();
    if (finished) return;
    const user = await ctx.db.get(userId);
    if (!user || user.deletedAt !== null || user.deletionStartedAt !== undefined) return;
    await ctx.db.insert("webhookEvents", { provider: "polar", eventId, receivedAt: Date.now() });
    if (revision < (user.appliedBillingRevision ?? 0)) return;

    const row = await ctx.db.query("entitlements").withIndex("by_user_source",
      (q) => q.eq("userId", userId).eq("source", "polar")).unique();
    if (plan) {
      // A missed renewal must preserve the allocation from the last paid period.
      const grace = plan.status === "grace" && row?.externalId === plan.externalId &&
        row.periodEnd <= (plan.graceEndsAt ?? 0);
      const next = {
        ...plan,
        ...(grace ? { periodStart: row.periodStart, periodEnd: row.periodEnd } : {}),
      };
      if (row) await ctx.db.patch(row._id, next);
      else await ctx.db.insert("entitlements", { userId, source: "polar", ...next });
      if (plan.status === "active" || plan.status === "none") {
        const trial = await ctx.db.query("entitlements").withIndex("by_user_source",
          (q) => q.eq("userId", userId).eq("source", "trial")).unique();
        if (trial && trial.status !== "none") await ctx.db.patch(trial._id, { status: "none" });
      }
    } else if (row) {
      await ctx.db.patch(row._id, { status: "none", graceEndsAt: undefined });
    }
    await ctx.db.patch(userId, { appliedBillingRevision: revision, checkoutUntil: undefined });
  },
});

export const beginCheckout = internalMutation({
  args: { userId: v.id("users") },
  handler: async (ctx, { userId }) => {
    const now = Date.now();
    const user = await ctx.db.get(userId);
    if (!user || user.deletedAt !== null || user.deletionStartedAt !== undefined) return false;
    if ((user.checkoutUntil ?? 0) > now || (await loadAccess(ctx, user, now)).snapshot.syncEnabled) return false;
    await ctx.db.patch(userId, { checkoutUntil: now + 60_000 });
    return true;
  },
});
