# Beemr

A native macOS app for getting a shoot's photos and footage off an external SSD and into a Google Drive folder fast. Built for a creator and their editors.

- Pick a folder (drag it in or choose it), pick a Drive folder (My Drive or a shared drive), press **Check and continue**.
- Beemr finds files already in that Drive folder (same name and size, confirmed by MD5 checksum) and asks whether to skip them.
- It uploads several files at once, shows each parallel upload as a lane, and verifies every file's checksum after upload.
- Pause, quit, sleep, lose Wi‑Fi or unplug the SSD: uploading the same folder again continues from the last confirmed byte.
- **Download mode** for editors: paste a Drive or Dropbox folder link and get the whole folder as real files (no zip chunks). Several files at once, big Drive files split into 4 to 8 ranged pieces over separate connections, resume, skip files already there, a checksum check on every file, Google Docs saved as Office files.
- **Card copy**: plug in a camera card and copy its videos and photos to your SSD folders in one click, each copy MD5-checked against the card. Camera media only by default (the card's database files are left out and listed), with resume after a stop or a pulled card, automatic retry, a Media Hash List (.mhl) with every copy and Verify a copy to re-check it later, and a plain text log kept 15 days. Nothing on the card is deleted.
- **Start later**: schedule an upload, for example tonight at 1 AM.
- **How it works**: a short visual guide inside the app, updated every release (see [RELEASING.md](RELEASING.md)).

**Installing it? See [INSTALL.md](INSTALL.md)** for a 5-minute, step-by-step guide. How your data is protected: [SECURITY.md](SECURITY.md).

Requires macOS 26 (Tahoe) on Apple Silicon. Dropbox works both ways: download a shared Dropbox folder link, or upload into a folder a client shared with you (see DROPBOX.md).

## Build

```bash
cp Config/google-client.example.json Config/google-client.json   # then fill it in, see SETUP.md
./scripts/build-app.sh --open      # builds build/Beemr.app and launches it
./scripts/build-app.sh --zip       # also makes build/Beemr.zip to send to editors
```

Needs Xcode 26 (or its command line tools) for the macOS 26 SDK. `swift build` alone also works for quick compile checks.

## How it's fast

Research on rclone, Google Drive for desktop, Cyberduck/Mountain Duck, Transmit and Dropbox's own guidance comes down to a handful of techniques. Beemr uses all of them.

| Technique | What Beemr does |
| --- | --- |
| Parallel files | Starts at 4 uploads and adapts between 2 and 10 (see below). The Drive website effectively sends one at a time. |
| Separate connections | Each lane has its own `URLSession`, so parallel uploads travel over separate TCP connections. A single session would multiplex everything over one HTTP/2 connection, which caps throughput on long-distance or lossy links. |
| Resumable uploads, big chunks | Files over 5 MB use Drive's resumable protocol. Chunk size targets about 4 seconds per request (16 to 128 MB, a multiple of 256 KiB), so overhead is small and a retry only resends one chunk. |
| One-shot small files | Files up to 5 MB go up in a single multipart request, saving a round trip per photo. |
| Adaptive parallelism | Like TCP congestion control: add a lane while throughput rises, step back when it stops helping, halve on "slow down" errors. On a phone hotspot or Low Data Mode it caps at 4. |
| Lane mix | Long panel videos get at most half the lanes, so photos and short b-roll keep the other connections busy instead of waiting behind a 40 GB file. |
| Pacing | New files start at most ~3 per second, which is about what Drive allows for file creation before it throttles. |
| Retry with backoff | 429, 5xx and rate-limit 403 answers retry with exponential backoff and jitter (up to 64 s). Dropped connections wait for the network to return, then ask Drive how much it has and continue. |
| Resume across runs | Upload session URLs are saved to `~/Library/Application Support/Beemr/resume.json` (Drive keeps them about a week). |
| Integrity for free | The MD5 is computed from the same bytes being sent, then compared with the `md5Checksum` Drive reports, so verification needs no second read of the SSD. |
| Duplicate check without re-reading everything | Lists each destination folder once, matches by name and size, and only hashes those candidates. |
| Stays awake | Holds a "user initiated" activity so the Mac doesn't idle-sleep mid-run. |

Limits to know: Google allows about **750 GB of uploads per account per day**; Beemr pauses with a clear message if that's hit. Your upload bandwidth is the ceiling: at 300 Mbps, 150 GB takes a bit over an hour in ideal conditions.

## Layout

```
Sources/Beemr/
  App/        app entry and AppModel (source, destination, session)
  Auth/       Google OAuth (PKCE + loopback redirect), Keychain token storage
  Providers/  CloudProvider protocol and the Google Drive implementation
  Engine/     scanner, remote folder tree, duplicate check, upload scheduler,
              adaptive concurrency, resume store
  UI/         SwiftUI views (Liquid Glass on the floating controls)
Config/       google-client.json (not committed)
scripts/      build-app.sh
```

Made by Luvai D. More apps at [luvai.dev](https://luvai.dev). MIT licensed, see LICENSE.
