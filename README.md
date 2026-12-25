# Sherpa Mix

Listen to YouTube videos as audio, offline, on iPhone. YouTube only for now.

- `backend/` — the server (Python, FastAPI, SQLite). Runs on a home server.
- `chrome/` — the Chrome extension: add the current video to a folder, see the queue.
- `iphone/` — the iPhone app. Installed straight from Xcode, no App Store.

## User journey

1. On a YouTube video (Mac browser button, or iPhone Share), pick a folder: Tech, Product, Trading…
2. The server downloads the audio and puts it at the end of the to-do list, in that folder.
3. The iPhone app downloads it in the background, so it plays offline.
4. Each folder's to-do list is sorted by publish date, oldest first.
5. Finished items move to Listened, everywhere. Items can be moved back and forth by hand.
6. Changes on any device sync to the others.

## Decisions

- Server runs at home (home internet: YouTube blocks cloud servers more often).
- One download at a time, so other apps on the same box aren't slowed down.
- Marking videos as watched on YouTube: dropped, no clean way to do it.
- The phone can't pick up new videos while the app is closed, apart from when iOS wakes it
  (background refresh, iOS decides when). Waking it from the server needs push notifications,
  which need the paid Apple account. A Shortcuts automation was tried and dropped: opening
  the app is simpler.

## Claude on notes

- A note with "Claude: ..." gets a short answer in a thread under it. Every reply after that
  gets an answer too.
- If the note says "replace" and Claude is sure, the answer replaces the note. If not, it goes
  in the thread. The old text is kept on the server.
- Claude gets the transcript from 5 minutes before the note to 2 after, and can read the rest of
  the transcripts and the whole database (read-only), and search the web.
- It runs Claude Code on the server on a subscription, so there is no API bill. `GET /claude/usage`
  has the tokens and what they would have cost on the API.
- The token lasts a year. Make a new one with `claude setup-token`, put it in `.envrc`, deploy.

## Backup

- Every night at 03:45 (UTC) the server copies the database and all audio to the NAS at home.
- The database gets one copy per day, kept for 90 days. Audio deleted in the app stays on the NAS.
- Set up or update: `backup/install.sh`. Log on the server: `~/sherpa_mix_backup/backup.log`.
- The NAS side is set up by hand: a user `sherpa_mix_backup` that sees only the shared folder
  `sherpa_mix_backups`, with the server's `~/.ssh/sherpa_mix_nas_backup.pub` as its login key.
- Restore: stop the app, copy a `db/` file back as `/data/sherpa_mix.sqlite3` (delete the `-wal`
  and `-shm` files next to it), copy `audio/` and `library/` back into `/data`, all owned by the
  app's user, then start the app.

## Chrome extension (design)

One icon in the toolbar. Clicking it opens a small panel:

```
┌───────────────────────────────────────┐
│ SHERPA MIX                         ⚙  │
│ ▲▲▲▲ pine ridge ▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲▲  │
│ ADD TO                                │
│ [ALL] [PRODUCT] [TECH] [TRADING]      │
│ QUEUE                                 │
│ (40%) Rust in 100 seconds        TECH │
│ (!)   Some live stream [RETRY] TRADING│
│ (☁)   Market open recap       TRADING │
│ (✓)   How Git works              TECH │
└───────────────────────────────────────┘
```

- Same look as the iPhone app (v3): white and black, condensed title, spaced capitals.
- Top: folders, A to Z. Click one to add the video in the current tab. Greyed out when not on a video.
- Bottom: everything still on its way to the phone, then the last 5 that made it.
  Newest added first within each group.
- Marks: clock waiting → % downloading → cloud on the server → black check on the phone.
  ! failed, with retry.
- The phone tells the server when it has saved a file; that's what turns the cloud into the check.
- ⚙: folders (create, rename, delete with their videos) and the server address and password.

Install: `chrome://extensions` → Developer mode → Load unpacked → pick the `chrome/` folder.

## iPhone app

Design: v3 of the wireframe. Lists per folder, a player with 10-second skips,
swipe to mark listened or put back. Audio downloads by itself, also in the background,
and everything works offline; changes made offline reach the server later.

Install (free Apple account, the app has to be reinstalled every 7 days):

1. `cd iphone && xcodegen` (after changing `project.yml` or adding files).
2. Put your Apple team id in `iphone/Local.xcconfig` (copy the `.example`), open `iphone/SherpaMix.xcodeproj`.
3. Plug in the iPhone, pick it as the run target, press Run.
4. On the phone: Settings → General → VPN & Device Management → trust the developer.
5. In the app's Settings tab: the server address and the password.
