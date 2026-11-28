# Parra

Parra is a native macOS 11+ menu bar dictation app built with Swift, AppKit, and AVFoundation. It supports dictation through Claude Code or Codex using an existing account.

1. Install the Claude Code CLI or Codex CLI, then sign in to Claude Code with `claude auth login` or to Codex with `codex login` using ChatGPT.
2. Open `Parra.app`, choose the matching service under **Harness**, and place your cursor in a text field.
3. Hold **⌃⌥Space** until the waveform appears, speak, and release. Allow microphone access the first time and hold the shortcut again.
4. For automatic paste, choose **Enable Accessibility for Paste…** in Parra’s menu and add the current `Parra.app` under **System Settings → Privacy & Security → Accessibility**. If the first transcript was saved before you granted access, click it under **History** to copy it. The Harness menu shows which CLI to install when Parra cannot find it.

Click the waveform in the menu bar to choose ⌃⌥Space or F8, record a custom shortcut, copy any of the five most recent transcripts, switch the active harness, or quit. Parra restores the clipboard after pasting unless you copy something else in the meantime. If the target app or a detectable focused field changes during transcription, the result goes to History.

Parra keeps audio in memory during recording and sends it to the selected service on release. It stores the five text transcripts locally. Both services use undocumented dictation endpoints that can change. Claude Code requests English. Codex lets the service detect the language and uses the CLI's ChatGPT login from its auth file or direct macOS Keychain store. If your sign-in expires, renew it with the matching CLI.

On macOS 11 and 12, Accessibility is under **System Preferences → Security & Privacy → Privacy**. On newer versions it is under **System Settings → Privacy & Security**.

The app’s deployment target covers Big Sur 11, Monterey 12, Ventura 13, Sonoma 14, Sequoia 15, Tahoe 26, and Golden Gate 27. Dictation also requires a compatible CLI and login. The upstream requirements list [macOS 13+ for Claude Code](https://code.claude.com/docs/en/setup#system-requirements) and [macOS 12+ for the Codex CLI](https://github.com/openai/codex/blob/main/docs/install.md#system-requirements). A standard provider setup on Big Sur is therefore outside the documented requirements.

## Build

Run `./build.sh` with Apple's Command Line Tools. Use `./build.sh --run` to build and open the app. Set `PARRA_SIGN_IDENTITY` to a local signing identity if you want macOS permissions to survive rebuilds reliably.

If Parra looks enabled but still reports missing Accessibility access after a rebuild, quit Parra, remove the old Parra entry with **−**, add the current app with **+**, then reopen it from Finder. Ad hoc builds can acquire a new signing identity when the binary changes.

## Downloads and releases

`./package-dmg.sh` builds a universal app and packages it as `dist/Parra.dmg`. The release targets macOS 11 or later on Apple silicon and Intel. To build the app without the installer, run `./build.sh --universal`.

The workflow in `.github/workflows/release.yml` builds the DMG on pushes to `master`, publishes it to GitHub Releases under a commit-specific tag, then deploys the landing page and the same DMG to GitHub Pages. In the repository’s **Settings → Pages**, select **GitHub Actions** as the publishing source. If the first deployment ran before Pages was enabled, rerun it from the **Actions** tab.

GitHub builds use ad hoc signing until a Developer ID signing identity and notarization credentials are configured. Public downloads may trigger Gatekeeper. For a notarized local build, set `PARRA_SIGN_IDENTITY` to your Developer ID Application identity and `PARRA_NOTARY_PROFILE` to an existing `notarytool` Keychain profile, then run the packaging script.
