import { defineSchema, defineTable } from "convex/server";
import { v } from "convex/values";

export const interval = v.union(v.literal("month"), v.literal("year"));
export const planStatus = v.union(v.literal("active"), v.literal("grace"), v.literal("none"));
export const devicePlatform = v.union(v.literal("macos"), v.literal("ios"));
const nullableText = v.union(v.string(), v.null());
export const meetingFields = {
  clientId: v.string(), title: nullableText, transcript: v.string(), summary: nullableText, notes: nullableText,
  createdAt: v.number(), durationSeconds: v.number(), folder: nullableText, updatedAt: v.number(), deleted: v.boolean(),
};
const nullableTime = v.union(v.number(), v.null());

export default defineSchema({
  users: defineTable({
    clerkUserId: v.string(),
    email: v.string(),
    signInMethod: v.string(),
    createdAt: v.number(),
    trialUsedAt: nullableTime,
    deletedAt: nullableTime,
    deletionStartedAt: v.optional(v.number()),
    billingRevision: v.optional(v.number()),
    appliedBillingRevision: v.optional(v.number()),
    checkoutUntil: v.optional(v.number()), checkoutId: v.optional(v.string()), checkoutUrl: v.optional(v.string()),
    checkoutInterval: v.optional(interval),
    billingCheckedAt: v.optional(v.number()),
    trialCandidate: v.optional(v.object({
      macHash: v.string(), accountHash: v.string(), legacyHash: v.string(), ipHash: v.optional(v.string()), apple: v.boolean(),
    })),
  }).index("by_clerk", ["clerkUserId"]),
  devices: defineTable({
    userId: v.id("users"), tokenHash: v.string(), name: v.string(),
    platform: devicePlatform, macHash: v.string(), createdAt: v.number(),
    lastSeenAt: v.number(), rotatedAt: v.number(), expiresAt: v.number(), revokedAt: nullableTime,
    previousHash: v.optional(v.string()), previousUntil: v.optional(v.number()),
  }).index("by_tokenHash", ["tokenHash"]).index("by_previousHash", ["previousHash"]).index("by_user", ["userId"]),
  linkCodes: defineTable({
    codeHash: v.string(), userId: v.id("users"), challenge: v.string(),
    expiresAt: v.number(), usedAt: nullableTime,
  }).index("by_hash", ["codeHash"]).index("by_user", ["userId"]).index("by_expiry", ["expiresAt"]),
  entitlements: defineTable({
    userId: v.id("users"), source: v.union(v.literal("polar"), v.literal("appstore"), v.literal("trial")),
    status: planStatus, periodStart: v.number(), periodEnd: v.number(),
    externalId: v.union(v.string(), v.null()), interval: v.optional(interval),
    graceEndsAt: v.optional(v.number()),
  }).index("by_user", ["userId"]).index("by_user_source", ["userId", "source"]).index("by_source_end", ["source", "periodEnd"]),
  usage: defineTable({
    userId: v.id("users"), periodStart: v.number(), audioSeconds: v.number(),
    polishTokensIn: v.number(), polishTokensOut: v.number(), costUsd: v.number(),
    pendingAudioSeconds: v.number(),
  }).index("by_user_period", ["userId", "periodStart"]),
  trialLedger: defineTable({
    macHash: v.string(), accountHash: v.string(), userId: v.optional(v.id("users")),
    month: v.string(), spentUsd: v.number(),
  }).index("by_mac", ["macHash"]).index("by_account", ["accountHash"]).index("by_user", ["userId"]),
  trialRate: defineTable({ day: v.string(), key: v.string(), count: v.number() })
    .index("by_day_key", ["day", "key"]),
  trialMonths: defineTable({
    month: v.string(), spentUsd: v.number(), reservedUsd: v.number(),
  }).index("by_month", ["month"]),
  relayReservations: defineTable({
    userId: v.id("users"), usageId: v.id("usage"), audioSeconds: v.number(),
    trialMonthId: v.optional(v.id("trialMonths")), reservedUsd: v.number(),
    trialId: v.optional(v.id("trialLedger")),
  }).index("by_user", ["userId"]),
  deletedBillingAccounts: defineTable({ externalId: v.string(), deletedAt: v.number() })
    .index("by_external", ["externalId"]).index("by_deleted_at", ["deletedAt"]),
  duplicateSubscriptions: defineTable({
    account: v.string(), subscriptionId: v.string(),
    revokedAt: v.optional(v.number()), retryAt: v.optional(v.number()),
  }).index("by_account_subscription", ["account", "subscriptionId"]).index("by_retry", ["retryAt"]),
  rejectedOrders: defineTable({
    orderId: v.string(), leaseUntil: v.number(), refunded: v.boolean(), refundId: v.optional(v.string()),
    refundStatus: v.optional(v.union(v.literal("pending"), v.literal("succeeded"), v.literal("failed"), v.literal("canceled"))),
    retryCount: v.optional(v.number()), alertedAt: v.optional(v.number()),
    accountId: v.optional(v.string()), paidAt: v.optional(v.number()),
  }).index("by_order", ["orderId"]).index("by_status_retry", ["refundStatus", "retryCount"]),
  ownerAlerts: defineTable({
    kind: v.literal("polar_refund_exhausted"), account: v.union(v.string(), v.null()), order: v.string(),
    createdAt: v.number(), resolvedAt: v.union(v.number(), v.null()),
  }).index("by_kind_order", ["kind", "order"]).index("by_resolution", ["resolvedAt", "createdAt"]),
  webhookEvents: defineTable({
    provider: v.literal("polar"), eventId: v.string(), receivedAt: v.number(),
  }).index("by_provider_event", ["provider", "eventId"]),
  syncState: defineTable({
    userId: v.id("users"), historyEnabled: v.boolean(), historyDeletedAt: v.number(), historyUpdatedAt: v.optional(v.number()),
    meetingsDeletedAt: v.optional(v.number()),
  }).index("by_user", ["userId"]),
  settings: defineTable({
    userId: v.id("users"), key: v.string(), value: v.any(), updatedAt: v.number(),
  }).index("by_user_key", ["userId", "key"]),
  dictionary: defineTable({
    userId: v.id("users"), word: v.string(), deleted: v.boolean(), updatedAt: v.number(),
  }).index("by_user_word", ["userId", "word"]).index("by_deleted_update", ["deleted", "updatedAt"]),
  meetings: defineTable({ userId: v.id("users"), ...meetingFields })
    .index("by_user_client", ["userId", "clientId"]).index("by_user_updated", ["userId", "updatedAt"]),
  history: defineTable({
    userId: v.id("users"), clientId: v.string(), text: v.string(),
    createdAt: v.number(), appName: v.string(), wordCount: v.number(),
  }).index("by_user_client", ["userId", "clientId"]).index("by_user_created", ["userId", "createdAt"]),
});
