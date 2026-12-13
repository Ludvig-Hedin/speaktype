import { v, type Infer } from "convex/values";
import { internal } from "./_generated/api";
import { internalMutation, type MutationCtx, type QueryCtx } from "./_generated/server";
import type { Id } from "./_generated/dataModel";
import { day, deviceAccount, loadAccess, touchDevice } from "./lib/access";

import { meetingFields } from "./schema";

const MAX_ENTRIES = 100;
const MAX_WORDS = 2_000;
const MAX_DELETION_MARKERS = 4_000;
const markerRetention = 90 * day;
const PAGE_SIZE = 30;
const allowed = new Set(["hotkey", "spokenLanguage", "polishEnabled", "polishStyle", "removeFillerWords"]);

function timestamp(value: unknown, now: number): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0 && value <= now + 60_000;
}

const settingsChanges = v.array(v.object({ key: v.string(), value: v.any(), updatedAt: v.number() }));
const dictionaryChanges = v.array(v.object({ word: v.string(), deleted: v.boolean(), updatedAt: v.number() }));
export const historyItem = v.object({
  clientId: v.string(), text: v.string(), createdAt: v.number(), appName: v.string(), wordCount: v.number(),
});

async function authorize(ctx: QueryCtx, tokenHash: string, now: number) {
  const account = await deviceAccount(ctx, tokenHash, now);
  if (!account) return { error: "invalid_token" } as const;
  if (!(await loadAccess(ctx, account.user, now)).snapshot.syncEnabled) return { error: "no_entitlement" } as const;
  return { account };
}

function syncProfile(ctx: QueryCtx, userId: Id<"users">) {
  return ctx.db.query("syncState").withIndex("by_user", (q) => q.eq("userId", userId)).unique();
}

async function snapshot(ctx: QueryCtx, userId: Id<"users">) {
  const settings = await ctx.db.query("settings").withIndex("by_user_key", (q) => q.eq("userId", userId)).collect();
  const dictionary = await ctx.db.query("dictionary").withIndex("by_user_word", (q) => q.eq("userId", userId)).collect();
  const profile = await syncProfile(ctx, userId);
  return {
    settings: settings.map(({ key, value, updatedAt }) => ({ key, value, updatedAt })),
    dictionary: dictionary.map(({ word, deleted, updatedAt }) => ({ word, deleted, updatedAt })),
    historyEnabled: profile?.historyEnabled ?? false,
    historyEnabledUpdatedAt: profile?.historyUpdatedAt ?? profile?.historyDeletedAt ?? 0,
  };
}

function settingValue(key: string, value: unknown) {
  if (!allowed.has(key)) return false;
  if (key === "polishEnabled" || key === "removeFillerWords") return typeof value === "boolean";
  if (key === "hotkey" && value && typeof value === "object" && !Array.isArray(value)) {
    return Object.entries(value).length <= 16 &&
      Object.entries(value).every(([key, part]) => /^[a-zA-Z][a-zA-Z0-9_]{0,31}$/.test(key) &&
        (typeof part === "boolean" || Number.isSafeInteger(part) || (typeof part === "string" && part.length <= 64)));
  }
  return typeof value === "string" && value.length <= 128;
}

export const read = internalMutation({
  args: { tokenHash: v.string() },
  handler: async (ctx, { tokenHash }) => {
    const now = Date.now();
    const auth = await authorize(ctx, tokenHash, now);
    if (!auth.account) return auth;
    await touchDevice(ctx, auth.account.device, now, tokenHash);
    return snapshot(ctx, auth.account.user._id);
  },
});

