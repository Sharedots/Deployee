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
