import { v } from "convex/values";
import { internal } from "./_generated/api";
import { internalAction } from "./_generated/server";
import { refreshBilling } from "./lib/polar";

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
