"""Create, sign, and verify versioned DePloyee guest runtime payload manifests."""

import argparse
import base64
import hashlib
import json
from pathlib import Path

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec


REQUIRED_FILES = ("kernel", "initramfs", "root.qcow2")


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def cmd_keygen(args: argparse.Namespace) -> None:
    private_key = ec.generate_private_key(ec.SECP256R1())
    priv_pem = private_key.private_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PrivateFormat.PKCS8,
        encryption_algorithm=serialization.NoEncryption(),
    )
    pub_der = private_key.public_key().public_bytes(
        encoding=serialization.Encoding.DER,
        format=serialization.PublicFormat.SubjectPublicKeyInfo,
    )
    args.priv_out.parent.mkdir(parents=True, exist_ok=True)
    args.priv_out.write_bytes(priv_pem)
    pub_b64 = base64.b64encode(pub_der).decode("ascii")
    if args.pub_out:
        args.pub_out.parent.mkdir(parents=True, exist_ok=True)
        args.pub_out.write_text(pub_b64 + "\n", encoding="utf-8")
    print(f"Public key (SPKI DER base64): {pub_b64}")


def cmd_sign(args: argparse.Namespace) -> None:
    private_key = serialization.load_pem_private_key(
        args.key.read_bytes(), password=None
    )
    base_url = args.base_url.rstrip("/")
    files = []
    total_download = 0
    for name in REQUIRED_FILES:
        file_path = args.dir / name
        if not file_path.is_file():
            raise SystemExit(f"Missing runtime file: {file_path}")
        size = file_path.stat().st_size
        total_download += size
        files.append(
            {
                "name": name,
                "size": size,
                "sha256": sha256_file(file_path),
                "url": f"{base_url}/{name}",
            }
        )
    # Require download size + staging headroom + sparse guest disk growth headroom.
    required_storage = max(args.required_bytes, total_download * 2 + 512 * 1024 * 1024)
    payload_obj = {
        "version": args.version,
        "arch": "arm64",
        "downloadBytes": total_download,
        "requiredStorageBytes": required_storage,
        "files": files,
    }
    payload_bytes = json.dumps(payload_obj, separators=(",", ":"), sort_keys=True).encode("utf-8")
    signature = private_key.sign(payload_bytes, ec.ECDSA(hashes.SHA256()))
    envelope = {
        "payload": base64.b64encode(payload_bytes).decode("ascii"),
        "signature": base64.b64encode(signature).decode("ascii"),
    }
    out_path = args.out or (args.dir / "manifest.json")
    out_path.write_text(json.dumps(envelope, indent=2) + "\n", encoding="utf-8")
    print(f"Wrote signed manifest to {out_path} (download={total_download} bytes, required={required_storage} bytes)")


def cmd_verify(args: argparse.Namespace) -> None:
    envelope = json.loads(args.manifest.read_text(encoding="utf-8"))
    payload_bytes = base64.b64decode(envelope["payload"])
    signature = base64.b64decode(envelope["signature"])
    pub_der = base64.b64decode(args.pub_b64.strip())
    public_key = serialization.load_der_public_key(pub_der)
    public_key.verify(signature, payload_bytes, ec.ECDSA(hashes.SHA256()))
    payload = json.loads(payload_bytes.decode("utf-8"))
    if args.dir:
        for entry in payload["files"]:
            path = args.dir / entry["name"]
            if not path.is_file() or path.stat().st_size != entry["size"]:
                raise SystemExit(f"Size mismatch for {entry['name']}")
            if sha256_file(path) != entry["sha256"]:
                raise SystemExit(f"SHA-256 mismatch for {entry['name']}")
    print(f"Verified manifest version {payload['version']} ({len(payload['files'])} files).")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="cmd", required=True)

    kg = sub.add_parser("keygen")
    kg.add_argument("--priv-out", type=Path, required=True)
    kg.add_argument("--pub-out", type=Path)

    sg = sub.add_parser("sign")
    sg.add_argument("--dir", type=Path, required=True)
    sg.add_argument("--version", required=True)
    sg.add_argument("--base-url", required=True)
    sg.add_argument("--key", type=Path, required=True)
    sg.add_argument("--out", type=Path)
    sg.add_argument("--required-bytes", type=int, default=1_200_000_000)

    vf = sub.add_parser("verify")
    vf.add_argument("--manifest", type=Path, required=True)
    vf.add_argument("--pub-b64", required=True)
    vf.add_argument("--dir", type=Path)

    args = parser.parse_args()
    if args.cmd == "keygen":
        cmd_keygen(args)
    elif args.cmd == "sign":
        cmd_sign(args)
    elif args.cmd == "verify":
        cmd_verify(args)


if __name__ == "__main__":
    main()
