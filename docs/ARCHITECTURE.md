# Architecture

DePloyee uses Flutter for deployment and project management, a Dart static-file server and SSH transport for hosting, and a Kotlin foreground service to keep the hosting process active. See [NOTICE](../NOTICE) for third-party credits.

## Data flow

1. GitHub REST resolves a selected branch to an exact commit. The archive download follows one validated `codeload.github.com` redirect without credentials.
2. Android streams ZIP entries into a per-job staging directory. The extractor validates canonical output paths, entry limits and file CRCs. The framework detector reads bounded metadata and finds the output directory. Publication copies only eligible files into the revision directory.
3. The Dart server binds a kernel-allocated or explicit port and runs in static-only mode. The engine uses HTTP HEAD to match the revision before publishing a URL.
4. Pinggy forwards HTTPS traffic to this local listener through SSH. Independent health probes match the same revision over public HTTPS. A temporary URL is removed from the UI when its tunnel drops.
5. First deployment starts a new server. Redeployment checks the candidate on a separate loopback listener, then switches the active document root on the existing port. A failed switch restores the earlier root. The catalog is replaced by a renamed temporary file. Up to five saved revisions support rollback.
6. Android holds a process-scoped Flutter engine outside the activity lifecycle. Removing the task leaves the foreground hosting service running. The native service confirms foreground activation before a deployment proceeds, manages the notification and wake locks, and reports newly validated Android networks to Dart. A local periodic monitor samples counters and checks relay health. The notification's stop action waits for in-flight starts to unwind and closes servers and tunnels.

Persistent settings and revision metadata are local JSON. GitHub credentials use separate Keystore-backed encrypted storage. Live URLs, access samples, and activity entries are session data. On process restart, projects appear stopped, and abandoned temporary downloads are removed.

## Runtime research

Desktop `cloudflared` binaries cannot be assumed to run in the Android app sandbox. Packaging and validating supported Android ABIs and transports would be required for a second tunnel provider. An Android Node runtime would still require a process boundary, a restricted package install and script model, per-project capability controls, resource limits, and a build-output verifier. These builds have no on-device script execution.
