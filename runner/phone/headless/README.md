# Headless Docker runtime prototype

This optional ARM64 guest includes Alpine Linux, Docker Engine and BuildKit, Git, and the DePloyee runner. Its management port is forwarded only to `127.0.0.1:9731` on Android. The serial console opens a local root shell inside the VM. The image has no SSH service, desktop, or Android shared-storage mount.

## Build the guest

From the DePloyee checkout, with Docker Buildx and ARM64 builds enabled:

```sh
docker buildx build --platform linux/arm64 \
  --file runner/phone/headless/Containerfile \
  --output type=local,dest=.deployee-runner/headless-arm64 .
```

The output contains the kernel, initramfs, a sparse 6 GiB virtual disk in QCOW2 format, and `SHA256SUMS`. Transfer these four files together with `boot.sh`. The virtual disk stores Docker images, checked-out apps, and runner state and grows as data is added. Keep your guest files in Termux private storage.

On a Linux test host with `qemu-system-aarch64` and Python installed, run `python3 -m runner.tests.headless_smoke .deployee-runner/headless-arm64` to boot a disposable copy, build a Dockerfile, and verify HTTP and the Linux CPU and RAM limits.

## Boot on Android

Install [Termux](https://f-droid.org/packages/com.termux/) on an ARM64 phone. Open Termux once and let its package bootstrap finish. Install QEMU with `pkg install qemu-system-aarch64-headless`. Put a copy of the output files in `~/deployee-vm` and `boot.sh` in `~`. If transferring via Downloads, grant Termux storage access long enough to copy the files.

```sh
cd ~/deployee-vm
sha256sum -c SHA256SUMS
cd ~
sh boot.sh ~/deployee-vm
```

Verify checksums before the first boot. Docker and the runner write to the disk after boot. To change the VM budget, pass the vCPU count and RAM in MiB after the directory. Defaults are two vCPUs and 1536 MiB. Only one guest can use management port 9731 at a time.

In the VM console, clone a trusted ARM64-compatible project and start the runner:

```sh
docker info
git clone https://github.com/OWNER/APP.git app-source
deployee-runner app-source
```

Open **Deploy → Backend deployments → This phone** in DePloyee. Enter the certificate fingerprint and pairing code printed by the runner. After a restart, run `deployee-runner app-source` again. The runner uses its existing state, including the certificate. To stop the VM cleanly, stop the runner with Ctrl+C and type `poweroff` in the VM console.

Use `wget -qO- http://127.0.0.1:PORT/` in the guest to check the deployment's host port. VM lifecycle on different Android vendors, automatic runtime setup in the APK, and public backend routing are outside this prototype.
