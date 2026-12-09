import { parseBuffer } from "music-metadata";
import { internal } from "./_generated/api";
import type { ActionCtx } from "./_generated/server";
import { openRouterKey, openRouterOrigin, trialCap } from "./lib/config";
import { deviceHash, failure, HttpError, parseObject, readBody, record } from "./lib/http";

const transcriptionModel = "openai/gpt-transcribe";
const polishModel = "anthropic/claude-haiku-5.5";
const transcriptionUsdPerSecond = 0.0045 / 60;
const polishInputUsdPerToken = 0.10 / 1_000_000;
const polishOutputUsdPerToken = 0.50 / 1_000_000;
const audioMime: Record<string, string> = {
  wav: "audio/wav", m4a: "audio/mp4", mp3: "audio/mpeg", flac: "audio/flac",
  ogg: "audio/ogg", webm: "audio/webm", aac: "audio/aac",
};

function safeHints(value: unknown, maxCount: number, maxLength: number) {
  if (value === undefined) return undefined;
  if (!Array.isArray(value) || value.length > maxCount ||
    value.some((entry) => typeof entry !== "string" || entry.length > maxLength)) throw new HttpError("invalid_request");
  return value as string[];
}

const minBytesPerSecond: Record<string, number> = {
  wav: 32_000, m4a: 4_000, mp3: 1_000, flac: 128, ogg: 750, webm: 750, aac: 4_000,
};

function polishCost(tokensIn: number, tokensOut: number) {
  return tokensIn * polishInputUsdPerToken + tokensOut * polishOutputUsdPerToken;
}

async function duration(bytes: Uint8Array, extension: string) {
  if (!Object.hasOwn(audioMime, extension) || bytes.byteLength === 0) throw new HttpError("invalid_request");
  try {
    const metadata = await parseBuffer(bytes, { mimeType: audioMime[extension] }, { duration: true, skipCovers: true });
    const seconds = metadata.format.duration;
    if (seconds && Number.isFinite(seconds)) return Math.max(seconds, bytes.byteLength / minBytesPerSecond[extension]);
  } catch {
    // All parser errors share the same public error.
  }
  throw new HttpError("invalid_request");
}

async function transcription(request: Request) {
  const type = request.headers.get("Content-Type") ?? "";
  const bytes = await readBody(request, 18_000_000);
  if (type.split(";")[0] === "application/json") {
    const input = parseObject(new TextDecoder().decode(bytes));
    const audio = record(input.input_audio);
    if (input.model !== transcriptionModel || typeof audio.data !== "string" || typeof audio.format !== "string") {
      throw new HttpError("invalid_request");
    }
    let decoded;
    try {
      decoded = Uint8Array.from(atob(audio.data), (byte) => byte.charCodeAt(0));
    } catch {
      throw new HttpError("invalid_request");
    }
    const options = input.provider === undefined ? {} : record(record(record(input.provider).options).openai);
    const languages = safeHints(options.languages, 4, 20);
    const keywords = safeHints(options.keywords, 30, 200);
    return {
      body: JSON.stringify({
        model: transcriptionModel,
        input_audio: { data: audio.data, format: audio.format },
        ...(languages || keywords ? { provider: { options: { openai: { languages, keywords } } } } : {}),
      }),
      headers: { "Content-Type": "application/json" } as Record<string, string>,
      audioSeconds: await duration(decoded, audio.format),
    };
  }
  if (!type.startsWith("multipart/form-data;")) throw new HttpError("invalid_request");
  let form;
  try {
    form = await new Response(bytes, { headers: { "Content-Type": type } }).formData();
  } catch {
    throw new HttpError("invalid_request");
  }
  const file = form.get("file");
  if (!(file instanceof File) || form.get("model") !== transcriptionModel ||
    (form.has("response_format") && form.get("response_format") !== "json")) throw new HttpError("invalid_request");
  const extension = file.name.split(".").at(-1)?.toLowerCase() ?? "";
  if (!Object.hasOwn(audioMime, extension)) throw new HttpError("invalid_request");
  // Copy the audio into a fresh Blob. The Convex runtime drops a parsed File when it re-encodes the form.
  const audio = new Uint8Array(await file.arrayBuffer());
  const body = new FormData();
  body.set("model", transcriptionModel);
  body.set("response_format", "json");
  body.set("file", new Blob([audio], { type: audioMime[extension] }), "audio." + extension);
  for (const key of ["language", "prompt"]) {
    const value = form.get(key);
    if (value === null) continue;
    if (typeof value !== "string" || value.length > (key === "language" ? 20 : 6_000)) throw new HttpError("invalid_request");
    body.set(key, value);
  }
  return { body, headers: {} as Record<string, string>, audioSeconds: await duration(audio, extension) };
}

