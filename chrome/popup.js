const $ = (id) => document.getElementById(id);

const svg = (body, width = 2.4) =>
  `<svg viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="${width}"
    stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${body}</svg>`;

// Round status marks, as on the phone.
const STAGES = {
  waiting: { label: "waiting", mark: svg('<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>') },
  downloading: { label: "downloading on the server" },
  raising: {
    label: "making louder",
    mark: svg('<path d="M11 5 6 9H2v6h4l5 4V5Z"/><path d="M15.5 8.5a5 5 0 0 1 0 7"/><path d="M19 5a10 10 0 0 1 0 14"/>', 2),
  },
  processing: {
    label: "finishing on the server",
    mark: svg('<path d="M12 3v3M12 18v3M3 12h3M18 12h3M5.6 5.6l2.1 2.1M16.3 16.3l2.1 2.1M5.6 18.4l2.1-2.1M16.3 7.7l2.1-2.1"/>', 2.4),
  },
  failed: { label: "failed", mark: "!" },
  on_server: { label: "on the server", mark: svg('<path d="M17.5 19H9a7 7 0 1 1 6.71-9h1.79a4.5 4.5 0 1 1 0 9Z"/>') },
  on_phone: { label: "on the phone", mark: svg('<path d="M20 6 9 17l-5-5"/>', 3.4) },
};

let settings = {};
let video = null; // { url, id, title } when the current tab is a YouTube video
let videoFolder = null; // the folder that video is in, if it was added
let videoItemId = null; // and its id, to delete it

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
  return res.status === 204 ? null : res.json();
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

// watch?v=ID, youtu.be/ID, /shorts/ID, /live/ID
function youTubeId(url) {
  const u = new URL(url);
  return u.searchParams.get("v") || u.pathname.split("/").filter(Boolean).pop();
}

async function readTab() {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  if (tab && isYouTubeVideo(tab.url)) {
    // "(3) Some talk - YouTube" -> "Some talk"
    video = {
      url: tab.url,
      id: youTubeId(tab.url),
      title: tab.title.replace(/^\(\d+\)\s*/, "").replace(/\s*-\s*YouTube$/, ""),
    };
  }
  $("video").hidden = !!video;
}

// ---- folders ----

async function loadFolders() {
  const folders = await api("/folders");
  const box = $("folders");
  box.replaceChildren();
  for (const f of folders) box.append(folderButton(f.name));
  if (!folders.length) box.innerHTML = '<div class="empty">No folders yet. Make one in ⚙.</div>';
  markFolder();
}

// The folder the video on screen is already in, filled in.
function markFolder() {
  for (const b of $("folders").querySelectorAll("button")) b.classList.toggle("filled", b.textContent === videoFolder);
}

function folderButton(name) {
  const b = document.createElement("button");
  b.className = "block";
  b.textContent = name;
  b.disabled = !video;
  b.onclick = () => (name === videoFolder ? removeVideo() : addTo(name));
  return b;
}

// Adds the video, or moves it here when it is already in another folder.
async function addTo(folder) {
  showError(null);
  try {
    const item = await api("/items", {
      method: "POST",
      body: JSON.stringify({ url: video.url, folder, title: video.title }),
    });
    if (item.folder !== folder) {
      await api(`/items/${item.id}/move`, { method: "POST", body: JSON.stringify({ folder }) });
    }
    await Promise.all([loadFolders(), loadQueue()]);
  } catch (err) {
    showError(err);
  }
}

// Clicking the folder the video is already in deletes it: server, phone, everywhere.
async function removeVideo() {
  showError(null);
  try {
    await api(`/items/${videoItemId}`, { method: "DELETE" });
    await Promise.all([loadFolders(), loadQueue()]);
  } catch (err) {
    showError(err);
  }
}

// ---- queue ----

