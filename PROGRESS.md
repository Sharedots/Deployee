# Progress

## Render-style console revamp, standalone upgrades, and release APK

- Revamped the Flutter UI into a Render/Linear-inspired industrial dark console (`lib/src/ui/theme.dart` and `lib/src/ui/widgets/`): `#09090B` canvas, `#111114` 1px-bordered cards, `#18181D` inputs, `#0C0C0E` live console with wrap/copy/clear/level-coloring/`Jump to latest`, sharp `4px`–`6px` geometry, uppercase tracked section headers, `PulsingDot` with explicit ticker lifecycle, `ConsoleSwitcher`, `ConsoleDrawer`, `TactilePress`, and `PipelineStepper`.
- Added 3-mode deployment source flow (`GitHub Repo` | `Container Image` | `Templates`) with curated 1-click ARM64 templates (`lib/src/deploy/templates.dart`: Uptime Kuma, PocketBase, n8n, Nginx / Whoami) routed through the standard digest-pinned `runtime: image` pipeline.
- Extended `VmRuntime.kt`, `HostRuntime.kt`, and `lib/src/deploy/platform.dart` with configurable production manifest URL (`DEPLOYEE_RUNTIME_MANIFEST_URL`) + debug local override, structured progress telemetry (`phase`, `bytesDownloaded`, `totalBytes`, `speedBytesPerSec`, `errorCode`), `requestIgnoreBatteryOptimization`, and low-battery (`< 20%`) warnings.
- Added `redactSecrets` in `lib/src/core/failures.dart` and `runner/mobile_api.py` (plus best-effort `container_stats` in `MobileRunner.status()`).
- Updated `android/app/proguard-rules.pro` for `HostRuntime`, `VmRuntime`, `Credentials`, `ServerForegroundService`, and `MainActivity`, and built `build/app/outputs/flutter-apk/app-release.apk` (`32.3 MB`).
- **Google Play vs. Standalone APK eligibility**:
  - **Standalone APK (GitHub Releases / sideload)**: Ready for distribution; includes `FOREGROUND_SERVICE_SPECIAL_USE`, `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`, and embedded `libqemu_system_aarch64.so` (16 KiB aligned, NDK r28b API 28, GPLv2 separate-process attribution in `NOTICE`).
  - **Google Play Store**: Requires Play App Signing, Play Console justification for `FOREGROUND_SERVICE_SPECIAL_USE` (`PROPERTY_SPECIAL_USE_FGS_SUBTYPE`), and Play policy review for `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` (or using `ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS` without the direct-request permission if Play rejects the exemption).
- Verified offline: `flutter analyze` (0 issues), **38** parallel Flutter tests (`tool/check.ps1 -Workers 5`), **22** Python runner unit tests (`python -m unittest discover -s runner/tests -p "test_*.py" -v`), and `flutter build apk --release` (`32.3 MB`).
- Physical device re-validation on POCO X6 Pro (`SOZ9HEZ5DISG856T`) was skipped because no device was attached during this session.

## Standalone Android QEMU + Docker runtime

- Built and packaged a pinned headless `qemu-system-aarch64` 9.2.1 binary (`android/app/src/main/jniLibs/arm64-v8a/libqemu_system_aarch64.so`, 33.8 MiB stripped, compiled with Android NDK r28b API 28 and 16 KiB ELF alignment `-Wl,-z,max-page-size=16384`). Documented sources, checksums, licenses, and Play eligibility notes in `NOTICE` and `docs/BUILD_QEMU.md`.
- Added `VmRuntime.kt` and updated `HostRuntime.kt`, `ServerForegroundService.kt`, and `AndroidManifest.xml` (`android:extractNativeLibs="true"`) to verify ECDSA P-256 signed runtime manifests (`tool/sign_runtime_manifest.py`), stage payloads with HTTP `Range` resume and low-storage checks, launch QEMU as an isolated process, auto-bootstrap TLS/Bearer credentials over the private serial pipe, and support one-tap recovery after unexpected kills.
- Extended `runner/mobile_api.py`, `runner/deployee_runner.py`, and `runner/phone/headless/Containerfile` (`deployee-runner.initd`) with automatic runner startup on boot, authenticated `/v1/import` (no GitHub credentials in the guest), project-scoped releases, an isolated workload reverse proxy on port `18080`, and prebuilt Linux ARM64 registry image deployment with digest pinning.
- Updated `lib/src/deploy/platform.dart`, `lib/src/deploy/github.dart`, `lib/src/deploy/backend_runner.dart`, `lib/src/ui/deploy_screen.dart`, and `lib/src/ui/backend/backend_screen.dart` for exact-commit + deployment-type preview, direct static hosting without Docker, one-tap `"Set up Docker on this phone"` onboarding with auto-continue, local/optional public URLs, and Advanced overrides.
- Measured debug APK size: `83,206,433` bytes (`79.35 MiB`), packaging `lib/arm64-v8a/libqemu_system_aarch64.so` (`35,488,576` bytes).
- Measured signed guest runtime payload size (`.deployee-runner/headless-arm64-v2`): `159,445,679` bytes (`152.06 MiB` total: `kernel` `10,437,120` B, `initramfs` `6,533,295` B, `root.qcow2` `142,475,264` B).
- Verified offline: `flutter analyze` (0 issues), 31 parallel Flutter tests (including interrupted setup, launch failure/resume, repo import & retry, exact-commit pinning, and active release preservation), 19 Python runner unit tests, the headless ARM64 VM smoke test in Docker (`ARM64 guest booted, served HTTP, and enforced 0.5 CPU and 96 MiB RAM`), and `flutter build apk --debug`.
- Pending physical device verification (phone disconnected during this session): installing `build/app/outputs/flutter-apk/app-debug.apk` on the unrooted POCO X6 Pro, proving standalone APK QEMU boot + Docker + guest runner response on the phone without a companion app, measuring on-device cold boot time, testing static + Docker GitHub deploys, redeploy, rollback, cgroup limits, screen-off / Recents dismissal, and force-stop recovery.

