# Embedded ARM64 QEMU Runtime Build & Payload Signing

DePloyee packages a pinned headless `qemu-system-aarch64` binary as an Android `arm64-v8a` native library (`android/app/src/main/jniLibs/arm64-v8a/libqemu_system_aarch64.so`) and delivers the Linux guest payload (`kernel`, `initramfs`, `root.qcow2`) separately via a signed manifest.

## 1. Pinned Host Components & Licenses

All host dependencies are cross-compiled for `aarch64-linux-android` (API 28+) using Android NDK `r28b` with 16 KiB ELF page-size alignment (`-Wl,-z,max-page-size=16384`):

| Component | Version | License | Role |
|---|---|---|---|
| QEMU (`aarch64-softmmu`) | 9.2.1 | GPL-2.0-only / GPL-2.0-or-later | Headless ARM64 `virt` machine + TCG emulation |
| GLib | 2.82.4 | LGPL-2.1-or-later | Event loop and utility primitives |
| libslirp | 4.8.0 | BSD-3-Clause | User-mode networking (`hostfwd` loopback) |
| pixman | 0.44.2 | MIT | QEMU core pixel manipulation dependency |
| PCRE2 | 10.44 | BSD-3-Clause | GLib regex dependency |
| libffi | 3.4.6 | MIT | GLib FFI dependency |

### Build command

From the repository root:

```sh
docker buildx build --file tool/qemu-android/Dockerfile \
  --output type=local,dest=android/app/src/main/jniLibs/arm64-v8a \
  tool/qemu-android
```

The resulting `libqemu_system_aarch64.so` is executed by `VmRuntime.kt` as an isolated child OS process (`ProcessBuilder`) from `applicationInfo.nativeLibraryDir` with `android:extractNativeLibs="true"`.

## 2. Guest Runtime Payload & Signed Manifest

Build the Alpine ARM64 guest payload (`kernel`, `initramfs`, `root.qcow2`):

```sh
docker buildx build --platform linux/arm64 \
  --file runner/phone/headless/Containerfile \
  --output type=local,dest=.deployee-runner/headless-arm64 .
```

Sign the payload manifest using ECDSA P-256 (`SHA256withECDSA`):

```sh
python tool/sign_runtime_manifest.py sign \
  --dir .deployee-runner/headless-arm64 \
  --version 2026.12.09-arm64-v1 \
  --base-url https://your-release-host/runtime/v1 \
  --key .deployee-runner/runtime-signing-key.pem
```

`VmRuntime.kt` verifies the ECDSA P-256 signature against the pinned public key in the APK, checks available storage against `requiredStorageBytes`, downloads files with HTTP `Range` resume support into `filesDir/vm-runtime/staging/<version>/`, verifies each file's SHA-256 and byte length, and activates the payload in `filesDir/vm-runtime/active/` only after all checks pass.

## 3. Google Play Distribution Notes

- **Native code**: `libqemu_system_aarch64.so` is compiled with NDK r28b (`-Wl,-z,max-page-size=16384`) for 16 KiB page-size compatibility on Android 15+ devices, and packaged in `jniLibs/arm64-v8a/` (no executable code is downloaded or executed from app-writable storage).
- **Guest payload**: `kernel`, `initramfs`, and `root.qcow2` are data inputs read by QEMU inside the emulated VM, verified via a signed manifest, and never executed natively on Android.
- **Foreground service**: `ServerForegroundService` uses `foregroundServiceType="specialUse"` with `PROPERTY_SPECIAL_USE_FGS_SUBTYPE` declared in `AndroidManifest.xml` for user-initiated local web hosting and container runtime execution. Google Play requires a Play Console declaration justifying the `specialUse` subtype during app review.
