import type { ActionCtx } from "../_generated/server";
import type { Doc } from "../_generated/dataModel";
import { internal } from "../_generated/api";
import { day } from "./access";
import { accountOrigin, polarOrigins, setting } from "./config";
import { randomToken, verifyPolar } from "./crypto";
import { failure, HttpError, parseObject, readBody, record } from "./http";

function config() {
  const org = setting(process.env, "POLAR_SANDBOX_ORGANIZATION", "POLAR_PROD_ORGANIZATION");
  const token = setting(process.env, "POLAR_SANDBOX_ACCESS_TOKEN", "POLAR_PROD_ACCESS_TOKEN");
  const month = setting(process.env, "POLAR_SANDBOX_MONTH_PRODUCT", "POLAR_PROD_MONTH_PRODUCT");
  const year = setting(process.env, "POLAR_SANDBOX_YEAR_PRODUCT", "POLAR_PROD_YEAR_PRODUCT");
  if (!org || !token || !month || !year) throw new HttpError("offline");
  return { org, token, products: { month, year } };
}

async function callPolar(path: string, method = "GET", data?: object) {
  const { token } = config();
  const polar = polarOrigins(process.env);
  if (!polar) throw new HttpError("offline");
  const response = await fetch(polar.api + "/v1" + path, {
    method,
    headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
    body: data ? JSON.stringify(data) : undefined,
    redirect: "error",
    signal: AbortSignal.timeout(20_000),
  });
  if (response.status === 404) return null;
  if (!response.ok) throw new HttpError("upstream");
  return response.status === 204 ? {} : record(await response.json());
}

function polarURL(value: unknown) {
  if (typeof value !== "string") throw new HttpError("upstream");
  const url = new URL(value);
  if (url.origin !== polarOrigins(process.env)?.web || url.username || url.password) {
    throw new HttpError("upstream");
  }
  return url.href;
}

function returnURL() {
  const origin = accountOrigin(process.env);
  if (!origin) throw new HttpError("offline");
  return origin + "/account/";
}

export async function createCheckout(ctx: ActionCtx, user: Doc<"users">, interval: "month" | "year") {
  const { org, products } = config();
  const back = returnURL();
  const existing = await customerState(user._id);
  if (existing && list(existing.active_subscriptions).length) throw new HttpError("conflict");
  let attempt = await ctx.runMutation(internal.billing.beginCheckout, { userId: user._id, interval });
  if (!attempt) throw new HttpError("conflict");
  if (attempt.kind === "existing") {
    if (attempt.url) return { url: polarURL(attempt.url) };
    // Older checkouts did not store their billing interval.
    const prior = await callPolar("/checkouts/" + encodeURIComponent(attempt.id));
    if (prior?.organization_id !== org || prior.status !== "open" ||
      (metadataAccount(prior) ?? prior.external_customer_id) !== user._id) throw new HttpError("conflict");
    const expiresAt = time(prior.expires_at);
    if (prior.product_id === products[interval] && Number.isFinite(expiresAt) && expiresAt > Date.now()) {
      const url = polarURL(prior.url);
      if (!await ctx.runMutation(internal.billing.finishCheckout, {
        userId: user._id, id: attempt.id, url, expiresAt, expectedUntil: attempt.expiresAt, interval,
      })) throw new HttpError("conflict");
      return { url };
    }
    attempt = await ctx.runMutation(internal.billing.beginCheckout, {
      userId: user._id, interval, replaceLegacyId: attempt.id,
    });
    if (attempt?.kind !== "new") throw new HttpError("conflict");
  }
  const product = await callPolar("/products/" + encodeURIComponent(products[interval]));
  if (product?.organization_id !== org || product.recurring_interval !== interval || product.is_archived) {
    throw new HttpError("offline");
  }
  const checkout = await callPolar("/checkouts/", "POST", {
    products: [products[interval]], external_customer_id: user._id, customer_email: user.email,
    success_url: back, return_url: back, metadata: { hum_account: user._id },
  });
  const expiresAt = time(checkout?.expires_at);
  if (checkout?.organization_id !== org || typeof checkout.id !== "string" ||
    !Number.isFinite(expiresAt) || expiresAt <= Date.now()) throw new HttpError("upstream");
  const url = polarURL(checkout.url);
  if (!await ctx.runMutation(internal.billing.finishCheckout, {
    userId: user._id, id: checkout.id, url, expiresAt, expectedUntil: attempt.lease, interval,
  })) {
    throw new HttpError("conflict");
  }
  return { url };
}

async function customerState(userId: string) {
  const state = await callPolar("/customers/external/" + encodeURIComponent(userId) + "/state");
  if (state && (state.organization_id !== config().org || state.external_id !== userId)) throw new HttpError("upstream");
  return state;
}

