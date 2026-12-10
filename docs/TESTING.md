# Testing

Run the following from the app directory. Flutter schedules separate test files on independent workers.

```powershell
./tool/check.ps1 -Workers 5
```

The equivalent Flutter commands are `flutter analyze` and `flutter test --concurrency 5`. The runner accepts `-Flutter` for a specific Flutter executable and `-Workers 1` for serial debugging. Each test creates its own temporary files and assigns local server ports dynamically. The suite checks revision activation and rollback, failed deploys and cancellation, simultaneous projects, tunnel recovery, foreground start/stop races, GitHub device authorization and token refresh, HTTP ranges and validators, publication filtering, and the accessible navigation and settings UI. Hosting tests use real loopback HTTP sockets. GitHub and relay lifecycle tests use deterministic fixtures, so the parallel suite does not require credentials or external network services after dependencies are installed.

## Automated Android lifecycle check

Install the debug APK on a stock Pixel Android emulator. Deploy a public site, open its Project screen, and pass the active HTTPS URL to the device test.

```powershell
./tool/test_android_lifecycle.ps1 -SiteUrl 'https://your-active-tunnel' -ForceDeepIdle
```

The script verifies the same Android process, foreground service, and served revision before and after screen sleep, a Recents swipe, and reopening the activity. With `-ForceDeepIdle`, it verifies Android's deep Doze state and temporarily enables a battery exemption on the emulator. It restores emulator power settings afterward. This script uses physical UI and power state, so run a single copy per emulator. Flutter's parallel suite can run independently.

## Android acceptance on a POCO X6 Pro

1. Install the APK, open **Deploy**, and deploy a known static repository such as `https://github.com/octocat/Spoon-Knife`. Confirm branch selection and the commit in Project.
2. Open the public HTTPS URL from a second device on cellular data while the phone is on Wi-Fi. Complete the relay’s browser screen if it appears. Verify the body matches the repository.
3. Home out of DePloyee, use another app, and lock the screen. Repeat the public request. Swipe the DePloyee card out of Recents and verify the same public URL and notification continue. Reopen DePloyee and check that the active project is still live.
4. Switch between Wi-Fi and mobile data. Confirm the app recovers or reports a relay failure, then use the latest URL shown.
5. Stop using the notification and refresh the public URL. Confirm the website content is gone. Repeat with Stop in the project.
6. Configure a GitHub App as in [GitHub setup](GITHUB.md) and repeat with an explicitly authorized private static repository. Verify that an excluded private repository cannot be selected.
7. Redeploy a branch with a second valid commit, then roll back. The earlier page should return on the same public URL while the tunnel stays live. Deploy an invalid revision and verify that the previous website keeps serving.
8. Repeat in local-only mode and with LAN access enabled. Try a custom port conflict, cancel a large download, rotate the screen, and reopen the app after skipping the notification permission.

## Standalone Phone Docker acceptance

For standalone verification on a stock, unrooted ARM64 Android phone (no companion runtime app required):

1. Serve the signed runtime payload locally (or host on HTTPS):
   ```powershell
   python tool/serve_runtime_payload.py .deployee-runner/headless-arm64-v2 --port 18787
   adb reverse tcp:18787 tcp:18787
   ```
2. Install the APK (`adb install -r build/app/outputs/flutter-apk/app-debug.apk`).
3. **Static site without Docker**: Deploy a static repository (e.g., `octocat/Spoon-Knife`), verify it goes straight through Android's static hosting engine without downloading or starting the Docker VM.
4. **First backend deploy**: Select a Docker/Node/Python repository and branch, confirm the detected type and exact commit SHA preview, then tap **Continue to Docker deploy** → **Set up Docker on this phone**. Verify download size and required space are shown, setup verifies the signed manifest and checksums, and deployment continues automatically with the selected repo and branch.
5. **Workload isolation & cgroups**: Verify `http://127.0.0.1:18080/` returns the expected backend HTTP response while `127.0.0.1:9731` requires TLS + Bearer auth. Confirm CPU and RAM cgroup limits inside the running container.
6. **Redeploy, rollback, and prebuilt image**: Deploy a second commit, verify the updated response, roll back to the first commit, and optionally test a prebuilt ARM64 registry image under **Advanced**.
7. **Background lifecycle**: Disconnect USB, turn the screen off, and swipe DePloyee from Recents. Verify the foreground notification and backend HTTP endpoint stay live. Test **Force stop** in Android App Info, reopen DePloyee, and verify the stopped state and one-tap **Resume Docker VM**.

> **Verified offline suite (latest)**: `flutter analyze` (0 issues), **38** Flutter unit/widget tests (`tool/check.ps1 -Workers 5`), **22** Python runner unit tests (`python -m unittest discover -s runner/tests -p "test_*.py" -v`), and `flutter build apk --release` (`32.3 MB`). Physical device re-validation on POCO X6 Pro (`SOZ9HEZ5DISG856T`) was skipped because no device was attached.

> **Verified POCO X6 Pro (`2311DRK48I`, Android 16) results**: Signed payload setup + cold boot completed in **126.4 s** (`2 cores`, `1467 MiB RAM` reported from `/v1/resources`); `octocat/Spoon-Knife` (`d0dd1f61`) deployed via static hosting; `nginxinc/nginx-unprivileged:alpine` (`sha256:b5047b9b...`, `0.5` cores, `96 MiB` RAM) served `HTTP 200` on `127.0.0.1:18080` through Recents dismissal and screen-off sleep; failing health-check redeploy preserved the active `HTTP 200` release; `am force-stop` triggered one-tap `Resume Docker VM` on relaunch.

## Legacy external VM / Termux reference acceptance

On an unlocked USB-connected phone, run the dashboard gesture check against an unpaired DePloyee install. It switches runner modes, swipes the form, and checks Android Back without saving a pairing.

```powershell
./tool/test_android_backend_ui.ps1 -Device 'DEVICE_SERIAL'
```

1. Set up a [phone runner](../runner/README.md#run-docker-on-this-phone) and a trusted project that has both a Dockerfile and a language manifest. Verify that the project supports Linux ARM64.
2. Under **Deploy → Backend deployments → This phone → Manual runner pairing**, enter a wrong certificate fingerprint and confirm pairing fails. Pair with the actual fingerprint and verify that capacity matches the Docker VM.
3. Preview the commit and confirm the planner chooses Docker. Change the runtime explicitly and preview again to verify the override, then switch back to automatic detection.
4. Deploy two commits, read runtime logs, and roll back. From the guest terminal, request the active release's host port before and after rollback and compare the served revision. Verify the configured CPU and memory limits inside each container.
5. Disconnect USB, lock the phone, and swipe DePloyee from Recents. Return to the dashboard and check that the runner and active release are still reachable. Repeat with the device's most restrictive battery mode if the phone is intended for unattended hosting.