export const merge = internalMutation({
  args: { tokenHash: v.string(), settings: settingsChanges, dictionary: dictionaryChanges, historyEnabled: v.optional(v.boolean()), historyEnabledUpdatedAt: v.optional(v.number()) },
  handler: async (ctx, args) => {
    const now = Date.now();
    const auth = await authorize(ctx, args.tokenHash, now);
    if (!auth.account) return auth;
    const userId = auth.account.user._id;
    const { settings, dictionary } = args;
    const profile = await syncProfile(ctx, userId);
    if (args.historyEnabledUpdatedAt !== undefined &&
      (args.historyEnabled === undefined || !timestamp(args.historyEnabledUpdatedAt, now))) {
      return { error: "invalid_request" } as const;
    }
    if (settings.length + dictionary.length > MAX_ENTRIES ||
      settings.some(({ key, value, updatedAt }) => !settingValue(key, value) || !timestamp(updatedAt, now)) ||
      dictionary.some(({ word, updatedAt }) => !word.trim() || word.length > 200 ||
        /[\u0000-\u001f]/.test(word) || ["__proto__", "constructor", "prototype"].includes(word) || !timestamp(updatedAt, now))) {
      return { error: "invalid_request" } as const;
    }
    const existing = await ctx.db.query("dictionary").withIndex("by_user_word", (q) => q.eq("userId", userId)).collect();
    const byWord = new Map(existing.map((entry) => [entry.word, entry]));
    const changes = dictionary.filter(({ word, deleted, updatedAt }) => {
      const old = byWord.get(word);
      if (!old) return updatedAt > now - markerRetention;
      return updatedAt > old.updatedAt || (updatedAt === old.updatedAt && deleted && !old.deleted);
    });
    let activeWords = existing.filter((row) => !row.deleted).length;
    let markers = existing.length - activeWords;
    for (const { word, deleted } of changes) {
      const old = byWord.get(word);
      activeWords += Number(!deleted) - Number(old?.deleted === false);
      markers += Number(deleted) - Number(old?.deleted === true);
    }
    if (activeWords > MAX_WORDS || markers > MAX_DELETION_MARKERS) {
      return { error: "invalid_request" } as const;
    }
    await touchDevice(ctx, auth.account.device, now, args.tokenHash);
    for (const { key, ...entry } of settings) {
      const row = await ctx.db.query("settings").withIndex("by_user_key", (q) => q.eq("userId", userId).eq("key", key)).unique();
      if (!row) await ctx.db.insert("settings", { userId, key, ...entry });
      else if (entry.updatedAt > row.updatedAt) await ctx.db.patch(row._id, entry);
    }
    for (const { word, ...entry } of changes) {
      const row = byWord.get(word);
      if (row) await ctx.db.patch(row._id, entry);
      else await ctx.db.insert("dictionary", { userId, word, ...entry });
    }
    if (args.historyEnabled !== undefined) {
      const historyUpdatedAt = args.historyEnabledUpdatedAt ?? now;
      const previous = profile?.historyUpdatedAt ?? profile?.historyDeletedAt ?? 0;
      if (!profile) {
        await ctx.db.insert("syncState", { userId, historyEnabled: args.historyEnabled, historyDeletedAt: 0, historyUpdatedAt });
      } else if (historyUpdatedAt > previous || (historyUpdatedAt === previous && !args.historyEnabled)) {
        await ctx.db.patch(profile._id, { historyEnabled: args.historyEnabled, historyUpdatedAt });
      }
    }
    return snapshot(ctx, userId);
  },
});

export const uploadHistory = internalMutation({
  args: { tokenHash: v.string(), items: v.array(historyItem) },
  handler: async (ctx, { tokenHash, items }) => {
    const now = Date.now();
    const auth = await authorize(ctx, tokenHash, now);
    if (!auth.account) return auth;
    const userId = auth.account.user._id;
    const profile = await syncProfile(ctx, userId);
    if (!profile?.historyEnabled) return { error: "history_disabled" } as const;
    if (items.length > 50 || items.some((item) => !timestamp(item.createdAt, now) || item.clientId.length > 128 ||
      !item.clientId || !item.text.trim() || item.text.length > 24_000 || item.appName.length > 180 ||
      !Number.isSafeInteger(item.wordCount) || item.wordCount < 0)) return { error: "invalid_request" } as const;

    await touchDevice(ctx, auth.account.device, now, tokenHash);
    for (const item of items) {
      if (item.createdAt <= profile.historyDeletedAt) continue;
      const older = await ctx.db.query("history").withIndex("by_user_client",
        (q) => q.eq("userId", userId).eq("clientId", item.clientId)).first();
      if (!older) await ctx.db.insert("history", { userId, ...item });
    }
    return {};
  },
});

