// Adapted from Safari Sync background.js (Bryce Cole, MIT).
// Native messaging only. No content scripts, tab access, site permissions or network.
"use strict";
const HOST = "local.stu.safaribridge";
const ROOT = { "bookmarks-bar": "bar", bookmarksBar: "bar", other: "other", mobile: "mobile" };
const legacyRoots = { 1: "bar", 2: "other", 3: "mobile" };
function canonical(node) {
  const result = { children: (node.children || []).map(canonical), title: node.title };
  if (node.url !== undefined) result.url = node.url;
  return result;
}
async function fingerprint(value) {
  const bytes = new TextEncoder().encode(JSON.stringify(value));
  const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
  return [...hash].map(n => n.toString(16).padStart(2,"0")).join("");
}
async function snapshot() {
  const [top] = await chrome.bookmarks.getTree();
  const roots = {};
  for (const node of top.children) {
    if (node.unmodifiable || node.folderType === "managed") continue;
    const key = ROOT[node.folderType] || legacyRoots[node.id];
    if (!key) continue;
    // Do not guess which store to modify if local and account roots coexist.
    if (roots[key]?.children.length && node.children.length) throw Error("multiple-roots");
    if (!roots[key] || node.children.length) roots[key] = node;
  }
  if (!roots.bar || !roots.other) throw Error("missing-root");
  const tree = {};
  for (const key of ["bar","mobile","other"]) tree[key] = (roots[key]?.children || []).map(canonical);
  return { roots, tree, digest: await fingerprint(tree) };
}
async function unchanged(node) {
  const [current] = await chrome.bookmarks.getSubTree(node.id);
  if (!current || current.parentId !== node.parentId || JSON.stringify(canonical(current)) !== JSON.stringify(canonical(node))) {
    throw Error("concurrent-edit");
  }
}
async function syncFolder(parent, desired) {
  const current = [...(parent.children || [])];
  const parentId = parent.id;
  for (let index=0; index<desired.length; ++index) {
    const want = desired[index];
    const match = (n) => want.url !== undefined ? n.url === want.url : n.url === undefined && n.title === want.title;
    let pos = current.findIndex((n,j) => j >= index && match(n) && n.title === want.title);
    if (pos === -1 && want.url !== undefined) {
      // Reserve exact title matches needed later, even if several bookmarks share an address.
      const reserved = new Map();
      for (const later of desired.slice(index+1)) {
        if (later.url === want.url) reserved.set(later.title, (reserved.get(later.title)||0)+1);
      }
      pos = current.findIndex((n,j) => {
        if (j < index || !match(n)) return false;
        const copies = reserved.get(n.title)||0;
        if (copies === 0) return true;
        reserved.set(n.title,copies-1);
        return false;
      });
    }
    let node;
    if (pos === -1) {
      const args = { parentId, index, title: want.title };
      if (want.url !== undefined) args.url = want.url;
      node = await chrome.bookmarks.create(args);
      current.splice(index,0,node);
    } else {
      node = current[pos];
      if (node.title !== want.title) {
        await unchanged(node);
        await chrome.bookmarks.update(node.id, { title: want.title });
      }
      if (pos !== index) {
        await chrome.bookmarks.move(node.id, { parentId, index });
        current.splice(index,0,...current.splice(pos,1));
      }
    }
    if (want.url === undefined) await syncFolder(node,want.children);
  }
  for (const old of current.slice(desired.length)) {
    await unchanged(old);
    if (old.url !== undefined) await chrome.bookmarks.remove(old.id);
    else await chrome.bookmarks.removeTree(old.id);
  }
}
async function applyCommand(cmd, instance) {
  const result = { id: cmd.id, instance, sent: [], digest: "" };
  if (cmd.instance !== instance) throw Error("wrong-instance");
  const cached = (await chrome.storage.local.get("receipt")).receipt;
  if (cached?.id === cmd.id) return cached;
  try {
    if (cmd.tree) {
      const before = await snapshot();
      if (before.digest !== cmd.target) {
        if (before.digest !== cmd.expected) throw Error("concurrent-edit");
        for (const key of ["bar","mobile","other"]) {
          if (JSON.stringify(before.tree[key]) === JSON.stringify(cmd.tree[key])) continue;
          if (!before.roots[key]) throw Error("missing-root");
          await syncFolder(before.roots[key],cmd.tree[key]);
        }
      }
      result.digest = (await snapshot()).digest;
      if (result.digest !== cmd.target) throw Error("verify");
    }
    if (cmd.items?.length) {
      const done = (await chrome.storage.local.get("visits")).visits || [];
      const seen = new Map(done.map(v => [v.key, v]));
      for (const item of cmd.items) {
        if (!seen.has(item.key)) {
          const url = new URL(item.url);
          if (!["http:", "https:"].includes(url.protocol)) throw Error("scheme");
          const time = Date.now();
          await chrome.history.addUrl({ url: item.url });
          const sent = { key:item.key, time };
          seen.set(item.key,sent);
          done.push(sent);
          if (done.length > 300) done.shift();
          await chrome.storage.local.set({ visits:done });
        }
        result.sent.push(seen.get(item.key));
      }
    }
  } catch (error) {
    result.failure = ["concurrent-edit","missing-root","scheme","verify"].includes(error.message) ? error.message : "chrome-api";
  }
  await chrome.storage.local.set({ receipt:result });
  return result;
}
let port = null, instance, timer, busy = false, cached, revision = 0;
let panelRequested = false, settingsOpened, status = null;
const accountPage = "chrome://settings/syncSetup/advanced";
function post(digest, receipt) {
  port.postMessage({ hello: { instance, digest, uiVersion: 1 }, receipt, showDashboard: panelRequested, settingsOpened });
  panelRequested = false;
  settingsOpened = undefined;
}
async function openAccount() {
  await chrome.tabs.create({ url: accountPage, active: true });
}
function badge(text, title) {
  chrome.action.setBadgeText({ text });
  chrome.action.setTitle({ title:"SafariBridge · "+title });
}
async function poll(receipt) {
  if (!port || busy) return;
  busy = true;
  try {
    if (!cached) {
      const r = revision;
      const { digest } = await snapshot();
      if (revision === r) cached = digest;
      post(digest,receipt);
    } else {
      post(cached,receipt);
    }
  } catch {
    busy = false;
    badge("!","请检查 Chrome 个人资料");
    timer = setTimeout(() => poll(receipt),3000);
  }
}
async function connect() {
  if (port) return;
  if (!instance) {
    instance = (await chrome.storage.local.get("instance")).instance || crypto.randomUUID();
    await chrome.storage.local.set({ instance });
  }
  if (port) return;
  clearTimeout(timer);
  const active = chrome.runtime.connectNative(HOST);
  port = active;
  active.onDisconnect.addListener(() => {
    void chrome.runtime.lastError;
    if (port !== active) return;
    port = null;
    status = null;
    panelRequested = false;
    busy = false;
    cached = undefined;
    clearTimeout(timer);
    badge("…","等待本机服务");
    timer = setTimeout(connect,8000);
  });
  active.onMessage.addListener(async reply => {
    if (port !== active) return;
    let receipt;
    try {
      status = reply.status && (reply.active || ["paused", "setup", "restored", "error"].includes(reply.status.phase))
        ? reply.status : null;
      badge(reply.active ? "" : "…", reply.active ? "已连接本机服务" : "等待应用就绪");
      if (typeof reply.settingsID === "string" && /^[a-f0-9-]{36}$/i.test(reply.settingsID)) {
        try {
          await openAccount();
          settingsOpened = reply.settingsID;
        } catch { badge("!", "请在 Chrome 中打开账号设置"); }
      }
      if (reply.command) {
        receipt = await applyCommand(reply.command,instance);
        cached = undefined;
      }
    } finally {
      if (port === active) {
        busy = false;
        timer = setTimeout(() => poll(receipt),receipt || settingsOpened || panelRequested ? 10 : 2000);
      }
    }
  });
  await poll();
}
if (typeof module !== "undefined") {
  module.exports = { snapshot, applyCommand, fingerprint, openAccount };
} else {
  for (const event of ["onCreated","onRemoved","onMoved","onChanged","onChildrenReordered","onImportEnded"]) {
    chrome.bookmarks[event]?.addListener(() => { cached = undefined; revision++; });
  }
  chrome.alarms.create("reconnect", { periodInMinutes:0.5 });
  chrome.alarms.onAlarm.addListener(connect);
  chrome.runtime.onStartup.addListener(connect);
  chrome.runtime.onInstalled.addListener(connect);
  chrome.runtime.onMessage.addListener((message, sender, respond) => {
    if (sender.id !== chrome.runtime.id || sender.url !== chrome.runtime.getURL("popup.html")) return;
    if (message === "dashboard" && port && status) {
      panelRequested = true;
      // Never interrupt a scheduled receipt, which also owns the next poll.
      respond({ok:true});
    } else if (message === "status") {
      if (!port) connect();
      respond(status);
    } else {
      respond({ok:false});
    }
  });
  connect();
}
