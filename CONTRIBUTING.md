# Contributing to JetDive

Please follow our [community standards](CODE_OF_CONDUCT.md). Use a branch based on `main`. For a substantial feature, describe the workflow in an issue first so other contributors can discuss the design. Keep each pull request focused on one change.

## Verify a change

Build with Xcode on macOS 14 or newer. The provider fixtures run against simulated executables and require no sign-in.

```sh
Scripts/build.sh
python3 Tests/providers.py build/JetDive.app/Contents/MacOS/jetdive-agent
codesign --verify --deep --strict build/JetDive.app
```

For desktop, media or voice changes, follow the [full test instructions](README.md#development) and the relevant [interactive checks](Tests/LiveChecks.md). Use disposable media and test data. Never send a real message for a test.

## Pull requests

- Explain what changed, how to reproduce the previous behavior and what you verified. Include the macOS and Xcode versions used.
- Add a regression test for behavior changes. For a UI change, include a cropped screenshot with synthetic data.
- If the change affects permissions, focus, provider requests or file access, describe what data can leave the Mac and what the user must confirm.
- Keep credentials, private logs, build products and signing material out of the diff. Pin new dependencies and update the setup checks alongside them.

For security reports, follow [SECURITY.md](SECURITY.md) before opening a public discussion.
