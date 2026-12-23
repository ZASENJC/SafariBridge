"use strict";
const byId = id => document.getElementById(id);
const labels = {
  active:"运行中", paused:"已暂停", restored:"已停用", native:"待导入", pending:"同步中",
  conflict:"待选择", error:"需处理", setup:"待设置", imported:"已核对", forward:"待连接"
};
function render(status) {
  const phase = status?.phase;
  byId("state").textContent = labels[phase] || "未连接";
  byId("state").dataset.kind = ["active","imported"].includes(phase) ? "ok" :
    ["native","conflict","error","forward"].includes(phase) ? "warn" : "";
  byId("arrow").textContent = ({both:"⇄",toChrome:"←",toSafari:"→"})[status?.direction] ?? "···";
  byId("bookmarks").textContent = status?.bookmarks?.toLocaleString() ?? "—";
  byId("queued").textContent = status?.queued?.toLocaleString() ?? "—";
  byId("dashboard").disabled = !status;
  byId("dashboard").textContent = status ? "打开同步面板" : "请在 Mac 打开 SafariBridge";
}
async function refresh() {
  try { render(await chrome.runtime.sendMessage("status")); } catch { render(null); }
}
byId("dashboard").addEventListener("click",async () => {
  try {
    const result = await chrome.runtime.sendMessage("dashboard");
    if (result?.ok) window.close();
    else render(null);
  } catch { render(null); }
});
byId("account").addEventListener("click",async () => {
  try {
    await chrome.tabs.create({url:"chrome://settings/syncSetup/advanced",active:true});
    window.close();
  } catch { byId("account").textContent = "chrome://settings/syncSetup/advanced"; }
});
refresh();
setInterval(refresh,2000);
