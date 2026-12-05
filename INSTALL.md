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
5. If any file names have symbols that can fail on Dropbox or break on Windows (like `:` `?` `*` or a space at the end), Beemr warns you before you start and, unless you turn it off, uploads them with the symbols swapped for `-`.
5. Click **Check and continue**. Beemr looks for files that are already in that Drive folder and asks whether to skip them.
6. Click **Start upload**. Each file gets a checksum check (**MD5 ✓**) once it lands, so you know it arrived intact.

While it runs you can close the window: the menu bar shows progress, and uploads keep going. Want to queue another card? Go to **New upload**, add it and click **Add to queue**. It starts when the current one finishes.

If the Mac sleeps, Wi-Fi drops or you quit, just upload the same folder to the same place again. Beemr continues from where it stopped.

## Downloading a folder from Drive

No more zip chunks from the Drive website.

1. Copy the Drive folder link you were sent (in Beemr, the uploader can click **Copy link for editors**).
2. Open Beemr and click **Download** in the sidebar. The link is filled in from your clipboard; if not, click **Paste**.
3. Click **Choose folder** and pick where it goes, for example your editing SSD.
4. Click **Check and continue**. Beemr shows what's in the folder and skips files you already have.
5. Untick Videos, Photos or Other files if you only need some of them, then click **Start download**.

You get real folders and files, exactly as they are in Drive. Big videos come down in several pieces at once, every file is checked against Drive's checksum, and if Wi-Fi drops or you quit, starting the same link again continues where it stopped. Google Docs, Sheets and Slides are saved as Word, Excel and PowerPoint files.

If a file says Google has limited downloads for today, it was downloaded a lot recently. Try it again tomorrow or ask whoever shared it to make a copy.

### From a Dropbox link

The same Download screen takes Dropbox links (`dropbox.com/scl/fo/…` for a folder, `…/scl/fi/…` for a file). Paste it, click **Sign in to Dropbox** the first time (your browser opens once to approve Beemr), choose where it goes and click **Check and continue**. Several files come down at once, each in one stream, and every file is checked against Dropbox's content hash. To send files *to* that folder instead, click **Upload to this Dropbox folder instead** under the link.

## Copying a camera card to your SSD

1. Plug in the card, or click **Copy a card** in the sidebar. Beemr opens the copy screen.
2. Choose **Whole card**, or **By folder** / **By day** to tick just the folders, days or clips you need.
   **Camera media only** is on by default: Beemr copies every video, photo and audio file wherever it is on the card (Sony CLIP and DCIM, AVCHD, Canon, RED .RDM folders and the rest), plus any file over 50 MB it doesn't recognise. It leaves out proxies, thumbnails, clip XMLs and the card's database files, and lists every one of them (click **files left out**). Files hidden on the card are never copied, but they're listed there too (marked hidden), so nothing is skipped unseen. Turn Camera media only off to copy the whole card.
3. The first time, choose where **videos** and **photos** go. Beemr remembers them. Turn on **Also copy to a backup drive** for a second copy.
4. Click **Copy**. Clips and photos go straight into your folders (no PRIVATE/M4ROOT or DCIM/100MSDCF folders). If videos and photos point at the same folder, Beemr makes a **Videos** and a **Photos** folder inside it so they never mix; the backup drive always gets both. A file with the same name is never overwritten: the card's copy is saved beside it.
5. Wait for the green **Safe to format** banner, then click **Eject card**. It only appears when the whole card is copied and every file verified (on the backup drive too, if that's on). A partial copy says **Copy successful** instead: don't format that card yet. Files that were already in the folder are counted separately (**Already there**), and you can see which ones.

Plug in a card you've already copied and Beemr tells you when, and how many of its files were verified then. Before you start, the **Space** lines show what each drive needs and has free.

How it makes sure nothing is missed:
- Every picked file goes on a list first, and at the end each one is either verified or failed. The counts always add up to the list.
- Each file is read back from the SSD and its checksum compared with the card. Only a match counts.
- If anything fails you get a red banner, a sound and a notification. **Retry failed files** copies only those. Don't format the card until it's green.
- Nothing on the card is ever changed or deleted, and a different file already on the SSD is never overwritten (the card's copy is saved beside it).
- Every file, its checksum and where it went is kept in **Copy history** inside Beemr (Cards screen), not on the SSD.

A copy of part of a card ends with **Copy successful**: every selected file is verified, but don't format the card until the whole card is copied.

Time left is honest: it counts the checking as well as the copying, and is based on the real average speed so far, so it settles down instead of jumping around. Uploads and downloads use the same steady estimate.

Copying is pipelined (the card is read while the last chunk is written to every drive at once), and each copy is read back from the drive itself, not from memory. A file that fails is retried once automatically before Beemr warns you.

Stopped, crashed or pulled the card? Plug it back in and press **Copy**: files copied before aren't copied twice. Each earlier copy is read again and compared with the card by checksum, and shows as **Already there** when it matches. If an earlier copy changed since, it's kept and the card's file is saved beside it. The same goes for a card you copied yesterday.

Each card gets one small **Media Hash List** (`Beemr <card>.mhl`) in each folder it copied to, updated each time you copy that card again, the standard format OffShoot, ShotPut and Silverstack read. To re-check a copy later without the card, go to **Copy a card › Verify a copy** and pick that folder. Every file is read and compared with its checksum.

**Copy history** on the Cards screen lists every copy and verify from the last 15 days. Click one to read its log: the plan, each file with its checksum, the result and the eject. **View log** after a copy opens the same thing.

No card reader prompt? Use **File › Copy a Card to SSD…** (⇧⌘O), or turn it back on in **Settings › Cards**.

## Starting an upload later

On the **Ready to upload** screen, click **Start later** and choose **Tonight at 1:00 AM**, **In 1 hour** or a time of your own. Keep the Mac plugged in with the lid open. To start it right away instead, right-click it in the sidebar and choose **Start now**.

The **How it works** page in the sidebar shows all of this as short step-by-step flows, and **Take the tour** (also in the Help menu) walks you through the real screens. The tour also shows once by itself the first time you open a new version.

## Tips for fast uploads and downloads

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

## Uploading to a client's Dropbox folder

Only needed for the odd client who shares a Dropbox folder. Open the account menu (top right) and click **Upload to a client's Dropbox folder…**, sign in to Dropbox once, paste the folder link and click **Find folder**. The folder has to be shared with your Dropbox email with **Can edit**. A file request link (`dropbox.com/request/…`) can't be used by apps. Setup details are in DROPBOX.md.

## Google's daily upload limit

Google lets each account upload about 750 GB a day. The **Ready to upload** screen shows how much Beemr has used in the last 24 hours and warns when an upload will go over. If Google says stop, Beemr pauses and carries on by itself when room frees up (the sidebar shows the time). Leave the Mac on.
