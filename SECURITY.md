# Security policy

## Report a concern privately

Use [GitHub’s private reporting form](https://github.com/Jenesh11/JetDive/security/advisories/new). Please keep security details out of public issues and pull requests until a fix is available.

Include your commit or version, macOS version, relevant feature, expected behavior and observed impact. Use a disposable test account and synthetic content. Redact credentials, names, window contents, private links and local paths. Do not attach a complete Activity export or a real conversation.

Security fixes target the latest code on `main`. The project is in development and has no maintained release branches yet.

## What to review before running JetDive

- **Desktop access** lets JetDive read controls and send input. Use the smallest set of macOS permissions needed for the task. Check the active window and destination before approving an action.
- **Voice** uses on-device recognition. With automatic submission enabled, another person or audio playback can trigger commands. Stop listening when you leave the Mac.
- **Models** receive the task and relevant context. Enabling control sharing may include private labels and recognized text in subsequent steps, including after switching windows. Screen content and model output can be misleading.
- **Provider CLIs** and their extensions run under your account. Review their configuration, credentials and data policies. JetDive's action checks do not sandbox independently installed software.
- **Video downloads** use optional, hash-pinned packages and contact remote servers. Use links you trust. A converter website receives any URL you submit to it.
- **Local builds** are ad-hoc signed. Inspect source changes before rebuilding or granting a fresh macOS permission. Never run a contributor’s build with your personal accounts or desktop permissions.

If you observe unexpected activity, press Esc, quit JetDive and revoke unneeded permissions in System Settings. Check for actions already completed in the destination app.