export async function createPortal(user: Doc<"users">) {
  const state = await customerState(user._id);
  if (!state || typeof state.id !== "string") throw new HttpError("no_subscription");
  const session = await callPolar("/customer-sessions/", "POST", { customer_id: state.id, return_url: returnURL() });
  if (session?.customer_id !== state.id) throw new HttpError("upstream");
  return { url: polarURL(session.customer_portal_url) };
}

export async function closeCustomer(userId: string) {
  const state = await customerState(userId);
  if (!state || typeof state.id !== "string") return;
  for (const subscription of list(state.active_subscriptions)) {
    if (typeof subscription.id === "string") await revokeSubscription(subscription.id);
  }
  await callPolar("/customers/" + encodeURIComponent(state.id), "DELETE");
}

function time(value: unknown) {
  return typeof value === "string" ? Date.parse(value) : NaN;
}

function list(value: unknown) {
  if (!Array.isArray(value)) throw new HttpError("upstream");
  return value.map(record);
}

async function reconcile(ctx: ActionCtx, userId: string) {
  const state = await customerState(userId);
  if (!state) return null;
  const { products, org } = config();
  const now = Date.now();
  const active = list(state.active_subscriptions);
  const due = await callPolar("/subscriptions/?" + new URLSearchParams({
    organization_id: org, customer_id: String(state.id), status: "past_due", limit: "25",
  }));
  const candidates = [...active.filter((row) => row.status !== "past_due"), ...list(due?.items)];
  const activeHum = new Map<string, number>();
  const pastDue: string[] = [];
  for (const row of candidates) {
    if (!isHumProduct(row) || typeof row.id !== "string") continue;
    if (row.status === "active") {
      const createdAt = time(row.created_at);
      activeHum.set(row.id, Number.isFinite(createdAt) ? createdAt : time(row.started_at));
    }
    if (row.status === "past_due") pastDue.push(row.id);
  }
  if (activeHum.size > 1 && [...activeHum.values()].some((createdAt) => !Number.isFinite(createdAt))) {
    throw new HttpError("upstream");
  }
  const activeOldestFirst = [...activeHum].sort(([idA, a], [idB, b]) => a - b || idA.localeCompare(idB))
    .map(([id]) => id);
  const duplicates = new Set(await ctx.runMutation(internal.billing.registerDuplicates, {
    account: userId, activeOldestFirst, pastDue,
  }));
  for (const id of duplicates) await cleanUpDuplicate(ctx, userId, id);

  const plans = await Promise.all(candidates.map(async (row) => {
    const interval = row.product_id === products.month ? "month" : row.product_id === products.year ? "year" : null;
    if (!interval || typeof row.id !== "string" || duplicates.has(row.id)) return null;
    const externalId = row.id;
    const periodStart = time(row.current_period_start);
    const periodEnd = time(row.current_period_end);
    if (!Number.isFinite(periodStart) || !Number.isFinite(periodEnd) || periodEnd <= periodStart) {
      throw new HttpError("upstream");
    }
    const orders = await callPolar("/orders/?" + new URLSearchParams({
      organization_id: org, subscription_id: externalId, sorting: "-created_at", limit: "20",
    }));
    const newest = list(orders?.items).find((order) =>
      ["paid", "refunded", "partially_refunded"].includes(String(order.status)) &&
      order.billing_reason !== "subscription_update");
    const plan = { externalId, periodStart, periodEnd, interval } as const;
    if (!newest) return null;
    if (newest.status === "refunded") return { ...plan, status: "none" } as const;
    if (row.status === "active" && periodEnd > now) return { ...plan, status: "active" } as const;
    if (row.status !== "past_due") return null;

    // Polar exposes when the first renewal attempt moved the subscription past due.
    const pastDueAt = time(row.past_due_at);
    const previousEnd = Number.isFinite(pastDueAt) ? null
      : await ctx.runQuery(internal.billing.previousPeriodEnd, { userId, externalId });
    const renewal = Number.isFinite(pastDueAt) ? pastDueAt : Math.min(previousEnd ?? periodEnd, now);
    return { ...plan, status: "grace", graceEndsAt: renewal + 7 * day } as const;
  }));
  const priority = { active: 3, grace: 2, none: 1 };
  return plans.filter((plan) => plan !== null)
    .sort((a, b) => priority[b.status] - priority[a.status] || b.periodEnd - a.periodEnd)[0] ?? null;
}

