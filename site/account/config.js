export const humDevSite = "https://graceful-pony-469.eu-west-1.convex.site";
export const isLocalAccount = (origin) => /^http:\/\/(localhost|127\.0\.0\.1):\d+$/.test(origin);

export function devConfig(origin, config) {
  if (!isLocalAccount(origin) || config?.backendUrl !== humDevSite ||
    typeof config.clerkPublishableKey !== "string" ||
    !/^pk_test_[a-z\d+/=_-]+$/i.test(config.clerkPublishableKey)) {
    throw new Error("Hum account is unavailable here.");
  }
  return config;
}

export function accountConfig(origin, config) {
  if (isLocalAccount(origin)) return { ...devConfig(origin, config), polarOrigin: "https://sandbox.polar.sh" };
  if (!/^https:\/\/[a-z\d-]+(?:\.[a-z\d-]+)+$/i.test(origin) || config?.siteOrigin !== origin ||
    config.backendUrl === humDevSite || !/^https:\/\/[a-z\d-]+(?:\.[a-z\d-]+)*\.convex\.site$/i.test(config.backendUrl) ||
    typeof config.clerkPublishableKey !== "string" || !/^pk_live_[a-z\d+/=_-]+$/i.test(config.clerkPublishableKey)) {
    throw new Error("Hum account is unavailable here.");
  }
  return { ...config, polarOrigin: "https://polar.sh" };
}
