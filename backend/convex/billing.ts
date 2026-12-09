import { paginationOptsValidator } from "convex/server";
import { v } from "convex/values";
import { internal } from "./_generated/api";
import type { Doc } from "./_generated/dataModel";
import { internalMutation, internalQuery, type MutationCtx, type QueryCtx } from "./_generated/server";
import { day, loadAccess } from "./lib/access";
import { interval, planStatus } from "./schema";

export const beginReconciliation = internalMutation({
  args: { userId: v.string(), eventId: v.string(), refresh: v.optional(v.boolean()) },
  handler: async (ctx, { userId, eventId, refresh }) => {
    const event = await ctx.db.query("webhookEvents").withIndex("by_provider_event",
      (q) => q.eq("provider", "polar").eq("eventId", eventId)).unique();
    if (event) return null;
    const id = ctx.db.normalizeId("users", userId);
    const user = id ? await ctx.db.get(id) : null;
    if (!user || user.deletedAt !== null || user.deletionStartedAt !== undefined) return null;
    if (refresh) {
      const now = Date.now();
      const row = await ctx.db.query("entitlements").withIndex("by_user_source",
        (q) => q.eq("userId", user._id).eq("source", "polar")).unique();
      if (!row || row.status === "none" || row.periodEnd <= now - 7 * day || row.periodEnd > now ||
        now - (user.billingCheckedAt ?? 0) < 5 * 60_000) return null;
      await ctx.db.patch(user._id, { billingCheckedAt: now });
    }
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
    await ctx.db.patch(userId, {
      appliedBillingRevision: revision,
      ...(plan?.status === "active" ? {
        checkoutUntil: undefined, checkoutId: undefined, checkoutUrl: undefined, checkoutInterval: undefined, trialCandidate: undefined,
      } : {}),
    });
  },
});

export const beginCheckout = internalMutation({
  args: { userId: v.id("users"), interval, replaceLegacyId: v.optional(v.string()) },
  handler: async (ctx, { userId, interval, replaceLegacyId }) => {
    const now = Date.now();
    const user = await ctx.db.get(userId);
    if (!user || user.deletedAt !== null || user.deletionStartedAt !== undefined ||
      (await loadAccess(ctx, user, now)).snapshot.syncEnabled) return null;
    if ((user.checkoutUntil ?? 0) > now) {
      if (!user.checkoutId) return null;
      if (user.checkoutInterval === interval || (!user.checkoutInterval && user.checkoutId !== replaceLegacyId)) {
        return {
          kind: "existing", id: user.checkoutId,
          url: user.checkoutInterval ? user.checkoutUrl : undefined, expiresAt: user.checkoutUntil!,
        } as const;
      }
    }
    const lease = now + 120_000;
    await ctx.db.patch(userId, { checkoutUntil: lease, checkoutId: undefined, checkoutUrl: undefined, checkoutInterval: undefined });
    return { kind: "new", lease } as const;
  },
});

export const finishCheckout = internalMutation({
  args: { userId: v.id("users"), id: v.string(), url: v.string(), expiresAt: v.number(), expectedUntil: v.number(), interval },
  handler: async (ctx, { userId, id, url, expiresAt, expectedUntil, interval }) => {
    const user = await ctx.db.get(userId);
    if (!user || user.deletedAt !== null || user.deletionStartedAt !== undefined || user.checkoutUntil !== expectedUntil) return false;
    await ctx.db.patch(userId, { checkoutId: id, checkoutUrl: url, checkoutUntil: expiresAt, checkoutInterval: interval });
    return true;
  },
});

export const accountStatus = internalQuery({
  args: { externalId: v.string() },
  handler: async (ctx, { externalId }) => {
    const id = ctx.db.normalizeId("users", externalId);
    const user = id ? await ctx.db.get(id) : null;
    if (user && user.deletionStartedAt === undefined && user.deletedAt === null) return { active: true };
    const deleted = await ctx.db.query("deletedBillingAccounts").withIndex("by_external",
      (q) => q.eq("externalId", externalId)).unique();
    return { active: false, deletedAt: deleted?.deletedAt ?? user?.deletionStartedAt ?? user?.deletedAt ?? null };
  },
});

function findDuplicate(ctx: QueryCtx, account: string, subscriptionId: string) {
  return ctx.db.query("duplicateSubscriptions").withIndex("by_account_subscription",
    (q) => q.eq("account", account).eq("subscriptionId", subscriptionId)).unique();
}