export async function refreshBilling(ctx: ActionCtx, userId: string) {
  try {
    config();
    const eventId = "refresh:" + randomToken();
    const job = await ctx.runMutation(internal.billing.beginReconciliation, { userId, eventId, refresh: true });
    if (job) {
      const plan = await reconcile(ctx, job.userId);
      if (plan) await ctx.runMutation(internal.billing.applyReconciliation, { ...job, eventId, plan });
    }
  } catch {
    // Continue using the last verified state during provider outages.
  }
}

function metadataAccount(row: Record<string, unknown>) {
  const metadata = row.metadata;
  if (!metadata || typeof metadata !== "object" || Array.isArray(metadata)) return undefined;
  const account = (metadata as Record<string, unknown>).hum_account;
  return typeof account === "string" ? account : undefined;
}

function isHumProduct(row: Record<string, unknown>) {
  const { products } = config();
  return row.product_id === products.month || row.product_id === products.year;
}

async function revokeSubscription(id: string) {
  await callPolar("/subscriptions/" + encodeURIComponent(id), "DELETE");
}

export async function cleanUpDuplicate(ctx: ActionCtx, account: string, subscriptionId: string) {
  const job = await ctx.runMutation(internal.billing.leaseDuplicate, { account, subscriptionId });
  if (!job) return;
  if (job.revokedAt === undefined) {
    // A previous call may have reached Polar just before the action stopped.
    const subscription = await callPolar("/subscriptions/" + encodeURIComponent(subscriptionId));
    if (subscription && subscription.status !== "canceled") await revokeSubscription(subscriptionId);
    await ctx.runMutation(internal.billing.duplicateProgress, { id: job._id, complete: false });
  }
  const { org } = config();
  for (let page = 1, lastPage = 1; page <= lastPage; page++) {
    const orders = await callPolar("/orders/?" + new URLSearchParams({
      organization_id: org, subscription_id: subscriptionId, limit: "100", page: String(page),
    }));
    for (const order of list(orders?.items)) {
      if (typeof order.id === "string" && ["paid", "partially_refunded"].includes(String(order.status))) {
        await rejectOrder(ctx, order.id, account);
      }
    }
    const maxPage = record(orders?.pagination).max_page;
    if (typeof maxPage !== "number" || !Number.isSafeInteger(maxPage) || maxPage < 0) throw new HttpError("upstream");
    lastPage = maxPage;
  }
  await ctx.runMutation(internal.billing.duplicateProgress, { id: job._id, complete: true });
}

function isHumRefund(metadata: unknown) {
  if (!metadata) return false;
  const tags = record(metadata);
  return tags.hum_closed_account === true || tags.hum_duplicate_subscription === true;
}

async function rejectOrder(ctx: ActionCtx, orderId: string, knownAccount?: string, paidAt?: number, retry = false) {
  const { org } = config();
  const order = await callPolar("/orders/" + encodeURIComponent(orderId));
  const accountId = order && (metadataAccount(order) ?? record(order.customer).external_id);
  if (!order || order.organization_id !== org || !isHumProduct(order) || typeof accountId !== "string" ||
    (knownAccount !== undefined && accountId !== knownAccount) || typeof order.subscription_id !== "string") {
    if (retry) throw new HttpError("upstream");
    return;
  }
  const duplicate = await ctx.runQuery(internal.billing.duplicateSubscription, {
    account: accountId, subscriptionId: order.subscription_id,
  });
  if (duplicate) {
    if (duplicate.revokedAt === undefined) throw new HttpError("busy");
  } else {
    const account = await ctx.runQuery(internal.billing.accountStatus, { externalId: accountId });
    if (account.active || (paidAt !== undefined && account.deletedAt != null && paidAt < account.deletedAt)) {
      if (retry) throw new HttpError("upstream");
      return;
    }
  }
  if (retry && order.status === "refunded") {
    await ctx.runMutation(internal.billing.refundRetryResolved, { orderId });
    return;
  }
  if (!["paid", "partially_refunded"].includes(String(order.status))) {
    if (retry) throw new HttpError("upstream");
    return;
  }

  // Polar's refunds API takes the remaining amount before tax.
  const amount = Number(order.net_amount) + Number(order.applied_balance_amount ?? 0) - Number(order.refunded_amount ?? 0);
  if (!Number.isSafeInteger(amount) || amount <= 0) {
    if (retry) throw new HttpError("upstream");
    return;
  }
  if (!retry) {
    const lease = await ctx.runMutation(internal.billing.leaseRefund, { orderId, accountId, paidAt: paidAt ?? Date.now() });
    if (lease === "done") return;
    if (lease === "busy") throw new HttpError("busy");
  }
  if (!duplicate) {
    const subscription = order.subscription ? record(order.subscription) : null;
    if (subscription?.status !== "canceled" || !subscription.ended_at) await revokeSubscription(order.subscription_id);
  }
  const refunds = await callPolar("/refunds/?" + new URLSearchParams({ organization_id: org, order_id: orderId }));
  const prior = list(refunds?.items).find((refund) =>
    ["pending", "succeeded"].includes(String(refund.status)) && isHumRefund(refund.metadata));
  const refund = prior ?? await callPolar("/refunds/", "POST", {
    order_id: orderId, amount, reason: duplicate ? "duplicate" : "service_disruption",
    metadata: duplicate ? { hum_duplicate_subscription: true } : { hum_closed_account: true },
  });
  const status = refund?.status;
  if (typeof refund?.id !== "string" ||
    (status !== "pending" && status !== "succeeded" && status !== "failed" && status !== "canceled")) throw new HttpError("upstream");
  await ctx.runMutation(internal.billing.markRefund, { orderId, refundId: refund.id, status });
}

