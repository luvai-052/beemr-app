# Setting up Google sign-in (one time, about 10 minutes)

Only the person who builds Beemr does this. Editors just open the app and click **Sign in with Google**.

## 1. Create a Google Cloud project

1. Go to <https://console.cloud.google.com/> and sign in with the Google account that will own the app (your personal Gmail is fine).
2. Click the project picker at the top, then **New project**. Name it `Beemr` and click **Create**. Make sure it's selected afterwards.

## 2. Turn on the Google Drive API

1. Open <https://console.cloud.google.com/apis/library/drive.googleapis.com>.
2. Click **Enable**.

## 3. Set up the consent screen

1. Open **Google Auth Platform** (<https://console.cloud.google.com/auth/overview>) and click **Get started**.
2. App name `Beemr`, support email your address. **Next**.
3. Audience: **External**. **Next**.
4. Contact email: your address. Agree to the policy, then **Create**.

## 4. Add the Drive permission

1. In Google Auth Platform, open **Data Access** and click **Add or remove scopes**.
2. Tick `.../auth/userinfo.email`, `.../auth/userinfo.profile`, `openid`, and in the filter search for `drive` and tick `https://www.googleapis.com/auth/drive`.
3. Click **Update**, then **Save**.

## 5. Create the desktop client

1. Open **Clients**, click **Create client**.
2. Application type **Desktop app**, name `Beemr Mac`. Click **Create**.
3. Copy the **Client ID** and **Client secret**.

## 6. Publish the app

1. Open **Branding**. Check that **App name** (`Beemr`), **User support email** and, at the bottom, **Developer contact information** are filled in, then click **Save**. Leave the logo empty: uploading one makes Google require verification. App home page, privacy policy and authorized domains can stay empty too. If **Publish app** is greyed out with "complete your configuration on the Branding page", one of these is missing.
2. Open **Audience** and click **Publish app**, then **Confirm**. Status should read **In production**.

   Leaving it in "Testing" makes everyone sign in again every 7 days. Published but unverified, each person sees a one-time "Google hasn't verified this app" screen, and up to 100 people can sign in in total. That's plenty for a team. Verification is only needed beyond that.

## 7. Put the values into Beemr

Create `Config/google-client.json` in the project:

```json
{
  "clientID": "paste the Client ID",
  "clientSecret": "paste the Client secret"
}
```

Then build with `./scripts/build-app.sh --zip` and send `build/Beemr.zip` to the team. The sign-in config is inside the app.

For a desktop app Google treats the client secret as not truly secret, but keep the repo private anyway.

## Signing in the first time

1. Click **Sign in with Google**. Your browser opens.
2. Pick the account. If you see **Google hasn't verified this app**, click **Advanced**, then **Go to Beemr (unsafe)**. It's your own app.
3. Allow access to Google Drive. The browser says you're signed in; switch back to Beemr.

## Google Workspace accounts

Workspace admins can block apps that aren't on their allow list. If a teammate's Workspace sign-in says the app is blocked, their admin can allow it in the Admin console: **Security › Access and data control › API controls › Manage third-party app access › Configure new app**, search for the Client ID, and set it to **Trusted**.

## Sending the app to editors

Builds are signed with a local "Beemr Local Signing" certificate (create it once with `scripts/make-signing-cert.sh`), not an Apple Developer ID, and they aren't notarized. So the first launch needs one extra step: teammates double-click **Beemr**, click **Done**, then go to **System Settings › Privacy & Security** and click **Open Anyway**. Right-click › Open no longer skips this on recent macOS. [INSTALL.md](INSTALL.md) walks through it step by step. Notarizing with an Apple Developer account ($99/year) removes this step.
