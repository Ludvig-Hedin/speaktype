import { v } from "convex/values";
import { internal } from "./_generated/api";
import { internalAction } from "./_generated/server";
import { refreshBilling, retryRejectedRefund } from "./lib/polar";

export const daily = internalAction({
  args: { cursor: v.optional(v.string()), now: v.optional(v.number()) },
  handler: async (ctx, args) => {
    const now = args.now ?? Date.now();
    const batch = await ctx.runQuery(internal.billing.expiredAccounts, { cursor: args.cursor ?? null, now });
    for (let i = 0; i < batch.userIds.length; i += 5) {
      await Promise.all(batch.userIds.slice(i, i + 5).map((id) => refreshBilling(ctx, id)));
    }
    if (batch.cursor) await ctx.scheduler.runAfter(0, internal.billingRefresh.daily, { cursor: batch.cursor, now });
  },
});

export const retryRefunds = internalAction({
  args: {},
  handler: async (ctx) => {
    const due = await ctx.runQuery(internal.billing.dueRefundRetries, {});
    for (let offset = 0; offset < due.length; offset += 5) {
      await Promise.all(due.slice(offset, offset + 5).map((id) => retryRejectedRefund(ctx, id)));
    }
    if (due.length >= 20) await ctx.scheduler.runAfter(0, internal.billingRefresh.retryRefunds, {});
  },
});

export const retryRefund = internalAction({
  args: { orderId: v.string() },
  handler: async (ctx, { orderId }) => retryRejectedRefund(ctx, orderId),
});