async function loadQueue() {
  const { items, folder, item_id } = await api(video ? `/progress?url=${encodeURIComponent(video.url)}` : "/progress");
  videoFolder = folder;
  videoItemId = item_id;
  markFolder();

  const box = $("queue");
  box.replaceChildren();
  if (!items.length) {
    box.innerHTML = '<div class="empty">Nothing in the queue yet.</div>';
    return;
  }
  for (const item of items) box.append(queueRow(item));
}

// Grey ring that fills dark as the download goes, as on the phone, with a down arrow inside.
// Before the download starts it is the empty ring with dots inside.
function progressRing(pct) {
  const c = 2 * Math.PI * 11;
  const inside = pct == null
    ? [7.5, 12, 16.5].map((x) => `<circle cx="${x}" cy="12" r="1.3" fill="currentColor"/>`).join("")
    : '<path d="M12 7.5v8M8.5 12l3.5 3.5 3.5-3.5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>';
  return `<svg viewBox="0 0 24 24" width="24" height="24" aria-hidden="true">
    <circle cx="12" cy="12" r="11" fill="none" stroke="currentColor" stroke-opacity="0.15" stroke-width="2"/>
    <circle cx="12" cy="12" r="11" fill="none" stroke="currentColor" stroke-width="2"
      stroke-dasharray="${(c * (pct || 0)) / 100} ${c}" transform="rotate(-90 12 12)"/>
    ${inside}
  </svg>`;
}

function queueRow(item) {
  const row = document.createElement("div");
  row.className = item.stage === "on_phone" ? "row done" : "row";
  row.title = item.error || item.title || item.url;

  const stage = document.createElement("span");
  stage.className = `badge ${item.stage}`;
  stage.title = STAGES[item.stage].label;
  const busy = item.raising ? STAGES.raising : item.processing ? STAGES.processing : null;
  if (busy) {
    stage.title = busy.label;
    stage.innerHTML = busy.mark;
    if (busy === STAGES.processing) stage.classList.add("spin");
  } else if (item.stage === "downloading") {
    stage.classList.add("ring");
    stage.title = item.progress == null ? "starting the download" : `downloading on the server, ${item.progress}%`;
    stage.innerHTML = progressRing(item.progress);
  } else stage.innerHTML = STAGES[item.stage].mark;

  const name = document.createElement("span");
  name.className = "name";
  name.textContent = item.title || item.youtube_id;

  const folder = document.createElement("span");
  folder.className = "folder";
  folder.textContent = item.folder;

  const extra = document.createElement("span");
  extra.className = "extra";
  if (item.stage === "failed") {
    const retry = document.createElement("button");
    retry.textContent = "retry";
    retry.onclick = async () => {
      await api(`/items/${item.id}/retry`, { method: "POST" }).catch(showError);
      loadQueue().catch(showError);
    };
    extra.append(retry);
  }

  row.append(stage, name, extra, folder); // folder sits at the far right
  return row;
}

// ---- credit: give the good ones a view and a like on YouTube ----

const THUMB = (filled) => svg(
  '<path d="M7 10v12"/><path d="M15 5.88 14 10h5.83a2 2 0 0 1 1.92 2.56l-2.33 8A2 2 0 0 1 17.5 22H4a2 2 0 0 1-2-2v-8a2 2 0 0 1 2-2h2.76a2 2 0 0 0 1.79-1.11L12 2a3.13 3.13 0 0 1 3 3.88Z"'
    + (filled ? ' fill="currentColor"' : "") + "/>",
  2,
);
const THUMB_DOWN = (filled) => svg(
  '<path d="M17 14V2"/><path d="M9 18.12 10 14H4.17a2 2 0 0 1-1.92-2.56l2.33-8A2 2 0 0 1 6.5 2H20a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2h-2.76a2 2 0 0 0-1.79 1.11L12 22a3.13 3.13 0 0 1-3-3.88Z"'
    + (filled ? ' fill="currentColor"' : "") + "/>",
  2,
);

async function loadListened() {
  const items = await api("/items?list=listened"); // newest listen first
  const rated = (i) => !!(i.credited_at || i.skipped_at);
  fillList($("unrated-list"), items.filter((i) => !rated(i)), "All rated.");
  fillList($("rated-list"), items.filter(rated), "Nothing rated yet.");
}

