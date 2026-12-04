# Installing Beemr

Beemr uploads a whole folder of photos and footage to Google Drive many files at a time, so a 100 GB card offload takes about an hour instead of an evening. This guide takes about 5 minutes the first time. You only do it once.

## Before you start

- A Mac with **Apple Silicon** (M1 or newer) running **macOS 26 Tahoe** or newer. Check in the Apple menu > About This Mac.
- Your Google account (personal Gmail or a work Google Workspace account both work).
- The **Beemr.zip** link Luvai sent you.

## 1. Download and move Beemr to Applications

1. Open the link and download **Beemr.zip**.
2. Open your **Downloads** folder and double-click **Beemr.zip**. A **Beemr** app appears next to it.
3. Drag **Beemr** into your **Applications** folder.

## 2. Open it the first time

Beemr isn't sold through the App Store, so macOS asks you to confirm it once.

1. Open **Applications** and double-click **Beemr**.
2. macOS says it can't verify Beemr. Click **Done** (not Move to Trash).
3. Open **System Settings** > **Privacy & Security**.
4. Scroll down to the **Security** section. You'll see a line about Beemr being blocked. Click **Open Anyway**.
5. Enter your Mac password (or use Touch ID), then click **Open Anyway** again.

Beemr opens. From now on it opens normally, like any other app.

> Right-click > Open no longer skips this step on recent macOS. The Privacy & Security route above is the way.

## 3. Sign in with Google

1. Click **Sign in with Google**. Your browser opens.
2. Choose your Google account.
3. Google shows **"Google hasn't verified this app"**. This is expected: Beemr is a private tool for our team, not a public app. Click **Advanced**, then **Go to Beemr (unsafe)**.
4. On the next screen, **tick every box**, especially **"See, edit, create, and delete all of your Google Drive files"**. Beemr needs it to see your folders and upload into them. If you leave it unticked, uploads will fail.
5. Click **Continue**. The browser says "You're signed in". Close the tab and go back to Beemr.

Your sign-in is stored in your Mac's Keychain, so you won't do this again. If macOS ever asks whether Beemr can use your Keychain, type your Mac password and click **Always Allow**.

## 4. Your first upload

1. Plug in your SSD or card reader.
2. Drag the folder you want into Beemr (or click **Choose a folder to upload**). Subfolders come along.
3. Click **Choose where it goes in Drive** and pick a folder (My Drive or a shared drive).
4. Optional: turn on **Leave out camera proxy files** to skip GoPro, DJI, Sony and Canon proxies, thumbnails and XML sidecars.
5. Click **Check and continue**. Beemr looks for files that are already in that Drive folder and asks whether to skip them.
6. Click **Start upload**. Each file gets a checksum check (**MD5 ✓**) once it lands, so you know it arrived intact.

While it runs you can close the window: the menu bar shows progress, and uploads keep going. Want to queue another card? Go to **New upload**, add it and click **Add to queue**. It starts when the current one finishes.

If the Mac sleeps, Wi-Fi drops or you quit, just upload the same folder to the same place again. Beemr continues from where it stopped.

## Tips for fast uploads

- Plug in to power. Low Power Mode on battery slows uploads a lot.
- Use Wi-Fi close to the router, or Ethernet. On a phone hotspot Beemr automatically uses fewer connections.
- Google allows about **750 GB per account per day**. Beemr pauses with a clear message if you hit it.

## If something goes wrong

| What you see | What to do |
| --- | --- |
| "Beemr can't be opened" every time | Repeat step 2. Make sure Beemr is in Applications, not still in Downloads. |
| "Access blocked" or "This app is blocked" from Google | Your work Google Workspace blocks unverified apps. Ask your Workspace admin to allow Beemr, or sign in with a personal Gmail instead. |
| Uploads fail with a permission error | Sign out (account menu, top right) and sign in again, ticking the Drive box in step 3.4. |
| Can't see a shared drive | You need at least Contributor access to it in Drive. |

## Updating

When Luvai sends a new Beemr.zip, quit Beemr, repeat step 1 and choose **Replace**. You may need to repeat step 2 once.

## Removing Beemr

1. In Beemr, account menu (top right) > **Sign out**. This also revokes Beemr's access at Google.
2. Drag **Beemr** from Applications to the Trash.
3. Optional: delete the folder `~/Library/Application Support/Beemr` (upload history and stats).

You can also remove Beemr's access any time at [myaccount.google.com/permissions](https://myaccount.google.com/permissions).
