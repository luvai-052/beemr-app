# Uploading to a client's Dropbox folder

Beemr can upload to a Dropbox folder that someone shared with you. It's tucked away on purpose: open the account menu (top right) and click **Upload to a client's Dropbox folder…**

## What link works

- **A shared folder** (`dropbox.com/scl/fo/…`), shared with *your Dropbox email* with **Can edit**. Paste its link, and Beemr finds the folder (adding it to your Dropbox if you haven't yet) and uploads several files at a time, with resume and duplicate skipping like Drive.
- **A file request** (`dropbox.com/request/…`) does **not** work. Dropbox doesn't let apps upload through those. Ask the client to share a folder with you instead.

To **download** a Dropbox folder or file to your SSD, paste its link on the **Download** screen instead. It works for links shared with you and for "anyone with the link" links, and checks every file against Dropbox's content hash.

Each file is checked after upload: Beemr computes Dropbox's content hash from the bytes it sent and compares it with what Dropbox stored. A file with the same name but different contents is never replaced; Dropbox keeps both ("name (1).mp4").

## One-time setup (whoever builds Beemr)

1. Go to the [Dropbox App Console](https://www.dropbox.com/developers/apps) and click **Create app**.
2. Choose **Scoped access** and **Full Dropbox** (an "App folder" app can't see shared folders). Name it, for example "Beemr Uploader".
3. On **Permissions**, tick `account_info.read`, `files.metadata.read`, `files.metadata.write`, `files.content.read`, `files.content.write`, `sharing.read` and `sharing.write`, then **Submit**.
4. On **Settings**, under **OAuth 2 › Redirect URIs**, add exactly `http://127.0.0.1:53682` and click **Add**.
5. Copy the **App key** (not the secret; Beemr doesn't need it) into `Config/dropbox-client.json`:
   ```json
   { "appKey": "your app key" }
   ```
   This file is gitignored. `scripts/build-app.sh` bundles it into the app.
6. Rebuild. In Beemr, **Settings › Dropbox › Sign in to Dropbox**.

A new Dropbox app starts in development mode, which allows up to 50 people to sign in. That's plenty for a team; apply for production in the App Console only if you need more.
