import { v } from "convex/values";
import { internal } from "./_generated/api";
import { internalMutation } from "./_generated/server";
import { deviceAccount, loadAccess, proSpendCapUsd, touchDevice, trialSpendCapUsd } from "./lib/access";

export const reserve = internalMutation({
  args: { tokenHash: v.string(), audioSeconds: v.number(), upperUsd: v.number(), trialCap: v.number() },
  handler: async (ctx, args) => {
    const now = Date.now();
    const account = await deviceAccount(ctx, args.tokenHash, now);
    if (!account) return { error: "invalid_token" } as const;
    const userId = account.user._id;
    const access = await loadAccess(ctx, account.user, now);
    if (access.trialOver) return { error: "trial_over" } as const;
    if (!access.window) return { error: account.user.trialCandidate && args.trialCap > 0 ? "trial_paused" : "no_entitlement" } as const;

    const { audioSeconds = 0, pendingAudioSeconds = 0 } = access.usageRow ?? {};
    const remaining = access.snapshot.usage.limitSeconds - audioSeconds - pendingAudioSeconds;
    // The byte estimate includes container headers. Allow a small final-clip
    // difference when no other audio is in flight, then settle reported usage.
    const containerAllowance = pendingAudioSeconds === 0 ? Math.min(1, remaining * 0.05) : 0;
    if (remaining <= 0 || args.audioSeconds > remaining + containerAllowance) {
      return { error: access.snapshot.plan === "trial" ? "trial_over" : "quota_reached" } as const;
    }
    const inFlight = await ctx.db.query("relayReservations").withIndex("by_user", (q) => q.eq("userId", userId)).take(2);
    if (inFlight.length >= 2) return { error: "busy" } as const;

    const pendingUsd = inFlight.filter((row) => row.usageId === access.usageRow?._id)
      .reduce((sum, row) => sum + row.reservedUsd, 0);
    const trial = access.snapshot.plan === "trial";
    const ledger = trial ? await ctx.db.query("trialLedger").withIndex("by_user", (q) => q.eq("userId", userId)).unique() : null;
    const spent = Math.max(access.usageRow?.costUsd ?? 0, ledger?.spentUsd ?? 0);
    if (spent + pendingUsd + args.upperUsd > (trial ? trialSpendCapUsd : proSpendCapUsd)) {
      return { error: trial ? "trial_over" : "quota_reached" } as const;
    }

    let trialMonthId;
    if (trial) {
      const month = new Date(now).toISOString().slice(0, 7);
      const budget = await ctx.db.query("trialMonths").withIndex("by_month", (q) => q.eq("month", month)).unique();
      const allocated = (budget?.spentUsd ?? 0) + (budget?.reservedUsd ?? 0);
      if (allocated + args.upperUsd > args.trialCap) return { error: "trial_paused" } as const;
      trialMonthId = budget?._id ?? await ctx.db.insert("trialMonths", { month, spentUsd: 0, reservedUsd: 0 });
      await ctx.db.patch(trialMonthId, { reservedUsd: (budget?.reservedUsd ?? 0) + args.upperUsd });
    }
    const usageId = access.usageRow?._id ?? await ctx.db.insert("usage", {
      userId, periodStart: access.window.startsAt, audioSeconds: 0, pendingAudioSeconds: 0,
      polishTokensIn: 0, polishTokensOut: 0, costUsd: 0,
    });
    await ctx.db.patch(usageId, { pendingAudioSeconds: pendingAudioSeconds + args.audioSeconds });
    await touchDevice(ctx, account.device, now, args.tokenHash);
    const id = await ctx.db.insert("relayReservations", {
      userId, usageId, audioSeconds: args.audioSeconds, trialMonthId, reservedUsd: args.upperUsd, trialId: ledger?._id,
    });
    // An interrupted request retains its conservative allowance.
    await ctx.scheduler.runAfter(10 * 60_000, internal.metering.settle, { id });
    return { id };
  },
});

export const settle = internalMutation({
  args: { id: v.id("relayReservations"), result: v.optional(v.object({
    audioSeconds: v.number(), tokensIn: v.number(), tokensOut: v.number(), costUsd: v.number(),
  })) },
  handler: async (ctx, { id, result }) => {
    const request = await ctx.db.get(id);
    if (!request) return;
    const { audioSeconds, tokensIn, tokensOut, costUsd } = result ?? {
      audioSeconds: request.audioSeconds, tokensIn: 0, tokensOut: 0, costUsd: request.reservedUsd,
    };
    const usage = await ctx.db.get(request.usageId);
    if (usage) await ctx.db.patch(usage._id, {
      audioSeconds: usage.audioSeconds + audioSeconds,
      pendingAudioSeconds: Math.max(0, usage.pendingAudioSeconds - request.audioSeconds),
      polishTokensIn: usage.polishTokensIn + tokensIn,
      polishTokensOut: usage.polishTokensOut + tokensOut,
      costUsd: usage.costUsd + costUsd,
    });
    const month = request.trialMonthId ? await ctx.db.get(request.trialMonthId) : null;
    if (month) await ctx.db.patch(month._id, {
      spentUsd: month.spentUsd + costUsd,
      reservedUsd: Math.max(0, month.reservedUsd - request.reservedUsd),
    });
    const trial = request.trialId ? await ctx.db.get(request.trialId) : null;
    if (trial) await ctx.db.patch(trial._id, { spentUsd: trial.spentUsd + costUsd });
    await ctx.db.delete(id);
  },
});
