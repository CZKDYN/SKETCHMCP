"use strict";
const byId = id => document.getElementById(id);
let lastUpdate = performance.now();
function set(id, text, granted = false) {
  const element = byId(id);
  if (element.textContent !== text) element.textContent = text;
  element.classList.toggle("granted", granted);
}

function render(s) {
  lastUpdate = performance.now();
  const unknown = !s.version;
  const editing = s.mode === "EDIT_ENABLED";
  document.body.dataset.state = s.status;
  set("status", s.status);
  set("version", unknown ? "" : "v" + s.version);
  set("title", s.title || "—");
  set("target", unknown ? "Check the native menu" : [
    s.target || "No client", s.modified ? "Modified" : (s.saved ? "Saved" : "Unsaved"),
    s.revision == null ? "" : "Revision " + s.revision
  ].filter(Boolean).join("  ·  "));
  set("mode", unknown ? "Unknown" : editing ? "Enabled" : "Off", editing);
  set("camera", unknown ? "Unknown" : s.camera ? "Allowed" : "Off", s.camera);
  set("deletion", unknown ? "Unknown" : s.deletion ? s.deletion + " s left" : "Off", !!s.deletion);
  let hint = "Choose Connect from Extensions › TielSketch MCP to start a new session.";
  if (s.status === "Error") hint = "Check Show Diagnostics in the native menu.";
  else if (s.session) hint = s.audit ? "Audit only. Geometry editing is disabled." :
    "Permissions apply to this client and model. Use the native menu to change them.";
  else if (s.instance) hint = "Run ping from the intended Codex client.";
  set("hint", unknown ? "Check Connection Status in the native menu." : hint);
  set("info", unknown ? "Unavailable" : [
    "SketchUp  " + s.host,
    "Instance  " + (s.instance || "—"),
    "Session   " + (s.session || "—"),
    "Model     " + (s.model || "—"),
    "Last OK   " + (s.success || "—"),
    "Error     " + (s.error || "—")
  ].join("\n"));
}
byId("stop").addEventListener("click", () => {
  render({status: "Stopping"});
  window.sketchup.emergencyStop();
});
function refresh() {
  if (performance.now() - lastUpdate > 3000) render({status: "Status unavailable"});
  window.sketchup.refresh();
}
window.setInterval(refresh, 750);
refresh();