export async function retryRejectedRefund(ctx: ActionCtx, orderId: string) {
  const lease = await ctx.runMutation(internal.billing.leaseRefundRetry, { orderId });
  if (!lease) return;
  try {
    await rejectOrder(ctx, orderId, lease.accountId, lease.paidAt, true);
  } catch {
    // Keep the lease after an ambiguous response. The cron will check Polar again.
    await ctx.runMutation(internal.billing.refundRetryFailed, { orderId });
  }
}

export async function webhook(ctx: ActionCtx, request: Request) {
  const secret = setting(process.env, "POLAR_SANDBOX_WEBHOOK_SECRET", "POLAR_PROD_WEBHOOK_SECRET");
  if (!secret) return failure("offline");
  const raw = new Uint8Array(await readBody(request, 300_000));
  const eventId = await verifyPolar(request.headers, raw, secret, Date.now());
  if (!eventId) return failure("invalid_token");
  const { type, data, timestamp } = parseObject(new TextDecoder().decode(raw));
  if (typeof type !== "string") throw new HttpError("invalid_request");
  if (type === "refund.updated") {
    const refund = record(data);
    const { organization_id, id, order_id, status, metadata } = refund;
    if (organization_id === config().org && typeof id === "string" && typeof order_id === "string" &&
      isHumRefund(metadata) &&
      (status === "succeeded" || status === "failed" || status === "canceled")) {
      await ctx.runMutation(internal.billing.markRefund, {
        orderId: order_id, refundId: id, status, fromWebhook: true,
      });
    }
    return new Response(null, { status: 204 });
  }
  if (!(type.startsWith("subscription.") || type === "customer.state_changed" ||
    type === "order.paid" || type === "order.refunded")) return new Response(null, { status: 204 });
  const row = record(data);
  const customer = type === "customer.state_changed" ? row : record(row.customer);
  const { org } = config();
  const externalId = metadataAccount(row) ?? customer.external_id;
  if ((row.organization_id ?? customer.organization_id) !== org || typeof externalId !== "string") {
    return new Response(null, { status: 204 });
  }

  const account = await ctx.runQuery(internal.billing.accountStatus, { externalId });
  if (!account.active) {
    const eventAt = time(timestamp);
    const paidAt = Number.isFinite(eventAt) ? eventAt : time(row.modified_at ?? row.created_at);
    if (type === "order.paid" && typeof row.id === "string" && Number.isFinite(paidAt)) {
      await rejectOrder(ctx, row.id, externalId, paidAt);
    } else if (type === "subscription.active" && isHumProduct(row) && typeof row.id === "string" &&
      (account.deletedAt == null || (Number.isFinite(paidAt) && paidAt >= account.deletedAt))) {
      const current = await callPolar("/subscriptions/" + encodeURIComponent(row.id));
      if (current && isHumProduct(current) && current.status === "active" &&
        (metadataAccount(current) ?? record(current.customer).external_id) === externalId &&
        record(current.product).organization_id === org) await revokeSubscription(row.id);
    }
    return new Response(null, { status: 204 });
  }

  if (type === "order.paid" && typeof row.id === "string" && typeof row.subscription_id === "string") {
    const duplicate = await ctx.runQuery(internal.billing.duplicateSubscription, {
      account: externalId, subscriptionId: row.subscription_id,
    });
    if (duplicate) await rejectOrder(ctx, row.id, externalId);
  }

  const job = await ctx.runMutation(internal.billing.beginReconciliation, { userId: externalId, eventId });
  if (job) {
    const plan = await reconcile(ctx, job.userId);
    await ctx.runMutation(internal.billing.applyReconciliation, { ...job, eventId, plan });
  }
  return new Response(null, { status: 204 });
}
