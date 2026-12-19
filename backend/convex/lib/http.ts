import { digest, opaque32 } from "./crypto";

const errors = {
  invalid_token: [401, "Please sign in again."],
  invalid_code: [400, "This link expired. Start again in Hum."],
  invalid_request: [400, "The request was not valid."],
  quota_reached: [402, "You have used your Hum Cloud hours for this month."],
  trial_paused: [503, "New trial usage is temporarily paused. Try again later."],
  trial_over: [402, "Your Hum Cloud trial has ended or reached its limit."],
  no_entitlement: [403, "Hum Pro is required."],
  history_disabled: [403, "Turn on history sync before uploading entries."],
  conflict: [409, "Refresh and try again."],
  busy: [429, "Too many requests. Try again in a moment."],
  offline: [503, "This service is temporarily unavailable."],
  upstream: [502, "The service could not complete your request. Try again."],
  too_large: [413, "This request is too large."],
  no_subscription: [404, "There is no subscription to manage."],
} as const;

export class HttpError extends Error {
  constructor(public code: keyof typeof errors) {
    super(code);
  }
}

export function json(value: unknown, status = 200, headers?: HeadersInit) {
  const response = Response.json(value, { status, headers });
  response.headers.set("Cache-Control", "no-store");
  return response;
}

export function failure(code: keyof typeof errors) {
  const [status, message] = errors[code];
  return json({ error: code, message }, status);
}

export async function deviceHash(request: Request) {
  const token = request.headers.get("Authorization")?.match(/^Bearer (\S+)$/i)?.[1];
  if (!token || !opaque32.test(token)) throw new HttpError("invalid_token");
  return digest(token);
}

export function record(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) throw new HttpError("invalid_request");
  return value as Record<string, unknown>;
}

export async function readBody(request: Request, limit: number) {
  if (Number(request.headers.get("Content-Length")) > limit) throw new HttpError("too_large");
  const reader = request.body?.getReader();
  if (!reader) throw new HttpError("invalid_request");
  const chunks: Uint8Array[] = [];
  let length = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      length += value.length;
      if (length > limit) {
        await reader.cancel();
        throw new HttpError("too_large");
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }
  const bytes = new Uint8Array(length);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.length;
  }
  return bytes.buffer;
}

export function parseObject(text: string) {
  try {
    return record(JSON.parse(text));
  } catch {
    throw new HttpError("invalid_request");
  }
}

export async function readJson(request: Request, limit = 16_384) {
  if (request.headers.get("Content-Type")?.split(";")[0] !== "application/json") {
    throw new HttpError("invalid_request");
  }
  return parseObject(new TextDecoder().decode(await readBody(request, limit)));
}
