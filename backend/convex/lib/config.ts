export type Environment = Record<string, string | undefined>;
export const humDevSite = "https://graceful-pony-469.eu-west-1.convex.site";
export const polarOrigin = "https://sandbox-api.polar.sh";
export const openRouterOrigin = "https://openrouter.ai/api/v1";

export function isDev(env: Environment) {
  return env.HUM_ENV === "development" && env.CONVEX_SITE_URL === humDevSite;
}

export function devSetting(env: Environment, name: string) {
  if (!isDev(env)) return undefined;
  return env[name] || undefined;
}

export function clerkIssuer(env: Environment) {
  const issuer = devSetting(env, "CLERK_DEV_ISSUER");
  return issuer && /^https:\/\/[a-z\d-]+\.clerk\.accounts\.dev$/i.test(issuer) ? issuer : undefined;
}

export function clerkSecret(env: Environment) {
  const secret = devSetting(env, "CLERK_DEV_SECRET");
  return secret?.startsWith("sk_test_") ? secret : undefined;
}

export function openRouterKey(env: Environment) {
  // OpenRouter does not distinguish sandbox keys by prefix. Provision this
  // variable only with a dedicated key whose verified credit limit is $5.
  return devSetting(env, "OPENROUTER_SANDBOX_KEY");
}

export function trialCap(env: Environment) {
  const cap = Number(devSetting(env, "TRIAL_MONTHLY_CAP_USD"));
  return Number.isFinite(cap) && cap > 0 && cap <= 5 ? cap : 0;
}

export function accountOrigin(env: Environment) {
  const setting = devSetting(env, "ACCOUNT_DEV_ORIGIN");
  if (!setting) return undefined;
  try {
    const url = new URL(setting);
    if (url.origin !== setting) return undefined;
    if (url.hostname === "localhost" || url.hostname === "127.0.0.1") {
      return url.protocol === "http:" ? url.origin : undefined;
    }
  } catch {
    return undefined;
  }
}
