<p align="center">
  <img src="Assets/JetDive.png" width="104" alt="">
</p>

<h1 align="center">JetDive</h1>

<p align="center">
  <strong>Voice and text control for your Mac</strong><br>
  macOS 14+ · Swift · MIT
</p>

<p align="center">
  <a href="https://github.com/Jenesh11/JetDive/actions/workflows/checks.yml"><img src="https://github.com/Jenesh11/JetDive/actions/workflows/checks.yml/badge.svg?branch=main" alt="macOS checks"></a>
</p>

<p align="center">
  <a href="#build-and-launch">Get started</a> ·
  <a href="#permissions-and-data">Privacy</a> ·
  <a href="CONTRIBUTING.md">Contribute</a> ·
  <a href="SECURITY.md">Security</a>
</p>

JetDive is a macOS assistant for controlling your desktop by voice or text. Ask it to open an app, point to a button, search the web or prepare a video for editing. The floating prompt stays available when you switch windows.

Common commands run locally. You can connect a model for conversation and tasks that need a plan.

![JetDive companion with the command field, provider picker and local shortcuts](docs/assistant.png)

## Build and launch

Use a Mac running macOS 14 or later with Xcode and its command line tools. The build has been tested on Apple silicon with Swift 6.4. Start in the folder where you want to keep the source.

```sh
git clone https://github.com/Jenesh11/JetDive.git
cd JetDive
Scripts/build.sh
open build/JetDive.app
```

The script compiles the app and its Swift helper for the current Mac, creates the icon and verifies the local code signature. You can use the desktop controls without a provider account or video packages.

## Your first task

Click **Ask JetDive**, type `Open Downloads` and press Return. For a second example, try `Open Calculator then open TextEdit`. Use the jet menu to see the full response, review Activity or change Settings. Closing the main window leaves the widget running. Quit from the menu bar.

| Try saying or typing | What to expect |
| --- | --- |
| Open YouTube | Opens the site in your default browser |
| Search for northern lights in it | Searches the last supported site JetDive opened |
| Point to the Save button | Highlights a visible control in the target app |
| Scroll down | Scrolls the target window |
| Type: Meeting notes | Asks you to review the text and destination |
| Draft a message to Alex saying Meet at six | Creates a local draft |
| Trim last video from 2 to 9 seconds | Exports the selected range as a new MP4 |

Use **Pause** to take over, **Resume** to check the current window again and **Stop** to end the task. Press **Esc** to stop a task, listening or a transfer. Stopping leaves actions already completed in place. Check the destination before retrying a message or an edit.

### Voice

Press **Option + Shift + Space** to start dictation. Speak in English, review the transcript, then press Return. Say **stop listening** or click the microphone to finish. JetDive uses on-device speech recognition and needs a local speech pack.

On a fresh install, **Run after a pause**, **Continuous listening** and **Always allow** are off. Existing preferences carry over when you rebuild. You can opt in under **Settings → Voice & actions**. Nearby speech or playback can trigger commands when automatic submission is enabled. Review pending actions on screen. Spoken replies cannot approve them.

## Permissions and data

Grant permissions in **System Settings → Privacy & Security** as you need them. A local rebuild can require a fresh grant.

| Permission | Used for |
| --- | --- |
| Microphone and Speech Recognition | Dictating commands |
| Accessibility | Finding controls, reading a requested tab address and interacting with windows |
| Screen & System Audio Recording | Reading text from a selected window using local OCR |
| Automation for Messages | Sending a message after you review the exact recipient and text |
| Files & Folders | Reading a selected movie or saving an export |

**Share controls** can send app names, visible labels and recognized text to the selected provider. Keep it off around sensitive content. Window images stay on the Mac. Searches and downloads contact the relevant websites. A converter receives the video link only when you choose to open it.

Activity keeps up to 250 recent entries in memory. Exported JSON may contain private requests and replies. Clear Activity or quit to discard the in-memory list. Provider tools may retain their own history.

## Connect a model

Open **Providers**, install the command line tool for your account and select **Sign in**. Complete sign-in in Terminal or your browser, refresh the list and select **Use**. Leave the model field blank for the provider default.

| Provider | Sign-in command |
| --- | --- |
| ChatGPT | `codex login` |
| Claude Code | `claude auth login` |
| Antigravity | `agy login` |
| Cursor | `cursor-agent login` or `agent login` |
| OpenCode | `opencode auth login` |
| Grok | `grok login` |
| Kiro | `kiro-cli login` |
| Pi | Run `pi` and enter `/login` |

