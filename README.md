# Sherpa Mix

Listen to YouTube videos as audio, offline, on iPhone. YouTube only for now.

- `backend/` — the server (Python, FastAPI, SQLite). Runs on a home server.
- `chrome/` — the Chrome extension: add the current video to a folder, see the queue.
- `iphone/` — the iPhone app. Installed straight from Xcode, no App Store.

## User journey

1. On a YouTube video (Mac browser button, or iPhone Share), pick a folder: Tech, Product, Trading…
2. The server downloads the audio and puts it at the end of the to-do list, in that folder.
3. The iPhone app downloads it in the background, so it plays offline.
4. The to-do list is one ordered list; drag to reorder. Each item shows its folder and publish date.
5. Finished items move to Listened, everywhere. Items can be moved back and forth by hand.
6. Changes on any device sync to the others.

## Decisions

- Server runs at home (home internet: YouTube blocks cloud servers more often).
- One download at a time, so other apps on the same box aren't slowed down.
- Marking videos as watched on YouTube: dropped, no clean way to do it.

## Chrome extension (design)

One icon in the toolbar. Clicking it opens a small panel:

```
┌─ Sherpa Mix ─────────────────────── ⚙ ┐
│ Add this video to:                    │
│ [Tech] [Product] [Trading] [+ new]    │
├───────────────────────────────────────┤
│ 2 on phone · 1 on server · 1 waiting  │
│                                       │
│ 📱 How Git works            Tech      │
│ 📱 Pricing talk             Product   │
│ ☁️ Market open recap        Trading   │
│ ↓  Rust in 100 seconds      Tech  40% │
│ ✗  Some live stream    Trading  retry │
└───────────────────────────────────────┘
```

- Top: folders. Click one to add the video in the current tab. Greyed out when not on a video.
- Bottom: progress of the to-do list, so you know it's all on the phone before leaving.
- Steps: waiting → downloading (%) → ☁️ on the server (halfway) → 📱 on the phone (done).
  ✗ failed, with retry.
- The phone tells the server when it has saved a file; that's what turns ☁️ into 📱.
- ⚙: server address and password, entered once.

Install: `chrome://extensions` → Developer mode → Load unpacked → pick the `chrome/` folder.