export const registerDuplicates = internalMutation({
  args: { account: v.string(), activeOldestFirst: v.array(v.string()), pastDue: v.array(v.string()) },
  handler: async (ctx, { account, activeOldestFirst, pastDue }) => {
    const known = await Promise.all([...new Set([...activeOldestFirst, ...pastDue])].map((id) =>
      findDuplicate(ctx, account, id)));
    const duplicateIds = new Set(known.flatMap((row) => row ? [row.subscriptionId] : []));
    const newDuplicates = activeOldestFirst.filter((id) => !duplicateIds.has(id)).slice(1);
    for (const subscriptionId of newDuplicates) {
      await ctx.db.insert("duplicateSubscriptions", { account, subscriptionId, retryAt: Date.now() });
      duplicateIds.add(subscriptionId);
    }
    return [...duplicateIds];
  },
});

export const duplicateSubscription = internalQuery({
  args: { account: v.string(), subscriptionId: v.string() },
  handler: async (ctx, { account, subscriptionId }) => findDuplicate(ctx, account, subscriptionId),
});

export const leaseDuplicate = internalMutation({
  args: { account: v.string(), subscriptionId: v.string() },
  handler: async (ctx, { account, subscriptionId }) => {
    const row = await findDuplicate(ctx, account, subscriptionId);
    const now = Date.now();
    if (row?.retryAt === undefined || row.retryAt > now) return null;
    await ctx.db.patch(row._id, { retryAt: now + 10 * 60_000 });
    return row;
  },
});

export const duplicateProgress = internalMutation({
  args: { id: v.id("duplicateSubscriptions"), complete: v.boolean() },
  handler: async (ctx, { id, complete }) => {
    const row = await ctx.db.get(id);
    if (!row) return;
    await ctx.db.patch(id, {
      revokedAt: row.revokedAt ?? Date.now(),
      ...(complete ? { retryAt: undefined } : {}),
    });
  },
});

export const dueDuplicateCleanups = internalQuery({
  args: {},
  handler: async (ctx) => {
    const due = await ctx.db.query("duplicateSubscriptions").withIndex("by_retry",
      (q) => q.gte("retryAt", 0).lte("retryAt", Date.now())).take(20);
    return due.map(({ account, subscriptionId }) => ({ account, subscriptionId }));
  },
});

export const leaseRefund = internalMutation({
  args: { orderId: v.string(), accountId: v.string(), paidAt: v.number() },
  handler: async (ctx, { orderId, accountId, paidAt }) => {
    const now = Date.now();
    const row = await ctx.db.query("rejectedOrders").withIndex("by_order", (q) => q.eq("orderId", orderId)).unique();
    if (row?.refunded || row?.refundStatus === "failed" || row?.refundStatus === "canceled") return "done" as const;
    if (row && row.leaseUntil > now) return "busy" as const;
    if (row) await ctx.db.patch(row._id, { leaseUntil: now + 60_000 });
    else await ctx.db.insert("rejectedOrders", { orderId, accountId, paidAt, leaseUntil: now + 60_000, refunded: false });
    return "leased" as const;
  },
});

const maxRefundRetries = 3;
const refundAlertKind = "polar_refund_exhausted";

function refundAlert(ctx: QueryCtx, orderId: string) {
  return ctx.db.query("ownerAlerts").withIndex("by_kind_order",
    (q) => q.eq("kind", refundAlertKind).eq("order", orderId)).unique();
}

async function finalRefundAlert(ctx: MutationCtx, row: Doc<"rejectedOrders">) {
  if ((row.retryCount ?? 0) < maxRefundRetries || await refundAlert(ctx, row.orderId)) return;
  await ctx.db.insert("ownerAlerts", {
    kind: refundAlertKind, account: row.accountId ?? null, order: row.orderId,
    createdAt: row.alertedAt ?? Date.now(), resolvedAt: null,
  });
}

async function resolveRefundAlert(ctx: MutationCtx, orderId: string) {
  const alert = await refundAlert(ctx, orderId);
  if (alert?.resolvedAt === null) await ctx.db.patch(alert._id, { resolvedAt: Date.now() });
}

export const listOpenOwnerAlerts = internalQuery({
  args: { paginationOpts: paginationOptsValidator },
  handler: (ctx, { paginationOpts }) => ctx.db.query("ownerAlerts").withIndex("by_resolution",
    (q) => q.eq("resolvedAt", null)).order("desc").paginate(paginationOpts),
});