## Headless ARM64 Docker prototype

- Added an optional Alpine guest image with Docker Engine, BuildKit, and the bundled DePloyee runner. Termux launches it through QEMU. The 152 MiB guest files are separate from the Android APK, Termux, QEMU, and any workload images.
- Termux installed on the POCO and booted the guest from files transferred over USB. Docker reported two guest CPUs and 1467 MiB of usable memory. The first resource query raced Docker startup, and the first container launch exceeded 60 seconds. The smoke test now waits for Docker readiness, and the runner gives resource queries 16 seconds and container launches 180 seconds.
- The POCO built and deployed the ARM64 Dockerfile fixture after the temporary USB file transfer route was removed. The guest received the expected HTTP body and read cgroup limits of 0.5 CPU and 96 MiB from inside the running container. The successful retry took 2 minutes and 27 seconds with cached build layers.
- Flutter analysis, 29 Flutter tests, the debug APK build, and 16 runner unit tests passed. Desktop QEMU also booted the final ARM64 image, deployed and served a Dockerfile fixture, and verified kernel-enforced limits of 0.5 CPU and 96 MiB.

## On-device Docker setup and gesture checks

- Renamed the DePloyee screen label to **On-device Docker** and grouped the Android dashboard and phone bootstrap under their feature directories.
- Flutter analysis, 29 Flutter tests, 16 runner tests, and four parallel Docker Desktop smoke tests passed. The updated APK installed on the POCO and the Android emulator. The ADB script verified taps, switching the runner mode, a vertical swipe, and Android Back on both devices.

## Phone Docker runner

- Added **This phone** pairing for an on-device Linux Docker runner. DePloyee verifies the runner's TLS certificate fingerprint and reads Docker's actual CPU and memory capacity before pairing.
- Auto-detection prefers a committed Dockerfile or Containerfile. The app still allows an explicit runtime selection. The setup guide covers booting the guest, starting the runner, and forwarding the TLS port.
- Flutter analysis passed, along with 29 Flutter tests, 16 runner unit tests, and all four parallel Docker smoke tests. The Dockerfile smoke test also passed using ARM64 images on Docker Desktop. A separate HTTPS check verified that the phone runner rejects requests without the pairing code. The debug APK installed on the POCO over USB.

## Docker resource limits

- The Android dashboard queries the runner for its Docker CPU and RAM capacity, then accepts per-container CPU and memory limits. The runner validates the caps against live Docker capacity and refuses hosts without CPU or memory limit support.
- All 14 runner unit tests and 28 Flutter tests passed. Real Node.js, Python, and Dockerfile deploys passed with a 0.5-core CPU quota and 96 MiB RAM limit. Tests checked both Docker configuration and the Linux cgroup values read inside each container.

## Android backend dashboard

- Added native screens under Deploy → Backend deployments for runner pairing, runtime detection and command overrides, health check settings, environment overrides, build output, runtime logs, and rollback. Android Keystore stores the runner pairing separately from GitHub credentials.
- Flutter analysis passed, all 28 Flutter tests and 12 runner tests passed, and the debug APK was built and installed on the connected POCO. The runner API deployed two revisions through Docker, verified an injected environment variable, returned live container logs, and restored the first revision on rollback.
- On the physical POCO, paired over ADB, previewed the detected Node.js start command, deployed from the Android screen, read the active container's logs, and rolled back from the screen. HTTP requests to the runner confirmed both the new revision and the rollback.

## Linux backend runner preview

- Added a separate single-owner Docker host CLI. It plans Node.js, Python, and Dockerfile builds from exact Git revisions, accepts runtime and command overrides, and promotes healthy loopback endpoints with a previous release retained for rollback.
- Nine runner tests and 27 Flutter tests passed. Flutter analysis found no issues and the debug APK rebuilt. Node.js 24, Python 3.13, and Dockerfile smoke tests passed in parallel against Docker Desktop's Linux engine. Each served two revisions over HTTP and rolled back to the first. The Node.js test also verified that a failed candidate preserved the active release.
- An immediate application exit can occur before Docker reports a port. The runner now reports the exit code and enables automatic restarts only after the candidate passes its health check.
- Stable HTTPS and traffic switching, persistent volumes, Android backend execution, and multi-tenant operation remain outside the preview.

