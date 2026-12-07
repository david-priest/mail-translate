# Install Mail Translate

Mail Translate requires macOS 26 or later and Apple Mail. The universal app works on Apple silicon and Intel Macs.

## Install the downloaded app

1. Download `Mail-Translate-macOS.zip` from [GitHub Releases](https://github.com/david-priest/mail-translate/releases) and unzip it.
2. Move **Mail Translate.app** into Applications and open it. Its translation icon appears in the menu bar.
3. Open Apple Mail and select a Japanese message. Allow **Mail Translate** to control **Mail** when macOS asks. If you previously denied access, open **System Settings → Privacy & Security → Automation** and enable **Mail** under **Mail Translate**.
4. Click **Translate** beside the message. If Mail offers a list of messages in a conversation, pick the one you want. On first use, follow the macOS prompt to download Japanese and English for Apple Translation.

The downloadable build is ad-hoc signed and unnotarized. If macOS blocks it at first launch, first confirm that you downloaded it from this repository. Apple documents the per-app **Open Anyway** option under **System Settings → Privacy & Security**. Managed Macs may restrict that option. [Apple’s app-opening instructions](https://support.apple.com/en-us/102445)

## Install from source

Use a Mac with an Xcode toolchain that includes a macOS 26 or newer SDK. Get the source from this repository and run the following from its root:

```bash
./build.sh
```

Open the generated app at `.build/Mail Translate.app`, then follow the first-launch steps above. The app uses only system frameworks at runtime.

## Build and verify a shareable ZIP

```bash
./package.sh
```

This builds both CPU architectures, checks the app signature, runs the built-in tests, and writes `.build/Mail-Translate-macOS.zip` with the app and these instructions.

For changes to Mail integration, use synthetic message fixtures. Run the built-in tests after building. To exercise the reader with a sample message and without opening a mailbox, run:

```bash
".build/Mail Translate.app/Contents/MacOS/MailTranslate" --self-test
open -n ".build/Mail Translate.app" --args --preview
```
