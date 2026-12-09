# Backend runner preview

Run trusted projects in a Linux VM on your Android phone or on a separate Linux host. The runner accepts a local Git checkout and publishes candidate endpoints on the Linux host's loopback interface. Manage backend releases from the Android app or CLI.

## Run Docker on this phone

Use the [headless ARM64 prototype](phone/headless/README.md) to build and test the embedded Alpine ARM64 guest runtime, or run the runner manually inside a separate Linux VM on your phone:

1. Start an ARM64 Linux VM on the phone with Docker Engine running (`docker info`).
2. Inside the Linux VM terminal, install the runner dependencies and prepare the application checkout. Use the DePloyee checkout containing this guide and a trusted repository of your own.

   ```sh
   apk add git python3 openssl
   git clone https://github.com/Sharedots/Deployee.git
   git clone https://github.com/OWNER/APP.git app-source
   cd Deployee
   sh runner/phone/start.sh ../app-source "$HOME/.deployee/app"
   ```

3. Forward TCP phone port `9731` to guest port `9731` if running an external VM. Keep the runner terminal and VM running. The API requires TLS and a pairing code. Keep the Docker daemon on its Unix socket and leave SSH disabled if unused.
4. Open **Deploy → Backend deployments → This phone** in DePloyee (and expand **Manual runner pairing** if connecting an external phone VM). Copy the two values printed by the runner into **Certificate fingerprint** and **Pairing code**. DePloyee connects to Android loopback, verifies the exact certificate, and checks real Docker capacity before pairing.
5. Preview a branch or commit, then deploy it. The Docker base image and any prebuilt binaries must support Linux ARM64. The resource limits are based on the VM's assigned cores and memory. Find the release's host port in DePloyee and check it inside the guest with `curl http://127.0.0.1:PORT/`.

The state directory preserves releases, the TLS certificate, and the pairing code across runner starts. Start the runner again after restarting the guest. To rotate the TLS identity, stop the runner, remove both `phone-cert.pem` and `phone-key.pem` from that state directory, start it again, and pair again. To reach a deployed backend from outside the guest, give its loopback endpoint a separate proxy and forward the proxy port. Reserve `9731` for management.

## Connect the Android app

Run this from the DePloyee checkout. A runner instance manages one trusted Git checkout and one release state directory.

```sh
python3 -m runner.mobile_api ./app-source --state ./.deployee-runner/app --port 9731
```

The API binds to host loopback. For regular use, forward a private HTTPS hostname to `http://127.0.0.1:9731` using your reverse proxy or private tunnel. Use a valid TLS certificate and restrict access to your devices. The pairing code grants deployment access, including running trusted source and build commands on this runner. Keep the API hostname separate from the URL used by visitors to your deployed app.

On the phone, open **Deploy → Backend deployments**. Enter the HTTPS hostname and the pairing code printed by the runner. Enter a branch or commit and optional directory, review **Preview deployment**, then select **Deploy this commit**. The Android Keystore protects the stored pairing. To rotate the code, stop the runner, remove its `pairing-code` file from the private state directory, restart it, and pair again.

For an Android debug APK and an ADB-connected device, run `adb reverse tcp:9731 tcp:9731`, select **Remote host**, and pair with `http://127.0.0.1:9731`. Keep Docker running on the host throughout the test. Release builds require HTTPS.

The app accepts one `NAME=value` per line for the next deployment. Those values are cleared from the app after the job starts. Use the runner's optional `--env-file` for defaults across deployments. Values entered on the phone override those defaults. The app displays recent build output and can fetch the active container's recent runtime logs. App and build scripts can write secrets to their own logs, so avoid printing secret values in those scripts.

Under **Resource limits**, the app shows the CPU cores and RAM available to Docker on the runner host. Use fractional CPU cores such as `0.5` and RAM in MiB such as `256`. The runner rechecks capacity before building and passes both limits to Docker when starting the container. CPU is a quota across the available cores. When Docker supports a swap limit, the runner disables extra swap for the container. Defaults are one CPU core and 512 MiB of RAM. These limits apply to each running deployment container. Docker image builds and other services have their own resource usage.

## Setup

Install Git, Python 3.11 or newer, and Docker Engine with BuildKit. Run the following from the DePloyee checkout. Use a dedicated runner host and one state directory per app.

```sh
git clone https://github.com/OWNER/APP.git app-source
python3 -m runner.deployee_runner --state ./app-state plan ./app-source --revision HEAD
python3 -m runner.deployee_runner --state ./app-state deploy ./app-source --revision HEAD
python3 -m runner.deployee_runner --state ./app-state status
python3 -m runner.deployee_runner --state ./app-state rollback
```

For a monorepo, pass `--directory api` to plan and deploy. Fetch Git changes before selecting a new revision. The runner uses the selected commit's archive and excludes uncommitted and untracked files. Symlinks are rejected.

- **Node.js** uses Node 24 by default, with Node 22 also available. With an npm lockfile it infers `npm ci`. It suggests `npm run build` and `npm start` when the corresponding scripts exist.
- **Python** uses Python 3.13 by default, with Python 3.12 also available. It uses `requirements.txt` or installs the current project from `pyproject.toml`. Set an explicit server start command.
- **Docker** auto-detects a `Dockerfile` or `Containerfile` ahead of Node.js and Python manifests. With both present, it uses `Dockerfile`. An explicit runtime selection in the app or `deployee.toml` overrides detection. Docker uses the recipe's build and startup instructions, so it can run other languages without a language preset. The service must run as UID/GID 1000 and bind to an unprivileged port.

Commit an optional `deployee.toml` in the selected project directory. Example for Flask with Gunicorn in `requirements.txt`:

```toml
runtime = "python"
version = "3.13"
start = 'gunicorn --bind "0.0.0.0:$PORT" app:app'
health_path = "/health"
port = 8080
cpu_cores = 0.5
memory_mib = 256
```

Use `install` and `build` for optional shell commands in the Node and Python presets. The CLI accepts `--runtime`, `--version`, `--install`, `--start`, `--build`, `--port`, `--health-path`, `--cpu-cores`, and `--memory-mib` overrides. The service must listen on the injected `PORT` inside the container. If a project uses environment secrets, pass a separate operator-owned Docker env file to deploy with `--env-file`. Keep secret values out of Git and use scoped credentials.

## Release behavior

The runner builds a fresh image, starts a resource-limited container, and requires HTTP 2xx from the health path. A failed candidate leaves the active record unchanged. Rollback checks that the previous container still responds before switching the record. Use the printed `host_port` to reach the selected release locally and `docker logs <container>` to inspect a retained release.

Each successful container stays available for inspection or rollback. After verifying which releases the state lists, remove older containers and images explicitly. After a forced interruption, check for an orphaned candidate before clearing the state directory's `deploy.lock` directory. The runner expects a local Docker daemon and is designed for a single owner deploying their own code.

Public HTTPS for backend services, stable traffic switching, persistent volumes, and multi-tenant hosting are future milestones. Treat application data as disposable in this preview. Rollback changes the selected endpoint record. Clients using an earlier port stay connected to that earlier container.

## Tests

```sh
python3 -m unittest discover -s runner/tests -v
python3 -m runner.tests.docker_smoke node
python3 -m runner.tests.docker_smoke python
python3 -m runner.tests.docker_smoke docker
python3 -m runner.tests.docker_smoke containerfile
```

CI runs the unit suites and four real Docker scenarios as independent parallel jobs. The smoke tests exercise build, boot, HTTP serving, and rollback. The Node smoke test also checks preservation of the active release after a broken deploy.
