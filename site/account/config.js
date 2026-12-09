export const humDevSite = "https://graceful-pony-469.eu-west-1.convex.site";

export function devConfig(origin, config) {
  const local = /^http:\/\/(localhost|127\.0\.0\.1):\d+$/;
  if (!local.test(origin) || config?.backendUrl !== humDevSite ||
    typeof config.clerkPublishableKey !== "string" ||
    !/^pk_test_[a-z\d+/=_-]+$/i.test(config.clerkPublishableKey)) {
    throw new Error("Hum account is unavailable here.");
  }
  return config;
}