export const readHistory = internalMutation({
  args: { tokenHash: v.string(), cursor: v.union(v.string(), v.null()) },
  handler: async (ctx, { tokenHash, cursor }) => {
    const now = Date.now();
    const auth = await authorize(ctx, tokenHash, now);
    if (!auth.account) return auth;
    const userId = auth.account.user._id;
    await touchDevice(ctx, auth.account.device, now, tokenHash);
    const profile = await syncProfile(ctx, userId);
    if (!profile?.historyEnabled) return { items: [], cursor: null };
    const result = await ctx.db.query("history").withIndex("by_user_created",
      (q) => q.eq("userId", userId).gt("createdAt", profile.historyDeletedAt)).order("desc")
      .paginate({ cursor, numItems: PAGE_SIZE });
    return {
      items: result.page.map(({ clientId, text, createdAt, appName, wordCount }) => ({ clientId, text, createdAt, appName, wordCount })),
      cursor: result.isDone ? null : result.continueCursor,
    };
  },
});

const meetingItem = v.object(meetingFields);
export type MeetingNote = Infer<typeof meetingItem>;
const meetingPageSize = 8;
export const meetingWriteBatch = 8;
const meetingID = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i;

export function parseMeetings(value: unknown, now: number): MeetingNote[] | null {
  if (!Array.isArray(value) || value.length > 50) return null;
  const encoder = new TextEncoder();
  const items: MeetingNote[] = [];
  for (const raw of value) {
    if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
    const { clientId, title, transcript, summary, notes, createdAt, durationSeconds, folder, updatedAt, deleted, ...other } = raw;
    if (Object.keys(other).length || typeof clientId !== "string" || !meetingID.test(clientId) ||
      typeof transcript !== "string" || transcript.length > 400_000 ||
      !nullableTextFits(title, 200) || !nullableTextFits(summary, 100_000) ||
      !nullableTextFits(notes, 100_000) || !nullableTextFits(folder, 60) ||
      !timestamp(createdAt, now) || !timestamp(updatedAt, now) || updatedAt < createdAt ||
      !Number.isFinite(durationSeconds) || durationSeconds < 0 || typeof deleted !== "boolean") return null;
    const textBytes = [title, transcript, summary, notes, folder]
      .reduce((sum, text) => sum + encoder.encode(text ?? "").byteLength, 0);
    if (textBytes > 750_000 || encoder.encode(JSON.stringify(raw)).byteLength > 750_000) return null;
    items.push({ clientId: clientId.toLowerCase(), title, transcript, summary, notes,
      createdAt, durationSeconds, folder, updatedAt, deleted });
  }
  return items;
}

function nullableTextFits(value: unknown, limit: number): value is string | null {
  return value === null || (typeof value === "string" && value.length <= limit);
}

export const uploadMeetings = internalMutation({
  args: { tokenHash: v.string(), items: v.array(meetingItem) },
  handler: async (ctx, { tokenHash, items }) => {
    const now = Date.now();
    const auth = await authorize(ctx, tokenHash, now);
    if (!auth.account) return auth;
    const userId = auth.account.user._id;
    const profile = await syncProfile(ctx, userId);
    if (!profile?.historyEnabled) return { error: "history_disabled" } as const;
    const cutoff = profile.meetingsDeletedAt;
    await touchDevice(ctx, auth.account.device, now, tokenHash);
    for (const item of items) {
      if (cutoff !== undefined && item.updatedAt <= cutoff) continue;
      const old = await ctx.db.query("meetings").withIndex("by_user_client",
        (q) => q.eq("userId", userId).eq("clientId", item.clientId)).unique();
      if (old && (old.updatedAt > item.updatedAt ||
        (old.updatedAt === item.updatedAt && (old.deleted || !item.deleted)))) continue;
      // A tombstone keeps just the identity and ordering fields.
      const fields = item.deleted ? { ...item, title: null, transcript: "", summary: null, notes: null, folder: null } : item;
      if (old) await ctx.db.replace(old._id, { userId, ...fields });
      else await ctx.db.insert("meetings", { userId, ...fields });
    }
    return {};
  },
});

