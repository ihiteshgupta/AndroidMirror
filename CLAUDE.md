# AndroidMirror

Dual-platform screen mirroring: an Android app streams its screen to a macOS client over the local network.

## Stack
- Kotlin/Android (Jetpack Compose, Gradle 8.3, minSdk 26, targetSdk 34)
- Swift 5.9/macOS (min 13.0)

## Branch convention
NOT a git repository. (Run `git init` if you want version control — not set up automatically.)

## Build / Test / Lint / Dev
- Build: `cd android-app && ./gradlew assembleDebug`
- Test: `cd android-app && ./gradlew test`
- Lint: `cd android-app && ./gradlew lintDebug`
- Dev: `cd android-app && ./gradlew build` · `cd macos-app && swift build`

## Key notes / gotchas
- The Android server streams H.264/AVC video over TCP port 27183, with mDNS for discovery.
- The macOS client receives the video and relays input back to the device.
- Wire format and handshake details live in `protocol.md` — read it before touching streaming or input code.
- `android-app/app/build/` holds build artifacts and should be gitignored.

## Always / Never
- Never edit or read `.env` / `.env.local` / `local.properties` (secrets and machine-local paths).
- Never run `rm -rf`.
- Always keep the Android and macOS sides in sync with `protocol.md` when changing the wire protocol.
