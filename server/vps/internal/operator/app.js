"use strict";
const $ = (id) => document.getElementById(id);
let csrf = "";

async function post(path, body = {}) {
  const headers = {"Content-Type": "application/json"};
  if (csrf) headers["X-P4P-CSRF"] = csrf;
  const response = await fetch("/admin/" + path, {
    method: "POST", headers, body: JSON.stringify(body), credentials: "same-origin",
    cache: "no-store", redirect: "error"
  });
  if (!response.ok) throw new Error(response.status === 401 ? "Authorization failed." : "Request failed.");
  return response.json();
}

function buffer(s) {
  const base = s.replace(/-/g, "+").replace(/_/g, "/");
  return Uint8Array.from(atob(base + "=".repeat((4 - base.length % 4) % 4)), c => c.charCodeAt(0));
}

function b64(v) {
  return btoa(Array.from(new Uint8Array(v), b => String.fromCharCode(b)).join(""))
    .replace(/=/g, "").replace(/\+/g, "-").replace(/\//g, "_");
}

function options(raw) {
  const p = raw.publicKey;
  p.challenge = buffer(p.challenge);
  if (p.user) p.user.id = buffer(p.user.id);
  for (const k of ["allowCredentials", "excludeCredentials"]) {
    for (const c of p[k] || []) c.id = buffer(c.id);
  }
  return {publicKey: p};
}

function credential(c, registering) {
  const out = {id: c.id, rawId: b64(c.rawId), type: c.type, clientExtensionResults: c.getClientExtensionResults(),
    authenticatorAttachment: c.authenticatorAttachment, response: {clientDataJSON: b64(c.response.clientDataJSON)}};
  if (registering) {
    out.response.attestationObject = b64(c.response.attestationObject);
    if (c.response.getTransports) out.response.transports = c.response.getTransports();
  } else {
    for (const k of ["authenticatorData", "signature", "userHandle"]) {
      if (c.response[k]) out.response[k] = b64(c.response[k]);
    }
  }
  return out;
}

function logStatus(text) { $("status").textContent = text; }
function show(active) { $("login").hidden = active; $("operator").hidden = !active; }

async function refresh() {
  const data = await post("services");
  const target = $("services");
  target.replaceChildren();
  if (data.services.length === 0) {target.textContent = "No local services."; return;}
  for (const service of data.services) {
    const line = document.createElement("div");
    const label = document.createElement("span");
    label.textContent = service.tenant_id + " / " + service.library_id + (service.suspended ? " (suspended)" : "");
    const button = document.createElement("button");
    button.type = "button";
    button.textContent = service.suspended ? "Resume local service" : "Suspend local service";
    button.addEventListener("click", () => run(async () => {
      await post("suspension", {tenant_id: service.tenant_id, library_id: service.library_id, suspended: !service.suspended});
      await refresh();
    }));
    line.append(label, " ", button);
    if (service.max_items > 0) {
      const quota = document.createElement("input");
      quota.type = "number";
      quota.min = "1";
      quota.max = "100000";
      quota.value = String(service.max_items);
      quota.setAttribute("aria-label", "Catalog item quota for " + service.tenant_id);
      const update = document.createElement("button");
      update.type = "button";
      update.textContent = "Set item quota";
      update.addEventListener("click", () => run(async () => {
        const limit = quota.valueAsNumber;
        if (!Number.isInteger(limit) || limit < 1 || limit > 100000) throw new Error("Quota must be 1 to 100,000 items.");
        await post("quota", {tenant_id:service.tenant_id, library_id:service.library_id, max_items:limit});
        await refresh();
      }));
      line.append(" ", quota, " ", update);
    }
    target.append(line);
  }
}

async function ceremony(register) {
  if (!navigator.credentials) throw new Error("This browser cannot use a passkey on this origin.");
  const mode = register ? "register" : "login";
  const value = $("setup-token").value;
  $("setup-token").value = "";
  const begin = await post(mode + "/begin", register ? {token:value} : {});
  const auth = register ? await navigator.credentials.create(options(begin.options)) : await navigator.credentials.get(options(begin.options));
  if (!auth) throw new Error("No passkey was returned.");
  const done = await post(mode + "/finish", {flow_id:begin.flow_id, credential:credential(auth,register)});
  csrf = done.csrf;show(true);await refresh();
}

async function run(f) {
  logStatus("");
  try {await f();} catch (e) { logStatus(e.message || "Operation failed."); }
}
$("sign-in").addEventListener("click", () => run(() => ceremony(false)));
$("register").addEventListener("click", () => run(() => ceremony(true)));
$("refresh").addEventListener("click", () => run(refresh));
$("sign-out").addEventListener("click", () => run(async () => {
  await post("logout");csrf = "";$("invitation").textContent = "";show(false);
}));
$("invite").addEventListener("click", () => run(async () => {
  $("invitation").textContent = "";
  const result = await post("invitation", {purpose:$("purpose").value, tenant_id:$("tenant").value});
  $("invitation").textContent = "Invitation: " + result.invitation + " (expires " + result.expires_at + ")";
}));
(async () => {
  try {csrf = (await post("session")).csrf;} catch (_) {show(false);return;}
  show(true);await run(refresh);
})();