export const readMeetings = internalMutation({
  args: { tokenHash: v.string(), cursor: v.union(v.string(), v.null()) },
  handler: async (ctx, { tokenHash, cursor }) => {
    const now = Date.now();
    const auth = await authorize(ctx, tokenHash, now);
    if (!auth.account) return auth;
    const userId = auth.account.user._id;
    await touchDevice(ctx, auth.account.device, now, tokenHash);
    const profile = await syncProfile(ctx, userId);
    if (!profile?.historyEnabled) return { items: [], cursor: null };
    const result = await ctx.db.query("meetings").withIndex("by_user_updated",
      (q) => q.eq("userId", userId).gt("updatedAt", profile.meetingsDeletedAt ?? -1)).order("desc")
      .paginate({ cursor, numItems: meetingPageSize });
    return {
      items: result.page.map(({ _id, _creationTime, userId, ...item }) => item),
      cursor: result.isDone ? null : result.continueCursor,
    };
  },
});

async function clearSyncedHistory(ctx: MutationCtx, tokenHash: string, includeDictation: boolean) {
  const now = Date.now();
  // Privacy controls stay available even when the subscription expires.
  const account = await deviceAccount(ctx, tokenHash, now);
  if (!account) return { error: "invalid_token" } as const;
  const userId = account.user._id;
  const profile = await syncProfile(ctx, userId);
  const latestMeeting = await ctx.db.query("meetings")
    .withIndex("by_user_updated", (q) => q.eq("userId", userId)).order("desc").first();
  const latestHistory = includeDictation ? await ctx.db.query("history")
    .withIndex("by_user_created", (q) => q.eq("userId", userId)).order("desc").first() : null;
  const cutoff = Math.max(now, latestHistory?.createdAt ?? 0, latestMeeting?.updatedAt ?? 0,
    profile?.historyDeletedAt ?? 0, profile?.meetingsDeletedAt ?? 0, profile?.historyUpdatedAt ?? 0);
  const state = {
    historyEnabled: false, historyUpdatedAt: cutoff, meetingsDeletedAt: cutoff,
    historyDeletedAt: includeDictation ? cutoff : (profile?.historyDeletedAt ?? 0),
  };
  if (profile) await ctx.db.patch(profile._id, state);
  else await ctx.db.insert("syncState", { userId, ...state });
  await ctx.scheduler.runAfter(0, internal.sync.purgeMeetings, { userId, cutoff });
  if (includeDictation) await ctx.scheduler.runAfter(0, internal.sync.purgeHistory, { userId, cutoff });
  return {};
}

export const deleteHistory = internalMutation({
  args: { tokenHash: v.string() },
  handler: (ctx, { tokenHash }) => clearSyncedHistory(ctx, tokenHash, true),
});

export const deleteMeetings = internalMutation({
  args: { tokenHash: v.string() },
  handler: (ctx, { tokenHash }) => clearSyncedHistory(ctx, tokenHash, false),
});

export const purgeMeetings = internalMutation({
  args: { userId: v.id("users"), cutoff: v.number() },
  handler: async (ctx, { userId, cutoff }) => {
    const rows = await ctx.db.query("meetings").withIndex("by_user_updated",
      (q) => q.eq("userId", userId).lte("updatedAt", cutoff)).take(meetingPageSize);
    for (const row of rows) await ctx.db.delete(row._id);
    if (rows.length === meetingPageSize) await ctx.scheduler.runAfter(0, internal.sync.purgeMeetings, { userId, cutoff });
  },
});

export const purgeHistory = internalMutation({
  args: { userId: v.id("users"), cutoff: v.number() },
  handler: async (ctx, { userId, cutoff }) => {
    const rows = await ctx.db.query("history").withIndex("by_user_created",
      (q) => q.eq("userId", userId).lte("createdAt", cutoff)).take(100);
    for (const row of rows) await ctx.db.delete(row._id);
    if (rows.length === 100) await ctx.scheduler.runAfter(0, internal.sync.purgeHistory, { userId, cutoff });
  },
});

export const pruneDictionaryMarkers = internalMutation({
  args: {},
  handler: async (ctx) => {
    const cutoff = Date.now() - markerRetention;
    const markers = await ctx.db.query("dictionary")
      .withIndex("by_deleted_update", (q) => q.eq("deleted", true).lte("updatedAt", cutoff)).take(250);
    for (const marker of markers) await ctx.db.delete(marker._id);
    if (markers.length === 250) await ctx.scheduler.runAfter(0, internal.sync.pruneDictionaryMarkers, {});
  },
});
