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

JetDive is a macOS assistant for controlling your desktop by voice or text. Ask it to open an app, point to a button, search the web or prepare a video for editing. The compact floating prompt stays available when you switch windows. Replies appear below it, and completed tasks display a separate note.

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

Click **Ask JetDive**, type `Open Downloads` and press Return. For a second example, try `Open Calculator then open TextEdit`. Drag the widget’s grip left or right below the menu bar. Click its × to hide it, or restore it from JetDive’s menu bar icon. On macOS 26 and later, choose regular or clear Liquid Glass in Settings.

| Try saying or typing | What to expect |
| --- | --- |
| Open YouTube | Opens the site in your default browser |
| Search for northern lights in it | Searches the current YouTube tab after opening YouTube |
| Point to the Save button | Highlights a visible control in the target app |
| Scroll down | Scrolls the target window |
| Type: Meeting notes | Types into the focused editable field and checks the inserted text |
| Open Instagram, then say Now open messages | Navigates the same Instagram tab to the inbox. Say Open iMessage to launch the Mac app |
| Check this tab | Identifies the current site and reports which controls JetDive can read locally |
| Like this post | Checks for a visible Like control and avoids toggling an existing like |
| Send hi | Checks the active conversation and empty message box, enters the exact text and submits once |
| Open Discord, then in a separate turn say Go to my Lazy Devs server | Opens Discord and looks for the named server |
| Send a message here saying Meet at six | Submits the exact text in the current verified Discord chat |
| Show a note at the bottom left saying The notes are ready | Places a dismissible card on screen |
| Trim last video from 2 to 9 seconds | Exports the selected range as a new MP4 |

Say **cancel task** to cancel the current task and clear queued commands while keeping the microphone on. Press **Esc** to stop tasks, downloads and listening. Check the destination before retrying an action whose outcome was uncertain.

### Voice

Press **Option + Shift + Space** or click the microphone to start. Give one request, then give the next one whenever you’re ready. JetDive queues commands in order and keeps listening until you say **stop listening**, click the microphone or press **Esc**. Voice recognition runs on the Mac and uses an installed speech pack. Nearby speech or playback can be recognized while the microphone is active.

## Permissions and data

Open JetDive **Settings** to set up voice, Accessibility and optional Apple Messages automation. macOS manages these permissions in **System Settings → Privacy & Security** and can require a fresh grant after a rebuild.

| Permission | Used for |
| --- | --- |
| Microphone and Speech Recognition | Dictating commands |
| Accessibility | Finding controls, reading a requested tab address and interacting with windows |
| Screen & System Audio Recording | Reading text from a selected window using local OCR |
| Automation for Messages | Sending an explicit iMessage to an exact address |
| Files & Folders | Reading a selected movie or saving an export |

**Model control sharing** is a persistent opt-in for sharing foreground app names, website domains, window titles, accessible labels and control positions with the selected provider. **Screen text** separately enables OCR text sharing. Window images stay on the Mac. Local chat commands use Accessibility. JetDive checks the current conversation, focus and exact text before submitting. In other chat apps it needs an identifiable message field and a visible Send button. In verified Instagram or Discord web conversations it can also use Return. A cleared message field does not establish server delivery.

**If a page opens but JetDive cannot interact with it**, check Access in JetDive Settings for this build. The sharing switches control what goes to the model. macOS separately grants Accessibility and screen capture. The default build is ad hoc signed. For repeat builds use the same Apple signing identity with `SIGN_IDENTITY` to keep the app identity consistent.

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

Install your CLI in a standard application or package manager location. JetDive uses a restricted search path and environment. Sign in through the CLI itself. Switching providers clears prior conversation context.

JetDive checks login status for ChatGPT, Claude Code and Antigravity. **Installed** confirms that the executable was found. Model access, quotas, configuration and extensions depend on your CLI. If Antigravity requires verification, finish it in the vendor tool and retry.

A model receives the request and recent conversation context. The helper accepts one structured action at a time. JetDive checks the active window and expected controls before dispatch, and ends a task when it detects repeated attempts with no progress. See Activity for action receipts and verification results.

## Video and editing

### Enable downloads

Install Python 3.10 or later with pip and Node.js 22 or later. Use a standard Homebrew location, `/usr/local/bin` or `~/.local/bin` so the app can find them. Then run the optional setup once per user.

```sh
Scripts/setup-video.sh
```

Setup downloads the Python packages pinned in [the requirements file](Scripts/requirements.txt), checks their hashes and installs them under `~/Library/Application Support/JetDive/`. The video worker loads those packages in an isolated Python process. Removing the versioned video folder disables downloads without affecting desktop commands.

Say **Download this video as MP4** with the browser in front, or give JetDive a public HTTPS video link with the download command. Only save media you have permission to use. Live, protected or sign-in-only content may be unavailable. JetDive checks the tracks and duration, combines compatible streams and saves a new file under `~/Downloads/JetDive`. It adds a suffix if the name is taken.

**Download a waterfall video from YouTube** searches a limited sample of public Creative Commons results. Topic downloads produce a silent H.264 MP4 and a matching text file with the source, creator and license. Keep them together and verify the rights before reuse.

### Edit in DaVinci Resolve

Open a duplicate timeline and try **In Resolve, add marker**. Resolve automation uses English menus and default Mac shortcuts. Check the active selection, playhead and track locks before editing.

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

The provider fixtures simulate all eight tools without using accounts. The native checks exercise window rendering, routing, continuous commands, Discord command parsing, OCR, cancellation, video processing and timeline generation. See [interactive checks](Tests/LiveChecks.md) for hardware, live accounts and editing workflows.

Local builds use ad-hoc signing. For public app distribution, [the release script](Scripts/release.sh) requires a Developer ID Application identity in `SIGN_IDENTITY` and a Keychain profile in `NOTARY_PROFILE`. Running it submits the signed archive to Apple for notarization.

## Contributing and security

Read [the contribution guide](CONTRIBUTING.md) for local checks and pull requests. Report security concerns privately using [the security policy](SECURITY.md). Avoid sharing private Activity logs, transcripts or screenshots in public issues.

## License

JetDive is available under the [MIT License](LICENSE). Optional software installed separately remains subject to its own terms.
