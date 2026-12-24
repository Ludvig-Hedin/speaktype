import type { Doc } from "../_generated/dataModel";
import type { MutationCtx, QueryCtx } from "../_generated/server";

export const day = 86_400_000;
export const trialSeconds = 90 * 60;
export const proSeconds = 15 * 3600;
export const trialSpendCapUsd = 0.65;
export const proSpendCapUsd = 6;

function anniversary(start: number, months: number) {
  const date = new Date(start);
  const target = new Date(start);
  target.setUTCDate(1);
  target.setUTCMonth(date.getUTCMonth() + months);
  const lastDay = new Date(Date.UTC(target.getUTCFullYear(), target.getUTCMonth() + 1, 0)).getUTCDate();
  target.setUTCDate(Math.min(date.getUTCDate(), lastDay));
  return target.getTime();
}

export function usageWindow(row: Doc<"entitlements">, now: number) {
  if (row.interval !== "year") return { startsAt: row.periodStart, resetsAt: row.periodEnd };
  const effective = new Date(Math.min(now, row.periodEnd - 1));
  const start = new Date(row.periodStart);
  let months = Math.max(0, (effective.getUTCFullYear() - start.getUTCFullYear()) * 12 +
    effective.getUTCMonth() - start.getUTCMonth());
  if (months && anniversary(row.periodStart, months) > effective.getTime()) months--;
  return {
    startsAt: anniversary(row.periodStart, months),
    resetsAt: Math.min(anniversary(row.periodStart, months + 1), row.periodEnd),
  };
}

export async function loadAccess(ctx: QueryCtx, user: Doc<"users">, now: number) {
  const rows = await ctx.db.query("entitlements").withIndex("by_user", (q) => q.eq("userId", user._id)).collect();
  const paid = rows.filter((row) => row.source !== "trial" && row.periodStart <= now &&
    ((row.status === "active" && row.periodEnd > now) || (row.status === "grace" && (row.graceEndsAt ?? 0) > now)))
    .sort((a, b) => Number(b.status === "active") - Number(a.status === "active") || b.periodEnd - a.periodEnd)[0];
  const trial = rows.find((row) => row.source === "trial");
  const effective = paid ?? (trial && trial.status === "active" && trial.periodEnd > now ? trial : undefined);
  const window = effective ? usageWindow(effective, now) : null;
  const usageRow = window ? await ctx.db.query("usage").withIndex("by_user_period",
    (q) => q.eq("userId", user._id).eq("periodStart", window.startsAt)).unique() : null;
  const usedSeconds = usageRow?.audioSeconds ?? 0;
  const limitSeconds = paid ? proSeconds : effective ? trialSeconds : 0;
  const formerPaid = rows.some((row) => row.source !== "trial");
  const spent = usageRow?.costUsd ?? 0;
  const trialOver = !paid && !formerPaid &&
    (effective ? usedSeconds >= limitSeconds || spent >= trialSpendCapUsd : Boolean(trial));
  const plan = paid ? paid.status === "grace" ? "grace" : "pro" : effective && !trialOver ? "trial" : "free";
  const notice = paid?.status === "grace" ? "payment_failed"
    : paid && (usedSeconds >= limitSeconds || spent >= proSpendCapUsd) ? "quota_reached"
    : !paid && formerPaid && plan === "free" ? "pro_ended"
    : trialOver ? "trial_over" : null;

  return {
    snapshot: {
      email: user.email,
      signInMethod: user.signInMethod,
      plan,
      interval: paid?.interval ?? null,
      periodEnd: paid?.periodEnd ?? null,
      trialEndsAt: trial?.periodEnd ?? null,
      usage: { usedSeconds, limitSeconds, resetsAt: window?.resetsAt ?? null },
      notice,
      // Sync is free for every account; only Hum Cloud is paid (owner, 2026-12-13).
      syncEnabled: true,
    },
    window, usageRow, trialOver, effective, paid: Boolean(paid),
  };
}

export async function deviceAccount(ctx: QueryCtx, tokenHash: string, now: number) {
  const current = await ctx.db.query("devices").withIndex("by_tokenHash", (q) => q.eq("tokenHash", tokenHash)).unique();
  const device = current ?? await ctx.db.query("devices").withIndex("by_previousHash", (q) => q.eq("previousHash", tokenHash)).unique();
  if (!current && (device?.previousUntil ?? 0) <= now) return null;
  if (!device || device.revokedAt !== null || device.expiresAt <= now) return null;
  const user = await ctx.db.get(device.userId);
  return user && user.deletedAt === null && user.deletionStartedAt === undefined ? { user, device } : null;
}

export async function touchDevice(ctx: MutationCtx, device: Doc<"devices">, now: number, tokenHash: string) {
  const confirmRotation = device.previousHash !== undefined && device.tokenHash === tokenHash;
  if (confirmRotation || now - device.lastSeenAt >= day || device.expiresAt - now < day) {
    await ctx.db.patch(device._id, {
      lastSeenAt: now, expiresAt: now + 90 * day,
      ...(confirmRotation ? { previousHash: undefined, previousUntil: undefined } : {}),
    });
  }
}
