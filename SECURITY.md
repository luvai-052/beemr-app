# Security

Beemr runs entirely on your Mac and talks only to Google. There is no Beemr server, no analytics and no tracking.

## What protects your data

- **Sign-in:** Google's recommended desktop flow (authorization code with PKCE, a one-time random `state`, redirect to `127.0.0.1` only). Your Google password never touches Beemr.
- **Tokens:** stored in the macOS Keychain, readable only by Beemr. Never written to files, logs or the console.
- **Sign-out:** revokes Beemr's access at Google, deletes the tokens from the Keychain and deletes saved resume links.
- **Network:** HTTPS only, to `accounts.google.com`, `oauth2.googleapis.com`, `openidconnect.googleapis.com`, `www.googleapis.com` and your profile photo on `googleusercontent.com`. Upload connections and sign-in calls use no disk cache and no cookies.
- **Local files:** `~/Library/Application Support/Beemr` is private to your Mac user (upload history, stats, resume links).
- **Integrity:** every uploaded file is checked against the MD5 checksum Google reports.
- **No third-party code:** no packages or SDKs, only Apple frameworks.

## Risks that remain

- **Full Drive access.** Beemr asks for the `drive` scope so it can list your folders, find duplicates and upload anywhere. Anyone who could run code as you on your Mac could use that access. Keep your Mac locked and up to date.
- **Not notarized by Apple.** Builds are signed with a local certificate, not an Apple Developer ID, so macOS asks you to confirm the first launch. Only install Beemr from the link Luvai shares.
- **The Google client ID and secret ship inside the app.** For desktop apps Google treats these as public, not as a password, and they give no access to anyone's Drive on their own. They let someone show the same "Beemr" sign-in screen, which is why the app is limited to 100 users and shows Google's "unverified app" warning.
- **Resume links.** While an upload is unfinished, Google's resumable upload link is saved locally for up to a week. It can add data to that one file only, and it's deleted on sign-out.

## Reporting a problem

Contact Luvai directly rather than opening a public issue.