## GitHub sign-in retries

- On the POCO, the GitHub approval request lost its connection once and then failed DNS twice while DePloyee was in the background. Device Flow now waits until the app is foregrounded before polling and retries transient failures during approval and account loading. Debug logs record connection error types without credentials.
- Flutter analysis reported no issues and all 27 tests passed. Built the debug APK with the public Client ID prefilled and installed and launched it on the POCO. A live GitHub Device Flow sign-in succeeded and saved an encrypted session on the phone.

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

- GitHub-authenticated private repository import/build inside the guest VM (public GitHub static deploy and prebuilt ARM64 registry Docker image deploy inside the VM were verified on the POCO X6 Pro).

## Standalone Phone VM & POCO X6 Pro Physical Verification

- **Device**: Unrooted POCO X6 Pro (`2311DRK48I`, `arm64-v8a`, Android 16, serial `SOZ9HEZ5DISG856T`), with no companion runtime app installed.
- **Packaged QEMU & Guest Payload**:
  - `libqemu_system_aarch64.so` (QEMU 9.2.1 `aarch64-softmmu`, NDK r28b API 28, 16 KiB ELF alignment): `35,488,576` bytes.
  - Debug APK (`build/app/outputs/flutter-apk/app-debug.apk`): `83,206,433` bytes (`79.35 MiB`; or ~`95 MiB` when built with debuggable symbols).
  - Signed ARM64 guest runtime payload (`.deployee-runner/headless-arm64-v2`): `159,576,566` bytes total (`kernel` + `initramfs` + `root.qcow2`, ECDSA P-256 signed `manifest.json`, `requiredStorageBytes = 1,200,000,000`).
- **Fixes verified on physical hardware**:
  - Added loopback-only `android/app/src/main/res/xml/network_security_config.xml` (`127.0.0.1` / `localhost`) so local workload probes and ADB reverse test manifests work while external cleartext stays blocked.
  - Added `,romfile=` to `-device virtio-net-pci` in `VmRuntime.kt` so QEMU does not fail looking for `efi-virtio.rom` in Android `nativeLibraryDir`.
  - Updated `runner/phone/headless/deployee-runner.initd` (`start_post()`) to emit `DEPLOYEE_BOOTSTRAP:` directly to `/dev/console` on startup, eliminating serial stdin echo timing issues.
  - Updated `runner/phone/headless/Containerfile` with `RESOLV_CONF="no"` in `/etc/udhcpc/udhcpc.conf` and `1.1.1.1`/`8.8.8.8` in `/etc/resolv.conf` so QEMU SLIRP DNS works on stock Android (which lacks `/etc/resolv.conf`).
- **Measured on POCO X6 Pro**:
  - **Setup + Cold Boot**: Clean 159.6 MB download + ECDSA/SHA-256 verification + Alpine Linux ARM64 boot + Docker Engine + TLS/Keystore auto-bootstrap + `/v1/resources` (`2 cores`, `1467 MiB RAM`) completed in **126.4 s** (~84 s kernel/OpenRC/Docker boot + ~42 s Docker daemon readiness).
  - **Static site**: Deployed `octocat/Spoon-Knife` (`d0dd1f61`) directly via Android's static engine (`Deployment live` with Public HTTPS + Local URL) without requiring the Docker VM.
  - **Docker container on phone**: Pulled & started `nginxinc/nginx-unprivileged:alpine` (`sha256:b5047b9b76845eac124358373c6852377c52e4b05834a47647e955dd91cb8f1e`) with `0.5` CPU cores and `96 MiB` RAM; `http://127.0.0.1:18080/` returned `HTTP 200` (`Welcome to nginx!`).
  - **Failed redeploy rollback preservation**: Triggered a failing redeploy with health-check path `/does-not-exist`; active release remained untouched and kept returning `HTTP 200` on `127.0.0.1:18080`.
  - **Lifecycle**: Dismissing DePloyee from Recents + turning screen off kept `com.deployee.app` and `libqemu_system_aarch64.so` alive under `ServerForegroundService`, serving `HTTP 200` on `127.0.0.1:18080`. `am force-stop com.deployee.app` killed the UID process group cleanly with zero orphaned QEMU processes, and reopening DePloyee showed `Stopped unexpectedly by Android` with one-tap `Resume Docker VM`.
- **Google Play distribution review**: Release/Play distribution requires an Play-signed AAB/APK with the `FOREGROUND_SERVICE_SPECIAL_USE` declaration (`PROPERTY_SPECIAL_USE_FGS_SUBTYPE`) reviewed by Play Console, and hosting the signed guest payload (`manifest.json`, `kernel`, `initramfs`, `root.qcow2`) on HTTPS CDN/GitHub Releases (`DEPLOYEE_RUNTIME_MANIFEST_URL`).