function fillList(box, items, emptyText) {
  box.replaceChildren();
  if (!items.length) box.innerHTML = `<div class="empty">${emptyText}</div>`;
  for (const item of items) box.append(listenedRow(item));
}

$("playlist").onclick = (e) => {
  e.preventDefault();
  chrome.tabs.create({ url: e.currentTarget.href, active: false });
};

function listenedRow(item) {
  const row = document.createElement("div");
  row.className = item.credited_at ? "row decided credited" : item.skipped_at ? "row decided skipped" : "row";

  const name = document.createElement("a");
  name.className = "name";
  name.href = item.url;
  name.title = item.title || item.url;
  name.textContent = item.title || item.youtube_id;
  name.onclick = (e) => {
    e.preventDefault();
    chrome.tabs.create({ url: item.url, active: false });
  };

  const folder = document.createElement("span");
  folder.className = "folder";
  folder.textContent = item.folder;

  const mark = (cls, icon, title, on, action) => {
    const b = document.createElement("button");
    b.className = `mark ${cls}`;
    b.innerHTML = icon;
    b.title = title;
    b.onclick = async () => {
      showError(null);
      try {
        await api(`/items/${item.id}/${on ? "uncredited" : action}`, { method: "POST" });
        await loadListened();
      } catch (err) {
        showError(err);
      }
    };
    return b;
  };

  row.append(
    name,
    folder,
    mark("like", THUMB(!!item.credited_at), "Watched and liked on YouTube", !!item.credited_at, "credited"),
    mark("skip", THUMB_DOWN(!!item.skipped_at), "Didn't like it", !!item.skipped_at, "skipped"),
  );
  return row;
}

// ---- pods: the phone's list, each title opens the video on YouTube ----

let podFolder = null;
let podShowListened = false;
let podJumped = false; // the list opens at the video on screen, once

const PIN = (filled) => svg(
  '<path d="M12 17v5"/><path d="M9 10.76a2 2 0 0 1-1.11 1.79l-1.78.9A2 2 0 0 0 5 15.24V16a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1v-.76a2 2 0 0 0-1.11-1.79l-1.78-.9A2 2 0 0 1 15 10.76V7a1 1 0 0 1 1-1 2 2 0 0 0 0-4H8a2 2 0 0 0 0 4 1 1 0 0 1 1 1z"'
    + (filled ? ' fill="currentColor"' : "") + "/>",
  2,
);

function day(text) {
  if (!text) return null;
  const d = new Date(text.slice(0, 10));
  if (isNaN(d)) return null;
  const opts = { month: "short", day: "numeric" };
  if (d.getFullYear() !== new Date().getFullYear()) opts.year = "numeric";
  return d.toLocaleDateString("en-US", opts);
}

function length(seconds) {
  if (!seconds) return null;
  const m = Math.max(1, Math.round(seconds / 60));
  return m < 60 ? `${m} min` : `${Math.floor(m / 60)} h ${m % 60} min`;
}

// Pinned first, as on the phone.
const pinnedFirst = (items) => [...items.filter((i) => i.pinned_at), ...items.filter((i) => !i.pinned_at)];

