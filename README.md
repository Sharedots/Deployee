# DePloyee

Your phone. Your server. Your internet.

DePloyee is a Flutter app for hosting static websites and prebuilt frontends on Android. It downloads a GitHub branch snapshot, prepares the files in private app storage, and serves them from the phone. The optional Pinggy HTTPS tunnel relays internet traffic to the phone. Sites can also be hosted on the device alone or on the local network.

## Quick start

1. Install the APK on an unrooted Android phone. Open **Deploy** and paste a public repository URL, such as `https://github.com/octocat/Spoon-Knife`.
2. Select a branch. Keep the hosting directory and port automatic for a standard static site. For a prebuilt export, commit its output directory or enter the directory explicitly.
3. Leave **Public HTTPS** enabled for internet access. Review the publishing prompt and start the deployment. Allow notifications to get the hosting status and Stop hosting action.
4. When Project shows **Public HTTPS**, use its open, copy, share, or QR actions. The free Pinggy URL is temporary and may rotate on reconnect. Visitors may see a one-time Pinggy browser prompt.
5. Use **Stop** in the project or **Stop hosting** in the notification. The notification stops all projects. Projects and saved revisions remain on the device.

For private repositories or the repository explorer, [register and configure a GitHub App](docs/GITHUB.md). Public URL deployment works without sign-in or a client ID.

## Backend runner preview

Run Docker directly on the phone through DePloyee's embedded ARM64 Linux VM or on a separate Linux host. In the Android app, open **Deploy → Backend deployments** to set up the on-device VM or pair a remote runner, detect your project's runtime, preview or override settings, deploy, view logs, and roll back. Dockerfile and Containerfile projects use their own build and startup instructions. See the [runner setup and test guide](runner/README.md).

## Build

The project was developed with Flutter 3.41.9, Dart 3.11, and JDK 17. Install the Android command-line tools, SDK Platforms 35 and 36, Build Tools 36, and NDK 28.2.13676358, then run from the app directory.

```shell
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```

The installable debug build is written to `build/app/outputs/flutter-apk/app-debug.apk`. An app registration’s public client ID can be supplied with `--dart-define=GITHUB_CLIENT_ID=...` on either build command. The APK also accepts the ID in Settings. No client secret, private key, or personal access token is required.

Release signing uses a private Android keystore. Create one with JDK `keytool`, then set `DEPLOYEE_KEYSTORE` to the absolute path, `DEPLOYEE_KEY_ALIAS`, `DEPLOYEE_KEYSTORE_PASSWORD`, and `DEPLOYEE_KEY_PASSWORD` in the build environment. Run `flutter build apk --release` to generate `app-release.apk`. Keep the signing key available for future updates.

## Scope

- The APK serves HTML, CSS, JavaScript, images, fonts, JSON and other supported static assets. The detector identifies frameworks that need a build and shows the reason when a deployable entry point is absent. Next.js works with a static export. Node, Flask, FastAPI and other server runtimes require a separate execution model.
- The hosting notification keeps the foreground service active while the screen sleeps or after you swipe the app out of Recents. For long idle periods, use **Settings → Background hosting** to review the phone’s battery optimization. HyperOS also provides an app battery policy called **No restrictions**. Android can still interrupt hosting after an explicit stop, system process termination, a restart, or full power-off. Open DePloyee and start the project again if that happens. [Android power management](https://developer.android.com/training/monitoring-device-state/doze-standby) · [Android app stopping](https://developer.android.com/develop/background-work/services/fgs/handle-user-stopping)
- Project polling runs every 15 minutes while the app is hosting and its process is active. When Android validates a new network, the service checks the current tunnel and can retry a disconnected tunnel immediately.
- The current tunnel provider is Pinggy. Cloudflare Quick Tunnels require a separately packaged Android-compatible agent and are outside this build. The free relay can expire, show an interstitial, or rate-limit concurrent tunnels.
- Metrics describe this process and HTTP responses. The traffic chart samples every five seconds. HTTP response-body bytes exclude wire overhead. Account quota, total network ingress, and relay bandwidth are unavailable in the app.
- The application serves the selected artifact publicly when enabled. Review compiled assets for embedded credentials before publishing.

See [architecture](docs/ARCHITECTURE.md), [security boundaries](docs/SECURITY.md), [device testing](docs/TESTING.md), and [progress](PROGRESS.md). [NOTICE](NOTICE) lists third-party credits.
