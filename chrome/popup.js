const $ = (id) => document.getElementById(id);

const STAGES = {
  waiting: { icon: "⏳", label: "waiting" },
  downloading: { icon: "↓", label: "downloading" },
  failed: { icon: "✗", label: "failed" },
  on_server: { icon: "☁️", label: "on server" },
  on_phone: { icon: "📱", label: "on phone" },
};

let settings = {};
let video = null; // { url, title } when the current tab is a YouTube video

// ---- server ----

async function api(path, options = {}) {
  const res = await fetch(serverUrl() + path, {
    ...options,
    headers: {
      Authorization: `Bearer ${settings.token}`,
      "Content-Type": "application/json",
      ...options.headers,
    },
  });
  if (res.status === 401) throw new Error("Wrong password. Check settings (⚙).");
  if (!res.ok) throw new Error((await res.json().catch(() => ({}))).detail || `Server error ${res.status}`);
  return res.json();
}

// "mix.example.com/" -> "https://mix.example.com"
function serverUrl() {
  const url = settings.server.trim().replace(/\/+$/, "");
  return /^https?:\/\//.test(url) ? url : `https://${url}`;
}

function showError(err) {
  $("error").hidden = !err;
  if (!err) return;
  $("error").textContent = err.message.startsWith("Failed to fetch")
    ? `Can't reach the server at ${serverUrl()}. Check the address (⚙).`
    : err.message;
}

// ---- current tab ----

function isYouTubeVideo(url) {
  try {
    const u = new URL(url);
    const host = u.hostname;
    if (host === "youtu.be") return true;
    if (!host.endsWith("youtube.com")) return false;
    return (u.pathname === "/watch" && u.searchParams.has("v")) || /^\/(shorts|live)\//.test(u.pathname);
  } catch {
    return false;
  }
}

async function readTab() {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  if (tab && isYouTubeVideo(tab.url)) {
    // "(3) Some talk - YouTube" -> "Some talk"
    video = { url: tab.url, title: tab.title.replace(/^\(\d+\)\s*/, "").replace(/\s*-\s*YouTube$/, "") };
  }
  $("video").hidden = !!video;
}

// ---- folders ----

async function loadFolders() {
  const folders = await api("/folders");
  const box = $("folders");
  box.replaceChildren();
  for (const f of folders) box.append(folderButton(f.name));
  const add = document.createElement("button");
  add.className = "chip ghost";
  add.textContent = "+ New";
  add.disabled = !video;
  add.onclick = () => {
    $("new-folder").hidden = false;
    $("new-folder-name").focus();
  };
  box.append(add);
}

function folderButton(name) {
  const b = document.createElement("button");
  b.className = "chip";
  b.textContent = name;
  b.disabled = !video;
  b.onclick = () => addTo(name);
  return b;
}

async function addTo(folder) {
  showError(null);
  try {
    const item = await api("/items", {
      method: "POST",
      body: JSON.stringify({ url: video.url, folder, title: video.title }),
    });
    $("added").textContent =
      item.folder === folder ? `✓ Added to ${folder}` : `Already in ${item.folder}`;
    $("new-folder").hidden = true;
    $("new-folder-name").value = "";
    await Promise.all([loadFolders(), loadQueue()]);
  } catch (err) {
    showError(err);
  }
}

$("new-folder").onsubmit = (e) => {
  e.preventDefault();
  const name = $("new-folder-name").value.trim();
  if (name) addTo(name);
};

// ---- queue ----

async function loadQueue() {
  const { counts, items } = await api("/progress");

  const parts = ["on_phone", "on_server", "downloading", "waiting", "failed"]
    .filter((s) => counts[s])
    .map((s) => `${counts[s]} ${STAGES[s].label}`);
  $("counts").textContent = parts.length ? parts.join(" · ") : "";

  const box = $("queue");
  box.replaceChildren();
  if (!items.length) {
    box.innerHTML = '<div class="empty">Nothing in the queue yet.</div>';
    return;
  }
  for (const item of items) box.append(queueRow(item));
}

function queueRow(item) {
  const row = document.createElement("div");
  row.className = item.stage === "on_phone" ? "row done" : "row";
  row.title = item.error || item.title || item.url;

  const stage = document.createElement("span");
  stage.className = "stage";
  stage.textContent = STAGES[item.stage].icon;

  const name = document.createElement("span");
  name.className = "name";
  name.textContent = item.title || item.youtube_id;

  const folder = document.createElement("span");
  folder.className = "folder";
  folder.textContent = item.folder;

  const extra = document.createElement("span");
  extra.className = "extra";
  if (item.stage === "downloading" && item.progress != null) extra.textContent = `${item.progress}%`;
  if (item.stage === "failed") {
    const retry = document.createElement("button");
    retry.textContent = "retry";
    retry.onclick = async () => {
      await api(`/items/${item.id}/retry`, { method: "POST" }).catch(showError);
      loadQueue().catch(showError);
    };
    extra.append(retry);
  }

  row.append(stage, name, folder, extra);
  return row;
}

// ---- settings ----

function showSettings(show) {
  $("settings").hidden = !show;
  $("main").hidden = show;
  $("server").value = settings.server || "";
  $("token").value = settings.token || "";
}

$("gear").onclick = () => showSettings($("settings").hidden);

$("settings").onsubmit = async (e) => {
  e.preventDefault();
  settings = { server: $("server").value.trim(), token: $("token").value.trim() };
  await chrome.storage.local.set(settings);
  showSettings(false);
  start();
};

// ---- start ----

let timer;

async function start() {
  clearInterval(timer);
  showError(null);
  try {
    await Promise.all([loadFolders(), loadQueue()]);
    timer = setInterval(() => loadQueue().catch(showError), 2000);
  } catch (err) {
    showError(err);
  }
}

(async () => {
  settings = await chrome.storage.local.get(["server", "token"]);
  await readTab();
  if (!settings.server || !settings.token) return showSettings(true);
  start();
})();