export const leaseRefundRetry = internalMutation({
  args: { orderId: v.string() },
  handler: async (ctx, { orderId }) => {
    const now = Date.now();
    const row = await ctx.db.query("rejectedOrders").withIndex("by_order", (q) => q.eq("orderId", orderId)).unique();
    if (!row || (row.refundStatus !== "failed" && row.refundStatus !== "canceled") ||
      row.leaseUntil > now || (row.retryCount ?? 0) >= maxRefundRetries) return null;
    await ctx.db.patch(row._id, { retryCount: (row.retryCount ?? 0) + 1, leaseUntil: now + 120_000 });
    return { accountId: row.accountId, paidAt: row.paidAt };
  },
});

export const refundRetryFailed = internalMutation({
  args: { orderId: v.string() },
  handler: async (ctx, { orderId }) => {
    const row = await ctx.db.query("rejectedOrders").withIndex("by_order", (q) => q.eq("orderId", orderId)).unique();
    if (row && !row.refunded) await finalRefundAlert(ctx, row);
  },
});

export const refundRetryResolved = internalMutation({
  args: { orderId: v.string() },
  handler: async (ctx, { orderId }) => {
    const row = await ctx.db.query("rejectedOrders").withIndex("by_order", (q) => q.eq("orderId", orderId)).unique();
    if (row) {
      await ctx.db.patch(row._id, { refundStatus: "succeeded", refunded: true, leaseUntil: 0 });
      await resolveRefundAlert(ctx, orderId);
    }
  },
});

export const dueRefundRetries = internalQuery({
  args: {},
  handler: async (ctx) => {
    const now = Date.now();
    const batches = await Promise.all((["failed", "canceled"] as const).map((status) =>
      ctx.db.query("rejectedOrders")
        .withIndex("by_status_retry", (q) => q.eq("refundStatus", status).lt("retryCount", maxRefundRetries))
        .filter((q) => q.lte(q.field("leaseUntil"), now)).take(20)));
    return batches.flat().map((row) => row.orderId);
  },
});

export const markRefund = internalMutation({
  args: {
    orderId: v.string(), refundId: v.string(), fromWebhook: v.optional(v.boolean()),
    status: v.union(v.literal("pending"), v.literal("succeeded"), v.literal("failed"), v.literal("canceled")),
  },
  handler: async (ctx, { orderId, refundId, fromWebhook, status }) => {
    const row = await ctx.db.query("rejectedOrders").withIndex("by_order", (q) => q.eq("orderId", orderId)).unique();
    if (!row) return false;
    const retryInFlight = row.leaseUntil > Date.now() && (row.refundStatus === "failed" || row.refundStatus === "canceled");
    if (fromWebhook && row.refundId && row.refundId !== refundId && !retryInFlight) return false;
    if (row.refundId === refundId && (
      row.refundStatus === status || row.refundStatus === "succeeded" ||
      (row.refundStatus && row.refundStatus !== "pending" && status === "pending"))) return false;
    const failed = status === "failed" || status === "canceled";
    await ctx.db.patch(row._id, { refundId, refundStatus: status, refunded: !failed, leaseUntil: 0 });
    if (failed) await finalRefundAlert(ctx, row);
    if (status === "succeeded") await resolveRefundAlert(ctx, orderId);
    if (failed && fromWebhook && (row.retryCount ?? 0) < maxRefundRetries) {
      await ctx.scheduler.runAfter(0, internal.billingRefresh.retryRefund, { orderId });
    }
  },
});

export const expiredAccounts = internalQuery({
  args: { cursor: v.union(v.string(), v.null()), now: v.number() },
  handler: async (ctx, { cursor, now }) => {
    const { page, continueCursor, isDone } = await ctx.db.query("entitlements")
      .withIndex("by_source_end", (q) => q.eq("source", "polar").gt("periodEnd", now - 7 * day).lte("periodEnd", now))
      .paginate({ cursor, numItems: 40 });
    return { userIds: page.filter((entry) => entry.status !== "none").map((entry) => entry.userId),
      cursor: isDone ? null : continueCursor };
  },
});

export const pruneDeletedAccounts = internalMutation({
  args: {},
  handler: async (ctx) => {
    const rows = await ctx.db.query("deletedBillingAccounts").withIndex("by_deleted_at",
      (q) => q.lt("deletedAt", Date.now() - 90 * day)).take(250);
    for (const row of rows) await ctx.db.delete(row._id);
  },
});

export const previousPeriodEnd = internalQuery({
  args: { userId: v.string(), externalId: v.string() },
  handler: async (ctx, { userId, externalId }) => {
    const id = ctx.db.normalizeId("users", userId);
    if (!id) return null;
    const row = await ctx.db.query("entitlements").withIndex("by_user_source",
      (q) => q.eq("userId", id).eq("source", "polar")).unique();
    return row?.externalId === externalId ? row.periodEnd : null;
  },
});
