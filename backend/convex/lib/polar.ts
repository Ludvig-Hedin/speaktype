import type { ActionCtx } from "../_generated/server";
import type { Doc } from "../_generated/dataModel";
import { internal } from "../_generated/api";
import { day } from "./access";
import { accountOrigin, devSetting, polarOrigin } from "./config";
import { verifyPolar } from "./crypto";
import { failure, HttpError, parseObject, readBody, record } from "./http";

function config() {
  const org = devSetting(process.env, "POLAR_SANDBOX_ORGANIZATION");
  const token = devSetting(process.env, "POLAR_SANDBOX_ACCESS_TOKEN");
  const month = devSetting(process.env, "POLAR_SANDBOX_MONTH_PRODUCT");
  const year = devSetting(process.env, "POLAR_SANDBOX_YEAR_PRODUCT");
  if (!org || !token || !month || !year) throw new HttpError("offline");
  return { org, token, products: { month, year } };
}

async function callPolar(path: string, method = "GET", data?: object) {
  const { token } = config();
  const response = await fetch(polarOrigin + "/v1" + path, {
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
  if (url.protocol !== "https:" || url.hostname !== "sandbox.polar.sh" || url.username || url.password) {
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
  const product = await callPolar("/products/" + encodeURIComponent(products[interval]));
  if (product?.organization_id !== org || product.recurring_interval !== interval || product.is_archived) {
    throw new HttpError("offline");
  }
  if (!await ctx.runMutation(internal.billing.beginCheckout, { userId: user._id })) throw new HttpError("conflict");
  const checkout = await callPolar("/checkouts/", "POST", {
    products: [products[interval]], external_customer_id: user._id, customer_email: user.email,
    success_url: back, return_url: back,
  });
  if (checkout?.organization_id !== org) throw new HttpError("upstream");
  return { url: polarURL(checkout.url) };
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
  await callPolar("/customers/" + encodeURIComponent(state.id), "DELETE");
}

function time(value: unknown) {
  return typeof value === "string" ? Date.parse(value) : NaN;
}

function list(value: unknown) {
  if (!Array.isArray(value)) throw new HttpError("upstream");
  return value.map(record);
}

async function reconcile(userId: string) {
  const state = await customerState(userId);
  if (!state) return null;
  const { products, org } = config();
  const now = Date.now();
  const active = list(state.active_subscriptions);
  const due = await callPolar("/subscriptions/?" + new URLSearchParams({
    organization_id: org, customer_id: String(state.id), status: "past_due", limit: "25",
  }));
  const candidates = [...active.filter((row) => row.status !== "past_due"), ...list(due?.items)];
  const plans = await Promise.all(candidates.map(async (row) => {
    const interval = row.product_id === products.month ? "month" : row.product_id === products.year ? "year" : null;
    if (!interval || typeof row.id !== "string") return null;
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
    if (newest.status === "refunded" || newest.status === "partially_refunded") return { ...plan, status: "none" } as const;
    if (row.status === "active" && periodEnd > now) return { ...plan, status: "active" } as const;
    if (row.status !== "past_due") return null;

    // Polar exposes when the first renewal attempt moved the subscription past due.
    const pastDueAt = time(row.past_due_at);
    if (!Number.isFinite(pastDueAt)) throw new HttpError("upstream");
    return { ...plan, status: "grace", graceEndsAt: pastDueAt + 7 * day } as const;
  }));
  const priority = { active: 3, grace: 2, none: 1 };
  return plans.filter((plan) => plan !== null)
    .sort((a, b) => priority[b.status] - priority[a.status] || b.periodEnd - a.periodEnd)[0] ?? null;
}

export async function webhook(ctx: ActionCtx, request: Request) {
  const secret = devSetting(process.env, "POLAR_SANDBOX_WEBHOOK_SECRET");
  if (!secret) return failure("offline");
  const raw = new Uint8Array(await readBody(request, 300_000));
  const eventId = await verifyPolar(request.headers, raw, secret, Date.now());
  if (!eventId) return failure("invalid_token");
  const { type, data } = parseObject(new TextDecoder().decode(raw));
  if (typeof type !== "string") throw new HttpError("invalid_request");
  if (!(type.startsWith("subscription.") || type === "customer.state_changed" ||
    type === "order.paid" || type === "order.refunded")) return new Response(null, { status: 204 });
  const row = record(data);
  const customer = type === "customer.state_changed" ? row : record(row.customer);
  const { org } = config();
  if ((row.organization_id ?? customer.organization_id) !== org || typeof customer.external_id !== "string") {
    return new Response(null, { status: 204 });
  }
  const job = await ctx.runMutation(internal.billing.beginReconciliation, { userId: customer.external_id, eventId });
  if (job) {
    const plan = await reconcile(job.userId);
    await ctx.runMutation(internal.billing.applyReconciliation, { ...job, eventId, plan });
  }
  return new Response(null, { status: 204 });
}
