# DePloyee development

DePloyee owns the Flutter UI, deployment engine, and Android host bridge in this repository. Preserve upstream attribution in derived files and in NOTICE.

- Prioritize the real Android hosting path. Publish a deployment as live only after its HTTP or HTTPS probe identifies the exact revision served by the phone.
- Keep downloaded source separate from published artifacts in application-private storage. Copy only eligible static content. Never run repository scripts, import untrusted runtime dependencies, serve arbitrary device directories, or expose management routes through the static server.
- Use immutable revision directories and atomic catalog replacement. Keep the previous revision when a new artifact fails checks. Coordinate cancellation and stop actions with active operations.
- Keep credentials in Android Keystore-backed storage. Never include a client secret in the APK or route GitHub credentials through archive redirects. Keep HTTPS verification and the Pinggy SSH key check enabled.
- Keep Flutter code in `lib/src/ui` and `lib/src/deploy`, and platform operations in the Kotlin host bridge. Prefer the reused server and tunnel to duplicate implementations.
- Run `flutter analyze`, `flutter test`, and an Android APK build before reporting completion. If Android hosting changes, use the device checklist in `docs/TESTING.md`. Record observed outcomes and remaining blockers in `PROGRESS.md`.
