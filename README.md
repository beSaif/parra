# Parra

Parra is a lightweight macOS menu bar app. Hold a shortcut to record, then release to send the audio to your selected harness. Parra pastes the returned transcript into the active text field. It stays small by using native Swift and macOS frameworks for recording and paste. Speech-to-text runs remotely, so the app ships without a model.

## What you need

- **One signed-in harness.** Use either Claude Code with a compatible Claude subscription or the Codex CLI signed in with ChatGPT.
- **Internet and microphone access** for dictation, plus **Accessibility access** for automatic paste.

## Set up

Open `Parra.dmg` and double-click Parra. It copies itself into Applications, ejects the disk and opens from there.

Parra isn't notarized yet, so macOS may say **Apple could not verify “Parra.app” is free of malware**. To open it anyway:

1. Click **Done** on the alert.
2. Open **System Settings → Privacy & Security** and scroll down to **Security**.
3. Next to “Parra.app” was blocked, click **Open Anyway**, then confirm with your password.

Parra then installs and opens. You only need to do this once. The **Open Anyway** button shows for about an hour after macOS blocks the app, so if it's missing, double-click Parra in the disk image again first. On macOS 11 and 12, the button is under **System Preferences → Security & Privacy → General**.

The first time Parra opens, a setup guide walks you through microphone access, Accessibility for paste and your shortcut. It ends by checking that Claude Code or Codex is installed and signed in, and shows the command to run if neither is. Reopen it any time from **Set Up Parra…** in Parra's menu. The steps below are the same, done by hand.

1. Install the Claude Code CLI or Codex CLI, then sign in to Claude Code with `claude auth login` or to Codex with `codex login` using ChatGPT.
2. Open `Parra.app`, choose the matching service under **Harness**, and place your cursor in a text field.
3. Hold **⌃⌥Space** until the waveform appears, speak, and release. Allow microphone access the first time and hold the shortcut again.
4. For automatic paste, choose **Enable Accessibility for Paste…** in Parra’s menu and add the current `Parra.app` under **System Settings → Privacy & Security → Accessibility**. If the first transcript was saved before you granted access, click it under **History** to paste it. The Harness menu shows which CLI to install when Parra cannot find it.

Click the waveform in the menu bar to reuse any of the five most recent transcripts, switch the active harness, open **Settings…** (⌘,) or quit. Clicking a transcript under **History** pastes it where your cursor was and leaves it on the clipboard. Without Accessibility access, it only copies. Parra restores the clipboard after pasting unless you copy something else in the meantime. If the target app or a detectable focused field changes during transcription, the result goes to History.

The **Shortcut** section of **Settings** lists every shortcut you can use and selects the active one. Hold ⌃⌥Space, F8 or a shortcut you recorded while you speak, then let go to send. Choose **Caps Lock** to tap once to start and tap again to send. While Caps Lock is your shortcut, Parra switches the capitals lock back off after each tap, so the key no longer types capitals. If a very quick tap doesn't start or stop dictation, hold the key a moment longer. Caps Lock needs **Input Monitoring**: enable Parra under **System Settings → Privacy & Security → Input Monitoring**, reopen Parra if macOS asks, then choose Caps Lock again.

To add a shortcut, click **Record New Shortcut…** in Settings and press the keys. Use Control with a key, such as ⌃⌥D, or a function key. The recorder rejects keys that would type text and shortcuts that macOS or another app already uses. Press Return to save. Recorded shortcuts join the list, which holds up to five, and each has a **Remove** button.

Parra keeps audio in memory during recording and sends it to the selected service on release. It stores the five text transcripts locally. Both services use undocumented dictation endpoints that can change. Claude Code requests English. Codex lets the service detect the language and uses the CLI's ChatGPT login from its auth file or direct macOS Keychain store. If your sign-in expires, renew it with the matching CLI.

## Optional: faster dictation with your own OpenAI API key

