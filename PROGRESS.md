# Progress

## First source publication

- Audited the staged source tree for build output, local SDK settings, signing files, and common credential patterns. Preserved third-party credits in the repository and the app’s license screen.
- Flutter analysis reported no issues. All 25 tests passed with five workers, and the Android debug APK rebuilt successfully.

## Background hosting, branding, and regression tests

- Uses the supplied cyan-and-black logo in the launcher, splash screen, and Flutter app. Updated navigation, hosting controls, typography, and motion that honors Android's reduced-motion setting.
- Hosting stays in Android's foreground service when Recents removes the activity. The runtime confirms foreground startup before opening a listener, responds to validated network changes, and coordinates stop with pending starts.
- Expanded the Flutter suite to 25 tests across five independent files and added an ADB lifecycle test. Static analysis reported no issues. All 25 tests passed in both serial and parallel runs. Measured wall time for the Flutter test command was 11.02 seconds with one worker and 5.60 seconds with five workers.
- A public HTTPS site stayed on the same Android process and revision through screen sleep, an actual Recents swipe, forced deep Doze with the emulator battery exemption enabled, and app reopening. The hosting notification stopped the service and retired the URL.
- Rebuilt the debug APK and verified its Android v2 signature. Sustained background operation under the POCO's physical HyperOS battery policy remains to be checked.

## Implemented

- Added the DePloyee Flutter UI and Android package `com.deployee.app` around a static server and Pinggy transport. See [NOTICE](NOTICE) for third-party credits.
- Implemented GitHub Device Flow, repository and branch browsing, archive deployment, static/prebuilt framework detection, revision storage and rollback, commit polling, and foreground hosting controls.
- Added publication safeguards, health checks, session monitoring, URL sharing and QR codes, and build/setup documentation.

## Verification

- Flutter analysis reported no issues. All four automated regression tests passed.
- Built the universal debug APK and verified its v2 Android signature. The APK installed and launched on the API 37 x86-64 emulator.
- Built the unsigned release APK. A production signing key was unavailable, so the signed debug APK is the installable deliverable.
- A live Pinggy smoke test reached a local test website over HTTPS, matched its revision, and verified that the relay stopped serving it after shutdown.
- Deployed the real `octocat/Spoon-Knife` repository from the `main` branch through the emulator UI. A Windows HTTPS client fetched the expected page and matched the Android revision. The same URL returned HTTP 200 after the launcher became the foreground activity and while the emulator screen was asleep.
- The notification’s **Stop hosting** action shut down the foreground service and the public address stopped serving the revision.
- Restarted the app process, opened the saved project, and used **Start** to serve the same revision from disk over a new public HTTPS URL. The project’s **Stop** action also ended public hosting.

## Pending verification

- Physical POCO X6 Pro / HyperOS acceptance requires the phone and an independently connected client. Authenticated GitHub acceptance requires an installed GitHub App registration and user authorization.
- Cloudflare Quick Tunnels and on-device build/runtime modes remain outside the static APK.