async function loadPods() {
  const [folders, todo, listened] = await Promise.all([
    api("/folders"), api("/items?list=todo"), api("/items?list=listened"),
  ]);
  const names = folders.map((f) => f.name);
  const current = !podJumped && video && [...todo, ...listened].find((i) => i.youtube_id === video.id);
  if (current) {
    podFolder = current.folder;
    podShowListened = listened.includes(current);
  }
  if (!names.includes(podFolder)) podFolder = names[0] || null;

  const tabs = $("pod-folders");
  tabs.replaceChildren();
  for (const name of names) {
    const b = document.createElement("button");
    b.className = name === podFolder ? "pod-folder open" : "pod-folder";
    b.textContent = name;
    b.onclick = () => {
      podFolder = name;
      chrome.storage.local.set({ podFolder });
      loadPods().catch(showError);
    };
    tabs.append(b);
  }

  const inFolder = (items) => items.filter((i) => i.folder === podFolder);
  const todoRows = pinnedFirst(inFolder(todo).sort((a, b) =>
    (a.published_on || "9999").localeCompare(b.published_on || "9999") || a.id - b.id));
  const listenedRows = pinnedFirst(inFolder(listened)); // server sends newest listen first

  const box = $("pod-list");
  box.replaceChildren();
  if (!todoRows.length) box.innerHTML = '<div class="empty">Nothing to listen to.</div>';
  for (const item of todoRows) box.append(podRow(item, false));

  const toggle = $("pod-listened-toggle");
  toggle.hidden = !listenedRows.length;
  toggle.textContent = `Listened · ${listenedRows.length}`;
  toggle.classList.toggle("open", podShowListened);
  toggle.onclick = () => {
    podShowListened = !podShowListened;
    loadPods().catch(showError);
  };
  const lbox = $("pod-listened");
  lbox.hidden = !podShowListened || !listenedRows.length;
  lbox.replaceChildren(...listenedRows.map((item) => podRow(item, true)));

  if (current) $("pods").querySelector(".pod.current")?.scrollIntoView({ block: "center" });
  podJumped = true;
}

function podRow(item, listened) {
  const row = document.createElement("div");
  row.className = listened ? "pod done" : "pod";
  row.classList.toggle("current", item.youtube_id === video?.id);

  const link = document.createElement("a");
  link.className = "link";
  link.href = item.url;
  link.title = item.title || item.url;
  link.onclick = (e) => {
    e.preventDefault();
    chrome.tabs.create({ url: item.url });
  };

  const thumb = document.createElement("img");
  thumb.className = "thumb";
  thumb.src = `https://i.ytimg.com/vi/${item.youtube_id}/mqdefault.jpg`;
  thumb.alt = "";

  const text = document.createElement("span");
  text.className = "text";
  const name = document.createElement("span");
  name.className = "name";
  name.textContent = item.title || item.youtube_id;
  const meta = document.createElement("span");
  meta.className = "meta";
  meta.textContent = listened
    ? `Listened ${day(item.listened_at) || ""}`
    : [day(item.published_on), length(item.duration_seconds)].filter(Boolean).join(" · ");
  text.append(name, meta);

  const pin = document.createElement("button");
  pin.className = item.pinned_at ? "mark pin on" : "mark pin";
  pin.title = item.pinned_at ? "Unpin" : "Pin";
  pin.innerHTML = PIN(!!item.pinned_at);
  pin.onclick = async () => {
    showError(null);
    try {
      await api(`/items/${item.id}/${item.pinned_at ? "unpin" : "pin"}`, { method: "POST" });
      await loadPods();
    } catch (err) {
      showError(err);
    }
  };

  const del = document.createElement("button");
  del.className = "mark trash";
  del.title = "Delete";
  del.innerHTML = TRASH_ICON;
  del.onclick = async () => {
    if (!(await confirmDialog(`Delete "${item.title || item.youtube_id}"? This can't be undone.`))) return;
    showError(null);
    try {
      await api(`/items/${item.id}`, { method: "DELETE" });
      await loadPods();
    } catch (err) {
      showError(err);
    }
  };

  link.append(thumb, text);
  row.append(link, pin, del);
  return row;
}

// ---- tabs ----

let tab = "main";

function showTab(name) {
  tab = name;
  chrome.storage.local.set({ tab });
  for (const b of $("tabs").children) b.classList.toggle("open", b.dataset.tab === tab);
  $("main").hidden = tab !== "main";
  $("listened").hidden = tab !== "listened";
  $("pods").hidden = tab !== "pods";
  if (tab === "listened") loadListened().catch(showError);
  if (tab === "pods") loadPods().catch(showError);
}

