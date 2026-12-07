# Sherpa Mix

## Settings files

- `.envrc` holds the real values (token, server addresses). Git-ignored, never commit it.
- `.envrc.example` is the committed copy of `.envrc`: identical line for line (same variables,
  order and comments), with every value left empty. Real values, secret or private, never go in
  it; hints belong in the comments. After any `.envrc` change, regenerate it:
  `sed -E 's/^(export [A-Z_]+=).*/\1/' .envrc > .envrc.example`

## Deploy

- Server: `kamal deploy` from the repo root. It reads the `.envrc` values, which sherpa loads only
  in an interactive shell, so from a tool call run `zsh -ic 'kamal deploy'`.

## iPhone app

- `iphone/SherpaMix.xcodeproj` is generated. After editing `iphone/project.yml` or adding or
  removing Swift files, run `xcodegen` in `iphone/`.
- The signing team comes from the git-ignored `iphone/Local.xcconfig` (`DEVELOPMENT_TEAM`).
  Without it, regenerating drops the team and builds for the phone fail. Keep
  `Local.xcconfig.example` matching it line for line, values empty, like `.envrc.example`.
- The bundled fonts have odd internal names; use these in `Font.custom`:
  `BigShouldersDisplayThin-ExtraBold`, `MontserratThin-Medium`, `MontserratThin-SemiBold`,
  `MontserratThin-Bold`. The same `.ttf` files are copied in `chrome/fonts/`.
- Build check: `xcodebuild -project iphone/SherpaMix.xcodeproj -scheme SherpaMix
  -destination 'generic/platform=iOS' -quiet build`.
- Installing on Peter's phone: always re-sign first, so the app gets a fresh 7 days (free Apple
  account). Delete the cached profiles in `~/Library/Developer/Xcode/UserData/Provisioning Profiles`,
  build with `-allowProvisioningUpdates`, then `xcrun devicectl device install app`.
- Trying it in the simulator (iPhone SE device named `SherpaSE`):
  - Local server: `SHERPA_MIX_DATA_DIR=<temp dir> SHERPA_MIX_TOKEN=t uvicorn app.main:app --port 8765`
    from `backend/`.
  - Seed items as `ready` with a short tone as audio
    (`ffmpeg -f lavfi -i sine=duration=30 -c:a aac <dir>/audio/<youtube_id>.m4a`).
    `queued` items make the server download from YouTube for real.
  - Point the app at it: `xcrun simctl spawn SherpaSE defaults write io.sherpalabs.mix server
    http://localhost:8765` and the same for `token` `t`.
  - Launch argument `-demo player` (debug builds) opens the first downloaded video in the player.
