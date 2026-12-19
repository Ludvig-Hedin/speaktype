const encoder = new TextEncoder();
export const opaque32 = /^[A-Za-z0-9_-]{43}$/;
export const pkceVerifier = /^[A-Za-z0-9._~-]{43,128}$/;

export function base64url(bytes: Uint8Array) {
  return btoa(String.fromCharCode(...bytes)).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
}

export function randomToken() {
  return base64url(crypto.getRandomValues(new Uint8Array(32)));
}

export async function digest(value: string) {
  return base64url(new Uint8Array(await crypto.subtle.digest("SHA-256", encoder.encode(value))));
}

export async function keyedHash(secret: string, value: string) {
  const key = await crypto.subtle.importKey("raw", encoder.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return base64url(new Uint8Array(await crypto.subtle.sign("HMAC", key, encoder.encode(value))));
}

export function canonicalTrialEmail(email: string) {
  const [local, domain] = email.toLowerCase().split("@");
  const base = local.split("+")[0];
  return domain === "gmail.com" || domain === "googlemail.com"
    ? base.replaceAll(".", "") + "@gmail.com"
    : base + "@" + domain;
}

export async function verifyPolar(headers: Headers, body: Uint8Array, secret: string, now: number) {
  const id = headers.get("webhook-id");
  const timestamp = headers.get("webhook-timestamp");
  const signature = headers.get("webhook-signature");
  if (!id || id.length > 200 || !timestamp || !/^\d{1,12}$/.test(timestamp) || !signature ||
    Math.abs(now - Number(timestamp) * 1000) > 300_000) return null;
  try {
    // Polar exposes a raw signing secret. Standard Webhooks prefixes are base64.
    const material = secret.startsWith("whsec_")
      ? Uint8Array.from(atob(secret.slice(6)), (byte) => byte.charCodeAt(0))
      : encoder.encode(secret);
    const key = await crypto.subtle.importKey("raw", material, { name: "HMAC", hash: "SHA-256" }, false, ["verify"]);
    const prefix = encoder.encode(id + "." + timestamp + ".");
    const signed = new Uint8Array(prefix.length + body.length);
    signed.set(prefix);
    signed.set(body, prefix.length);
    for (const candidate of signature.split(" ").slice(0, 8)) {
      if (!/^v1,[A-Za-z0-9+/]{43}=$/.test(candidate)) continue;
      const bytes = Uint8Array.from(atob(candidate.slice(3)), (byte) => byte.charCodeAt(0));
      if (await crypto.subtle.verify("HMAC", key, bytes, signed)) return id;
    }
  } catch {
    return null;
  }
  return null;
}
