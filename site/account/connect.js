import { byId, connectClerk, mountSignIn, requestAccount, showMessage } from "./shared.js";

const params = new URLSearchParams(location.search);
const state = params.get("state");
const challenge = params.get("challenge");
const scheme = params.get("scheme") === "hum" ? "hum" : "speaktype";
const deviceType = scheme === "hum" ? "iPhone" : "Mac";
const deviceName = params.get("device")?.replace(/[\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069]/g, "").trim().slice(0, 120);
const cancel = byId("cancel");
const connectMac = byId("connect-mac");
const retry = byId("retry");
const status = byId("status");
const error = byId("error");
const openHum = byId("open-hum");
const prompt = byId("device-prompt");
prompt.textContent = "Sign in to connect Hum on your " + deviceType + ".";
connectMac.textContent = "Connect this " + deviceType;

function callback(value) {
  return scheme + "://connected?" + new URLSearchParams({ ...value, state });
}

function displaySignInMethod(clerk) {
  const email = clerk.user?.primaryEmailAddress?.emailAddress?.toLowerCase();
  const linked = (clerk.user?.externalAccounts ?? [])
    .filter((account) => account.emailAddress?.toLowerCase() === email)
    .map((account) => account.provider.replace(/^oauth_/, ""));
  return linked.length === 1 && ["apple", "google"].includes(linked[0]) ? linked[0] : "email";
}

async function link(session) {
  connectMac.hidden = true;
  retry.hidden = true;
  showMessage(error, "");
  showMessage(status, "Connecting to Hum…");
  try {
    const { code } = await requestAccount(session, "/web/devices/link", "POST", {
      challenge, signInMethod: displaySignInMethod(session.clerk),
    });
    if (!/^[A-Za-z0-9_-]{43}$/.test(code)) throw new Error("Could not connect to Hum.");
    const url = callback({ code });
    openHum.href = url;
    openHum.hidden = false;
    showMessage(status, "Return to Hum to finish signing in.");
    location.replace(url);
  } catch (issue) {
    showMessage(status, "");
    showMessage(error, issue.message || "Could not connect to Hum.");
    retry.hidden = false;
  }
}

async function start() {
  if (!state || !/^[A-Za-z0-9._~-]{16,128}$/.test(state) ||
    !challenge || !/^[A-Za-z0-9_-]{43}$/.test(challenge)) {
    showMessage(status, "");
    showMessage(error, "Start sign-in again from Hum on your " + deviceType + ".");
    return;
  }
  cancel.href = callback({ error: "cancelled" });
  cancel.hidden = false;

  const session = await connectClerk();
  retry.onclick = () => link(session);
  if (!session.clerk.session) {
    showMessage(status, "");
    mountSignIn(session.clerk);
    return;
  }
  showMessage(status, "");
  prompt.textContent = "Connect Hum on " + (deviceName || "your " + deviceType) + ".";
  connectMac.hidden = false;
  connectMac.onclick = () => link(session);
}

start().catch((issue) => {
  showMessage(status, "");
  showMessage(error, issue.message || "Could not load Hum sign-in.");
});
