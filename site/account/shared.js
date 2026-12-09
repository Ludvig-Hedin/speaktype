import { accountConfig, isLocalAccount } from "./config.js";

const clerkScript = "https://cdn.jsdelivr.net/npm/@clerk/clerk-js@6.50.1/dist/clerk.browser.js";
const clerkIntegrity = "sha384-FOH7cdZIV6ebgeOsyb95clnUv/7kx8Ty2jumQt6nsaavVQsCE3IAt23czf/27Ota";

export const byId = (id) => document.getElementById(id);

export function showMessage(element, message) {
  element.textContent = message;
  element.hidden = !message;
}

export async function connectClerk() {
  const file = isLocalAccount(location.origin) ? "dev-config.json" : "production-config.json";
  const response = await fetch("/account/" + file, { cache: "no-store", redirect: "error" });
  if (!response.ok) throw new Error("Hum sign-in is unavailable.");
  const { backendUrl, clerkPublishableKey, polarOrigin } = accountConfig(location.origin, await response.json());
  await new Promise((resolve, reject) => {
    const script = document.createElement("script");
    script.src = clerkScript;
    script.integrity = clerkIntegrity;
    script.crossOrigin = "anonymous";
    script.dataset.clerkPublishableKey = clerkPublishableKey;
    script.onload = resolve;
    script.onerror = () => reject(new Error("Hum sign-in could not load."));
    document.head.append(script);
  });
  const clerk = window.Clerk;
  if (!clerk) throw new Error("Hum sign-in could not load.");
  const styles = getComputedStyle(document.documentElement);
  const theme = (name) => styles.getPropertyValue(name).trim();
  await clerk.load({ appearance: {
    variables: {
      colorPrimary: theme("--primary"),
      colorPrimaryForeground: theme("--on-primary"),
      colorText: theme("--ink"),
      colorTextSecondary: theme("--body"),
      colorBackground: theme("--card"),
      colorInputBackground: theme("--card"),
      colorInputText: theme("--ink"),
      colorBorder: theme("--line"),
      colorDanger: theme("--danger"),
      borderRadius: "12px",
      fontFamily: "Inter, system-ui, sans-serif",
    },
    elements: { rootBox: { width: "100%" }, cardBox: { marginInline: "auto", maxWidth: "100%" } },
  } });
  return { clerk, backendUrl, polarOrigin };
}

export function mountSignIn(clerk) {
  const next = new URL(location.pathname + location.search, location.origin).href;
  clerk.mountSignIn(byId("sign-in"), {
    routing: "hash",
    forceRedirectUrl: next,
    signUpForceRedirectUrl: next,
  });
}

export async function requestAccount({ clerk, backendUrl }, path, method = "GET", data) {
  const jwt = await clerk.session?.getToken({ template: "convex" });
  if (!jwt) throw new Error("Sign in again to continue.");
  const response = await fetch(backendUrl + path, {
    method,
    headers: {
      Authorization: "Bearer " + jwt,
      ...(data ? { "Content-Type": "application/json" } : {}),
    },
    body: data ? JSON.stringify(data) : undefined,
    cache: "no-store",
    redirect: "error",
  });
  if (response.status === 204) return null;
  const result = await response.json();
  if (!response.ok) throw new Error(result.message || "Try again in a moment.");
  return result;
}
