export type Environment = Record<string, string | undefined>;
export const humDevSite = "https://earnest-greyhound-204.eu-west-1.convex.site";
export const openRouterOrigin = "https://openrouter.ai/api/v1";

export function isDev(env: Environment) {
  return env.HUM_ENV === "development" && env.CONVEX_SITE_URL === humDevSite;
}

const httpsOrigin = /^https:\/\/[a-z\d-]+(?:\.[a-z\d-]+)+$/i;

export function isProduction(env: Environment) {
  const site = env.HUM_PROD_SITE_URL;
  return env.HUM_ENV === "production" && !!site && site !== humDevSite &&
    /^https:\/\/[a-z\d-]+(?:\.[a-z\d-]+)*\.convex\.site$/i.test(site) && env.CONVEX_SITE_URL === site;
}

export function setting(env: Environment, devName: string, prodName = devName) {
  if (isDev(env)) return env[devName] || undefined;
  if (isProduction(env)) return env[prodName] || undefined;
}

export function clerkIssuer(env: Environment) {
  const issuer = setting(env, "CLERK_DEV_ISSUER", "CLERK_PROD_ISSUER");
  if (!issuer || !httpsOrigin.test(issuer)) return undefined;
  const development = issuer.endsWith(".clerk.accounts.dev");
  return development === isDev(env) ? issuer : undefined;
}

export function clerkSecret(env: Environment) {
  const secret = setting(env, "CLERK_DEV_SECRET", "CLERK_PROD_SECRET");
  return secret?.startsWith(isDev(env) ? "sk_test_" : "sk_live_") ? secret : undefined;
}

export function openRouterKey(env: Environment) {
  return setting(env, "OPENROUTER_SANDBOX_KEY", "OPENROUTER_PROD_KEY");
}

export function polarOrigins(env: Environment) {
  if (isDev(env)) return { api: "https://sandbox-api.polar.sh", web: "https://sandbox.polar.sh" };
  if (isProduction(env)) return { api: "https://api.polar.sh", web: "https://polar.sh" };
}

export function trialCap(env: Environment) {
  const cap = Number(setting(env, "TRIAL_MONTHLY_CAP_USD"));
  return Number.isFinite(cap) && cap > 0 && (!isDev(env) || cap <= 5) ? cap : 0;
}

export function accountOrigin(env: Environment) {
  const origin = setting(env, "ACCOUNT_DEV_ORIGIN", "ACCOUNT_PROD_ORIGIN");
  if (origin && (isDev(env) ? /^http:\/\/(localhost|127\.0\.0\.1):\d+$/.test(origin) : httpsOrigin.test(origin))) {
    return origin;
  }
}