async function polish(request: Request) {
  const type = request.headers.get("Content-Type")?.split(";")[0];
  if (type !== "application/json") throw new HttpError("invalid_request");
  const input = parseObject(new TextDecoder().decode(await readBody(request, 320_000)));
  const { model, messages, max_tokens: maxTokens = 16_000 } = input;
  if (model !== polishModel || !Array.isArray(messages) || messages.length !== 2 ||
    typeof maxTokens !== "number" || !Number.isInteger(maxTokens) || maxTokens < 1 || maxTokens > 16_000) {
    throw new HttpError("invalid_request");
  }
  const cleanMessages = messages.map((message, index) => {
    const { role, content } = record(message);
    if (role !== (index === 0 ? "system" : "user") || typeof content !== "string") throw new HttpError("invalid_request");
    return { role, content };
  });
  const inputBytes = new TextEncoder().encode(cleanMessages.map(({ content }) => content).join("")).length;
  if (inputBytes > 96_000) throw new HttpError("too_large");
  const dictationBytes = new TextEncoder().encode(cleanMessages[1].content).length;
  const outputLimit = Math.min(maxTokens, 4_096, Math.max(256, Math.ceil(dictationBytes / 2)));
  return {
    body: JSON.stringify({
      model, messages: cleanMessages, max_tokens: outputLimit,
      reasoning: { enabled: false }, provider: { data_collection: "deny" },
    }),
    headers: { "Content-Type": "application/json" },
    audioSeconds: 0,
    // UTF-8 bytes bound text token counts. Leave room for chat framing.
    upperUsd: polishCost(inputBytes + 128, outputLimit),
  };
}

function quantity(value: unknown, integer = false) {
  return typeof value === "number" && Number.isFinite(value) && value >= 0 &&
    (!integer || Number.isSafeInteger(value)) ? value : undefined;
}

export async function relay(ctx: ActionCtx, request: Request, kind: "transcribe" | "polish") {
  const tokenHash = await deviceHash(request);
  if (!await ctx.runQuery(internal.devices.deviceUser, { tokenHash })) return failure("invalid_token");
  const key = openRouterKey(process.env);
  if (!key) return failure("offline");
  const input = kind === "transcribe"
    ? { ...await transcription(request), upperUsd: 0 }
    : await polish(request);
  const upperUsd = kind === "transcribe" ? input.audioSeconds * transcriptionUsdPerSecond : input.upperUsd;
  const reservation = await ctx.runMutation(internal.metering.reserve, {
    tokenHash, upperUsd, audioSeconds: input.audioSeconds, trialCap: trialCap(process.env),
  });
  if (reservation.error) return failure(reservation.error);

  const id = reservation.id;
  let result;
  let response: Response;
  try {
    const upstream = await fetch(openRouterOrigin + (kind === "transcribe" ? "/audio/transcriptions" : "/chat/completions"), {
      method: "POST",
      headers: { ...input.headers, Authorization: "Bearer " + key },
      body: input.body,
      redirect: "error",
      signal: AbortSignal.timeout(105_000),
    });
    if (upstream.ok) {
      const bytes = await upstream.arrayBuffer();
      const payload = JSON.parse(new TextDecoder().decode(bytes));
      const usage = record(payload.usage ?? {});
      const tokensIn = kind === "polish" ? quantity(usage.prompt_tokens, true) : 0;
      const tokensOut = kind === "polish" ? quantity(usage.completion_tokens, true) : 0;
      const audioSeconds = kind === "transcribe"
        ? quantity(usage.seconds) ?? quantity(usage.audio_seconds) ?? input.audioSeconds : 0;
      const estimatedCost = kind === "transcribe" ? audioSeconds * transcriptionUsdPerSecond
        : tokensIn !== undefined && tokensOut !== undefined ? polishCost(tokensIn, tokensOut) : upperUsd;
      result = { audioSeconds, tokensIn: tokensIn ?? 0, tokensOut: tokensOut ?? 0, costUsd: quantity(usage.cost) ?? estimatedCost };
      response = tokensIn === undefined || tokensOut === undefined
        ? failure("upstream")
        : new Response(bytes, { status: upstream.status, headers: {
          "Content-Type": upstream.headers.get("Content-Type") ?? "application/json", "Cache-Control": "no-store",
        } });
    } else {
      // Never log the body: provider errors can echo the user's dictation.
      const detail = await upstream.json().catch(() => null) as { error?: { code?: unknown } } | null;
      const code = detail?.error?.code;
      console.warn("relay upstream", kind, upstream.status, typeof code === "number" || typeof code === "string" ? String(code).slice(0, 40) : "");
      result = { audioSeconds: 0, tokensIn: 0, tokensOut: 0, costUsd: 0 };
      response = failure("upstream");
    }
  } catch (issue) {
    console.warn("relay failed", kind, issue instanceof Error ? issue.name : "unknown");
    response = failure("upstream");
  }
  await ctx.runMutation(internal.metering.settle, { id, result });
  return response;
}