Install your CLI in a standard application or package manager location. JetDive uses a restricted search path and environment. Sign in through the CLI itself. Switching providers clears pending sharing choices and prior conversation context.

JetDive checks login status for ChatGPT, Claude Code and Antigravity. **Installed** confirms that the executable was found. Model access, quotas, configuration and extensions depend on your CLI. If Antigravity requires verification, finish it in the vendor tool and retry.

A model receives your request and relevant task context, which can include a previous exchange. The helper accepts one structured action at a time. The Mac app checks the target and handles approvals. A plan pauses after 24 turns. Check Activity when an action was dispatched but the result could not be verified.

## Video and editing

### Enable downloads

Install Python 3.10 or later with pip and Node.js 22 or later. Use a standard Homebrew location, `/usr/local/bin` or `~/.local/bin` so the app can find them. Then run the optional setup once per user.

```sh
Scripts/setup-video.sh
```

Setup downloads the Python packages pinned in [the requirements file](Scripts/requirements.txt), checks their hashes and installs them under `~/Library/Application Support/JetDive/`. The video worker loads those packages in an isolated Python process. Removing the versioned video folder disables downloads without affecting desktop commands.

Paste a single public HTTPS link in **Video downloads** or say **Download this video as MP4** with the browser in front. Only save media you have permission to use. Live, protected or sign-in-only content may be unavailable. JetDive checks the tracks and duration, combines compatible streams and saves a new file under `~/Downloads/JetDive`. It adds a suffix if the name is taken.

**Download a waterfall video from YouTube** searches a limited sample of public Creative Commons results. Topic downloads produce a silent H.264 MP4 and a matching text file with the source, creator and license. Keep them together and verify the rights before reuse.

### Edit in DaVinci Resolve

Open a duplicate timeline and try **In Resolve, add marker**. The editing panel uses English menus and default Mac shortcuts. Check the active selection, playhead and track locks before editing.

**Clip last video in Resolve** chooses up to six highlights and writes an editable FCPXML timeline. For specific cuts, use `Clip last video in Resolve: 1-4, 8-12`. Keep the original media in place. Automatic import and Quick Export are experimental. If an unexpected dialog interrupts the import, inspect the project and use **File → Import → Timeline** to load the saved file. Cancel active renders inside Resolve.

### Make vertical clips

For a landscape topic download at least one minute long, pass the file, a series label and three titles. A vertical bar separates each title’s two lines.

```sh
Scripts/shorts.sh "$HOME/Downloads/JetDive/Waterfall - Example.mp4" \
  "Field notes" "Above|the falls" "Into|the mist" "Along|the river"
```

Replace the example path with your own. The command creates three silent 15-second vertical videos, a cut list and source details beside the original. Review the crop and titles before sharing.

## Development

The desktop interface, voice input, permissions and action runner live in [Mac](Mac). The [Swift helper](Agent) handles CLI discovery, sessions and action validation. The [video worker](Assets/Video/save.py) runs in a private temporary directory. The build copies only the worker script, icon, license and two executables into the app alongside its metadata and signature.

Run the following after building. The macOS suite needs video setup. The speech fixture needs an installed English voice and local recognition assets.

```sh
python3 Tests/providers.py build/JetDive.app/Contents/MacOS/jetdive-agent
Scripts/setup-video.sh
Scripts/test-mac.sh build/ui-checks
Scripts/test-continuous.sh build/ui-checks
codesign --verify --deep --strict --verbose=2 build/JetDive.app
```

The provider fixtures simulate all eight tools without using accounts. The native checks exercise window rendering, routing, approval prompts, OCR, cancellation, video processing and timeline generation. See [interactive checks](Tests/LiveChecks.md) for hardware, live accounts and editing workflows.

Local builds use ad-hoc signing. For public app distribution, [the release script](Scripts/release.sh) requires a Developer ID Application identity in `SIGN_IDENTITY` and a Keychain profile in `NOTARY_PROFILE`. Running it submits the signed archive to Apple for notarization.

## Contributing and security

Read [the contribution guide](CONTRIBUTING.md) for local checks and pull requests. Report security concerns privately using [the security policy](SECURITY.md). Avoid sharing private Activity logs, transcripts or screenshots in public issues.

## License

JetDive is available under the [MIT License](LICENSE). Optional software installed separately remains subject to its own terms.
