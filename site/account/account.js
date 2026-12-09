import { byId, connectClerk, mountSignIn, requestAccount, showMessage } from "./shared.js";

const status = byId("status");
const error = byId("error");
const dialog = byId("delete-dialog");
const dates = new Intl.DateTimeFormat(undefined, { dateStyle: "medium" });
const numbers = new Intl.NumberFormat(undefined, { maximumFractionDigits: 1 });
const plans = { free: "Free", trial: "Trial", pro: "Hum Pro", grace: "Hum Pro" };
const notices = {
  quota_reached: "You’ve used your Hum Cloud hours for this month.",
  trial_over: "Your trial has ended.",
  payment_failed: "Your payment failed. Update your payment details to keep Hum Pro.",
  pro_ended: "Your Hum Pro subscription has ended.",
};

function report(issue, target = error) {
  showMessage(target, issue.message || "Try again in a moment.");
}

async function run(button, work, errorTarget = error) {
  button.disabled = true;
  showMessage(errorTarget, "");
  try {
    await work();
  } catch (issue) {
    report(issue, errorTarget);
  } finally {
    button.disabled = false;
  }
}

function renderDevices(session, entries) {
  const devices = byId("devices");
  devices.replaceChildren();
  byId("no-devices").hidden = entries.length !== 0;
  for (const device of entries) {
    const row = document.createElement("li");
    const name = document.createElement("span");
    name.textContent = device.name;
    const button = document.createElement("button");
    button.type = "button";
    button.className = "button";
    button.textContent = "Sign out";
    button.setAttribute("aria-label", "Sign out " + device.name);
    button.onclick = () => run(button, async () => {
      await requestAccount(session, "/web/account/devices/revoke", "POST", { id: device.id });
      await loadAccount(session);
      showMessage(status, device.name + " signed out.");
    });
    row.append(name, button);
    devices.append(row);
  }
}

async function loadAccount(session) {
  const account = await requestAccount(session, "/web/account");
  showMessage(byId("email"), account.email);
  showMessage(byId("plan"), account.interval === "month" ? "Hum Pro monthly"
    : account.interval === "year" ? "Hum Pro yearly" : plans[account.plan]);
  byId("usage-row").hidden = !account.usage.limitSeconds;
  byId("usage").textContent = account.usage.limitSeconds <= 5_400
    ? numbers.format(account.usage.usedSeconds / 60) + " of 90 min"
    : numbers.format(account.usage.usedSeconds / 3600) + " of 15 hr";
  const reset = account.usage.resetsAt;
  byId("reset-row").hidden = !reset || account.plan === "grace";
  byId("reset-label").textContent = account.plan === "trial" ? "Trial ends" : "Resets";
  if (reset) byId("resets").textContent = dates.format(reset);
  showMessage(byId("notice"), notices[account.notice] ?? "");
  byId("manage-actions").hidden = !account.hasBilling;
  renderDevices(session, account.devices);
  byId("account").hidden = false;
}

async function start() {
  const session = await connectClerk();
  showMessage(status, "");
  if (!session.clerk.session) {
    mountSignIn(session.clerk);
    return;
  }

  await loadAccount(session);
  byId("manage").onclick = (event) => run(event.currentTarget, async () => {
    const { url } = await requestAccount(session, "/web/account/portal", "POST");
    const target = new URL(url);
    if (target.origin !== "https://sandbox.polar.sh") throw new Error("Could not open your subscription.");
    location.assign(target.href);
  });
  byId("sign-out").onclick = (event) => run(event.currentTarget, async () => {
    await session.clerk.signOut({ redirectUrl: "/account/" });
  });
  byId("delete-account").onclick = () => {
    showMessage(byId("delete-error"), "");
    dialog.showModal();
  };
  byId("confirm-delete").onclick = (event) => run(event.currentTarget, async () => {
    const result = await requestAccount(session, "/web/account/delete", "DELETE", { confirm: true });
    dialog.close();
    byId("account").hidden = true;
    byId("email").hidden = true;
    showMessage(status, result?.deletionPending ? "Your account deletion is in progress." : "Your account was deleted.");
  }, byId("delete-error"));
}

start().catch((issue) => {
  showMessage(status, "");
  report(issue);
});