for (const b of $("tabs").children) b.onclick = () => showTab(b.dataset.tab);

// ---- settings ----

function showSettings(show) {
  $("settings-view").hidden = !show;
  $("tabs").hidden = show;
  if (show) $("main").hidden = $("listened").hidden = $("pods").hidden = true;
  else showTab(tab);
  $("server").value = settings.server || "";
  $("token").value = settings.token || "";
  const connected = settings.server && settings.token;
  $("folder-admin").hidden = !connected;
  if (show && connected) loadFolderAdmin().catch(showError);
}

$("gear").onclick = () => {
  const opening = $("settings-view").hidden;
  showSettings(opening);
  if (!opening) start(); // back to the main view, with any folder changes
};

// ---- folder admin: create, rename, delete ----

async function loadFolderAdmin() {
  renderFolderAdmin(await api("/folders"));
}

function renderFolderAdmin(folders) {
  const box = $("folder-list");
  box.replaceChildren();
  if (!folders.length) {
    box.innerHTML = '<div class="empty">No folders yet.</div>';
    return;
  }
  for (const f of folders) box.append(folderAdminRow(f));
}

async function folderChange(path, options) {
  showError(null);
  try {
    renderFolderAdmin(await api(path, options));
  } catch (err) {
    showError(err);
    loadFolderAdmin().catch(showError); // put the list back as the server has it
  }
}

$("create-folder").onsubmit = async (e) => {
  e.preventDefault();
  const name = $("create-folder-name").value.trim();
  if (!name) return;
  await folderChange("/folders", { method: "POST", body: JSON.stringify({ name }) });
  if ($("error").hidden) $("create-folder-name").value = "";
};

// In-panel yes/no dialog. Resolves true on Delete, false on Cancel.
function confirmDialog(text) {
  $("confirm-text").textContent = text;
  $("confirm").hidden = false;
  return new Promise((resolve) => {
    const close = (answer) => {
      $("confirm").hidden = true;
      resolve(answer);
    };
    $("confirm-yes").onclick = () => close(true);
    $("confirm-no").onclick = () => close(false);
  });
}

// Outline trash can (Lucide "trash-2"), drawn in the text colour.
const TRASH_ICON = `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor"
  stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
  <path d="M3 6h18"/><path d="M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6"/>
  <path d="M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2"/><path d="M10 11v6"/><path d="M14 11v6"/></svg>`;


function folderAdminRow(folder) {
  const row = document.createElement("div");
  row.className = "row folder-row";
  row.dataset.id = folder.id;

  const name = document.createElement("input");
  name.className = "folder-name";
  name.value = folder.name;
  name.onkeydown = (e) => {
    if (e.key === "Enter") name.blur();
    if (e.key === "Escape") (name.value = folder.name), name.blur();
  };
  name.onchange = () => {
    const value = name.value.trim();
    if (!value || value === folder.name) return (name.value = folder.name);
    folderChange(`/folders/${folder.id}/rename`, { method: "POST", body: JSON.stringify({ name: value }) });
  };

  const count = document.createElement("span");
  count.className = "count";
  count.textContent = folder.item_count;
  count.title = `${folder.item_count} videos (${folder.todo_count} to listen)`;

  const del = document.createElement("button");
  del.className = "delete";
  del.innerHTML = TRASH_ICON;
  del.title = `Delete ${folder.name}`;
  del.onclick = async () => {
    const n = folder.item_count;
    if (n && !(await confirmDialog(`Delete "${folder.name}" and its ${n} ${n === 1 ? "video" : "videos"}? This can't be undone.`))) return;
    folderChange(`/folders/${folder.id}`, { method: "DELETE" });
  };

  row.append(name, count, del);
  return row;
}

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
  settings = await chrome.storage.local.get(["server", "token", "tab", "podFolder"]);
  tab = settings.tab || "main";
  podFolder = settings.podFolder || null;
  await readTab();
  if (!settings.server || !settings.token) return showSettings(true);
  showTab(tab);
  start();
})();