Claude Code and Codex are free with your subscription, and Parra uses them by default. If you want transcripts sooner and don't mind paying per use, add an OpenAI API key from [platform.openai.com](https://platform.openai.com/api-keys): paste it into the **OpenAI API** row on the last page of the setup guide or in **Settings**, then click **Save**. **Harness → Add OpenAI API Key…** opens Settings. Parra keeps the key in your Keychain and uses it in place of Claude Code or Codex. While you hold the shortcut, Parra streams your voice to OpenAI's Realtime API (`gpt-live-transcribe`), so the transcript is ready moments after you let go. If the live connection fails, Parra uploads the recording to the file transcription endpoint (`gpt-transcribe`) instead. Usage is billed to your OpenAI account.

Pick Claude Code or Codex in Settings or under **Harness** to switch back without deleting the key, and **OpenAI API** to use it again. **Remove Key** in Settings deletes it. After an ad hoc rebuild or update, macOS may ask once whether Parra can read the key. Click **Always Allow**.

On macOS 11 and 12, Accessibility is under **System Preferences → Security & Privacy → Privacy**. On newer versions it is under **System Settings → Privacy & Security**.

The app’s deployment target covers Big Sur 11, Monterey 12, Ventura 13, Sonoma 14, Sequoia 15, Tahoe 26, and Golden Gate 27. Dictation also requires a compatible CLI and login. The upstream requirements list [macOS 13+ for Claude Code](https://code.claude.com/docs/en/setup#system-requirements) and [macOS 12+ for the Codex CLI](https://github.com/openai/codex/blob/main/docs/install.md#system-requirements). A standard provider setup on Big Sur is therefore outside the documented requirements.

## Build

Run `./build.sh` with Apple's Command Line Tools. Use `./build.sh --run` to build and open the app. Builds sign with the **Parra Self-Signed** certificate when it's in your keychain, so macOS keeps Parra's permissions across rebuilds and updates. Run `./make-signing-certificate.sh` once to create it; it also prints the commands that give the release workflow a copy. Set `PARRA_SIGN_IDENTITY` to sign with a different identity. Without either, builds are ad hoc signed.

If Parra looks enabled but still reports missing Accessibility access after a rebuild, quit Parra, remove the old Parra entry with **−**, add the current app with **+**, then reopen it from Finder. Ad hoc builds get a new signing identity whenever the binary changes.

## Downloads and releases

`./package-dmg.sh` builds a universal app and packages it as `dist/Parra.dmg`. It needs Python 3.10 or later and installs the pinned `dmgbuild` it uses to lay out the installer window into a temporary folder. Opening Parra from any read-only disk image installs it into `/Applications`; builds run from anywhere else start normally. The release targets macOS 11 or later on Apple silicon and Intel. To build the app without the installer, run `./build.sh --universal`.

The workflow in `.github/workflows/release.yml` builds the DMG on pushes to `master`, publishes it to GitHub Releases under a numbered, commit-specific tag, then deploys the landing page from `website/` to GitHub Pages. The page’s download button always points to the DMG on the latest release. In the repository’s **Settings → Pages**, select **GitHub Actions** as the publishing source. If the first deployment ran before Pages was enabled, rerun it from the **Actions** tab.

GitHub builds sign with the self-signed certificate from the `PARRA_SIGNING_CERTIFICATE` and `PARRA_SIGNING_CERTIFICATE_PASSWORD` secrets, and the workflow fails without them. They aren't notarized, so public downloads may trigger Gatekeeper; [Set up](#set-up) explains how to open them anyway. For a notarized local build, set `PARRA_SIGN_IDENTITY` to your Developer ID Application identity and `PARRA_NOTARY_PROFILE` to an existing `notarytool` Keychain profile, then run the packaging script.

GitHub release builds check for updates when Parra opens and every six hours while it runs. **Download Update…** appears in the menu when a newer release includes a DMG. Open the new DMG and double-click Parra. It quits the running copy, replaces it in Applications and reopens. Updates keep their permissions because every release is signed with the same certificate. If Parra loses Accessibility access anyway, the setup guide reopens.
