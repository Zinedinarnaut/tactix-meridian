"use strict";

const byId = id => document.getElementById(id);
const roles = ["gateway", "entry", "middle", "exit"];
const controls = {state: byId("retry"), probe: byId("probe"), pause: byId("pause"), rebuild: byId("rebuild")};
const progress = {
  state: "Checking the local circuit…",
  probe: "Testing the local request path…",
  pause: "Stopping the middle relay…",
  rebuild: "Starting a fresh circuit…",
};
const elapsed = new Intl.NumberFormat(undefined, {maximumFractionDigits: 2});
let busy = false;

function validState(state) {
  if (!Number.isSafeInteger(state?.generation) || state.generation < 1 ||
      !roles.every(role => typeof state.running?.[role] === "boolean")) return false;
  const result = state.result;
  if (result === null) return true;
  if (!Number.isFinite(result?.elapsedMs) || result.elapsedMs < 0 ||
      !Number.isSafeInteger(result.originHits) || result.originHits < 0) return false;
  return result.status === "error" || (result.status === "passed" && result.originHits === 1) ||
    (result.status === "blocked" && result.originHits === 0);
}

function showResult(result, available) {
  const outcome = byId("outcome");
  if (result) outcome.dataset.result = result.status;
  else delete outcome.dataset.result;
  let title = available ? "No test yet" : "Result unavailable";
  let detail = available ? "Page hits count requests that reach the generated page." : "";
  if (result?.status === "passed") {
    title = "Test passed";
    detail = "The page returned the expected response through all three relays.";
  } else if (result?.status === "blocked") {
    title = "Blocked as expected";
    detail = "The request stopped without reaching the test page.";
  } else if (result?.status === "error") {
    title = "Test failed";
    detail = "TACTIX Meridian couldn’t verify the response. Rebuild the circuit and try again.";
  }
  byId("verdict").textContent = title;
  byId("detail").textContent = detail;
  byId("elapsed").textContent = result ? elapsed.format(result.elapsedMs) + " ms" : "—";
  byId("hits").textContent = result ? String(result.originHits) : "—";
}

function showState(state) {
  const available = state !== null;
  const running = state?.running;
  const ready = available && roles.every(role => running[role]);
  const paused = running?.gateway && running.entry && !running.middle && running.exit;
  byId("failure").hidden = available;
  byId("generation").textContent = available ? "Generation " + state.generation : "";
  for (const role of roles) {
    const node = byId(role);
    if (available) node.dataset.live = String(running[role]);
    else delete node.dataset.live;
    node.querySelector(".status").textContent = !available ? "Unknown" : running[role] ? "Running" : "Stopped";
  }
  byId("route-title").textContent = !available ? "Circuit unavailable" : ready ? "Circuit ready" :
    paused ? "Middle relay stopped" : "Circuit interrupted";
  let hint = "Send a test through the three encrypted relays.";
  if (!available) hint = "Retry to check the current state.";
  else if (paused && !state.result) hint = "Send a test to check that the route blocks the request.";
  else if (paused && state.result?.status === "passed") hint = "Send another test with the middle relay stopped.";
  else if (!ready) hint = "Rebuild to start a fresh circuit.";
  else if (state.result?.status === "passed") hint = "Stop the middle relay to test a broken route.";
  else if (state.result) hint = "Rebuild to start a fresh circuit.";
  byId("hint").textContent = hint;
  controls.rebuild.disabled = !available;
  controls.pause.disabled = !ready;
  controls.probe.disabled = !ready && !paused;
  controls.state.disabled = available;
  showResult(state?.result, available);
}

async function request(action) {
  if (busy) return;
  busy = true;
  const source = controls[action];
  const hadFocus = document.activeElement === source;
  const route = document.querySelector(".route");
  route.setAttribute("aria-busy", "true");
  document.body.dataset.action = action;
  byId("announcement").textContent = progress[action];
  byId("hint").textContent = progress[action];
  for (const button of Object.values(controls)) button.disabled = true;
  source.setAttribute("aria-busy", "true");
  try {
    const response = await fetch("./" + action, {
      method: action === "state" ? "GET" : "POST",
      headers: {"X-Atlas-Lab": "1"},
      credentials: "omit", mode: "same-origin", cache: "no-store", redirect: "error",
      signal: AbortSignal.timeout(30000),
    });
    if (!response.ok) throw new Error("Local test unavailable");
    const state = await response.json();
    if (!validState(state)) throw new Error("Unknown circuit response");
    showState(state);
    byId("announcement").textContent = action === "probe" && state.result ?
      [byId("verdict"), byId("detail"), byId("elapsed")].map(el => el.textContent).join(" ") +
      ". Page hits " + state.result.originHits + "." :
      byId("route-title").textContent + ". " + byId("generation").textContent + ". " + byId("hint").textContent;
  } catch {
    // A failed response can follow a successful mutation. Only Retry (GET)
    // may restore the controls, never silently replay the action.
    showState(null);
    byId("announcement").textContent = byId("hint").textContent;
  } finally {
    busy = false;
    route.setAttribute("aria-busy", "false");
    source.removeAttribute("aria-busy");
    delete document.body.dataset.action;
    if (hadFocus && document.activeElement === document.body) {
      const next = [source, controls.probe, controls.rebuild, controls.state].find(button => !button.disabled);
      next?.focus({preventScroll: true});
    }
  }
}

for (const [action, button] of Object.entries(controls)) {
  button.addEventListener("click", () => request(action));
}
request("state");
