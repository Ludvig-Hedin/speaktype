import { accountConfig, isLocalAccount } from "./config.js";

const clerkScript = "https://cdn.jsdelivr.net/npm/@clerk/clerk-js@6.50.1/dist/clerk.browser.js";
const clerkIntegrity = "sha384-FOH7cdZIV6ebgeOsyb95clnUv/7kx8Ty2jumQt6nsaavVQsCE3IAt23czf/27Ota";
// Clerk ships its sign-in UI separately. Keep both versions from the same Clerk release.
const clerkUiVersion = "1.47.2";
const clerkUiScript = `https://cdn.jsdelivr.net/npm/@clerk/ui@${clerkUiVersion}/dist/ui.browser.js`;
const clerkUiIntegrity = "sha384-cF3mpw0n1T6AccVcjKsHZSPtXmfItGBA/MRLzdHha2hPSh8aOWR/T9plDm5uSFi3";

export const byId = (id) => document.getElementById(id);

export function showMessage(element, message) {
  element.textContent = message;
  element.hidden = !message;
}

export async function connectClerk() {
  // An HTTPS relay may serve the dev site. Validate the returned config against
  // this origin, the fixed dev backend and a Clerk test key before loading Clerk.
  const file = isLocalAccount(location.origin) ? "dev-config.json" : "production-config.json";
  const response = await fetch("/account/" + file, { cache: "no-store", redirect: "error" });
  if (!response.ok) throw new Error("Hum sign-in is unavailable.");
  const { backendUrl, clerkPublishableKey, polarOrigin } = accountConfig(location.origin, await response.json());
  const load = (src, integrity, data = {}) => new Promise((resolve, reject) => {
    const script = document.createElement("script");
    script.src = src;
    script.integrity = integrity;
    script.crossOrigin = "anonymous";
    Object.assign(script.dataset, data);
    script.onload = resolve;
    script.onerror = () => reject(new Error("Hum sign-in could not load."));
    document.head.append(script);
  });
  await Promise.all([
    load(clerkUiScript, clerkUiIntegrity),
    load(clerkScript, clerkIntegrity, { clerkPublishableKey }),
  ]);
  const clerk = window.Clerk;
  const ClerkUI = window.__internal_ClerkUICtor;
  if (!clerk || typeof ClerkUI !== "function" || ClerkUI.version !== clerkUiVersion) {
    throw new Error("Hum sign-in could not load.");
  }
  const styles = getComputedStyle(document.documentElement);
  const theme = (name) => styles.getPropertyValue(name).trim();
  await clerk.load({ ui: { ClerkUI }, appearance: {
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
