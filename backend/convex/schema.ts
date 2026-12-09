import { defineSchema, defineTable } from "convex/server";
import { v } from "convex/values";

export const interval = v.union(v.literal("month"), v.literal("year"));
export const planStatus = v.union(v.literal("active"), v.literal("grace"), v.literal("none"));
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
    checkoutUntil: v.optional(v.number()),
  }).index("by_clerk", ["clerkUserId"]),
  devices: defineTable({
    userId: v.id("users"), tokenHash: v.string(), name: v.string(),
    platform: v.literal("macos"), macHash: v.string(), createdAt: v.number(),
    lastSeenAt: v.number(), rotatedAt: v.number(), expiresAt: v.number(), revokedAt: nullableTime,
  }).index("by_tokenHash", ["tokenHash"]).index("by_user", ["userId"]),
  linkCodes: defineTable({
    codeHash: v.string(), userId: v.id("users"), challenge: v.string(),
    expiresAt: v.number(), usedAt: nullableTime,
  }).index("by_hash", ["codeHash"]).index("by_user", ["userId"]).index("by_expiry", ["expiresAt"]),
  entitlements: defineTable({
    userId: v.id("users"), source: v.union(v.literal("polar"), v.literal("appstore"), v.literal("trial")),
    status: planStatus, periodStart: v.number(), periodEnd: v.number(),
    externalId: v.union(v.string(), v.null()), interval: v.optional(interval),
    graceEndsAt: v.optional(v.number()),
  }).index("by_user", ["userId"]).index("by_user_source", ["userId", "source"]),
  usage: defineTable({
    userId: v.id("users"), periodStart: v.number(), audioSeconds: v.number(),
    polishTokensIn: v.number(), polishTokensOut: v.number(), costUsd: v.number(),
    pendingAudioSeconds: v.number(),
  }).index("by_user_period", ["userId", "periodStart"]),
  trialLedger: defineTable({
    macHash: v.string(), accountHash: v.string(), userId: v.optional(v.id("users")),
    month: v.string(), spentUsd: v.number(),
  }).index("by_mac", ["macHash"]).index("by_account", ["accountHash"]).index("by_user", ["userId"]),
  trialMonths: defineTable({
    month: v.string(), spentUsd: v.number(), reservedUsd: v.number(),
  }).index("by_month", ["month"]),
  relayReservations: defineTable({
    userId: v.id("users"), usageId: v.id("usage"), audioSeconds: v.number(),
    trialMonthId: v.optional(v.id("trialMonths")), reservedUsd: v.number(),
    trialId: v.optional(v.id("trialLedger")),
  }).index("by_user", ["userId"]),
  webhookEvents: defineTable({
    provider: v.literal("polar"), eventId: v.string(), receivedAt: v.number(),
  }).index("by_provider_event", ["provider", "eventId"]),
  syncState: defineTable({
    userId: v.id("users"), historyEnabled: v.boolean(), historyDeletedAt: v.number(),
  }).index("by_user", ["userId"]),
  settings: defineTable({
    userId: v.id("users"), key: v.string(), value: v.any(), updatedAt: v.number(),
  }).index("by_user_key", ["userId", "key"]),
  dictionary: defineTable({
    userId: v.id("users"), word: v.string(), deleted: v.boolean(), updatedAt: v.number(),
  }).index("by_user_word", ["userId", "word"]),
  history: defineTable({
    userId: v.id("users"), clientId: v.string(), text: v.string(),
    createdAt: v.number(), appName: v.string(), wordCount: v.number(),
  }).index("by_user_client", ["userId", "clientId"]).index("by_user_created", ["userId", "createdAt"]),
});
