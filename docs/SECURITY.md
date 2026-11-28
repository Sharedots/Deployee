# Security boundaries

## Publication

- Only application-private revision directories can become server roots. ZIP paths must stay inside the staging root. Extraction allows at most 80 MiB compressed, 256 MiB expanded, 48 MiB per file, and 16,000 entries. Entries are materialized as bytes or directories without creating symbolic links. Duplicate entries, invalid paths, size mismatches, and CRC mismatches abort extraction.
- Publication copies recognized web asset types and skips hidden paths, dependency directories, common credential names and configuration files. Supported assets such as JSON, text, JavaScript, PDF and HTML can contain sensitive information under ordinary names. Only select or commit content intended for publication.
- The HTTP listener runs in static-only mode. It rejects request bodies, exposes GET/HEAD, disables listings, rejects symlink path components, and blocks the upstream management, status, reload, and upload routes. It uses bounded rate windows, an in-flight request limit, and idle timeouts. The local port binds to loopback unless LAN access is selected.
- HTTP on the LAN is unencrypted. The public relay terminates HTTPS, forwards over SSH, and can inspect relayed HTTP traffic. The app verifies Pinggy’s published SSH host fingerprint and relies on normal TLS validation for HTTPS probes. Free relay links are public and temporary. [Pinggy HTTP tunnels](https://pinggy.io/docs/http_tunnels/)

## Credentials and logs

- GitHub records are encrypted with AES-GCM using an Android Keystore key. Android app backup is disabled. The client ID is public. Download redirects receive no GitHub Authorization header.
- Public deployment logs record stage, status and measured request data without recording request paths, queries, headers or credentials. Source archives and temporary files are deleted after a job finishes.
- GitHub sign-out clears local credentials. Revocation at GitHub is separate.
