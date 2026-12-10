#!/bin/sh
set -eu
umask 077

if [ "$#" -ne 2 ] || [ ! -d "$1" ]; then
    echo 'Usage: sh runner/phone/start.sh APP_CHECKOUT STATE_DIRECTORY' >&2
    exit 2
fi

state=$2
mkdir -p -- "$state"
cert="$state/phone-cert.pem"
key="$state/phone-key.pem"
if [ ! -f "$cert" ] || [ ! -f "$key" ]; then
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
        -noenc -days 365 -subj '/CN=DePloyee Phone Runner' \
        -addext 'subjectAltName=IP:127.0.0.1' -keyout "$key" -out "$cert"
fi

if command -v mobile-api >/dev/null 2>&1; then
    exec mobile-api "$1" --state "$state" --phone-tls "$cert" "$key"
fi
exec go run -C /opt/deployee/runner ./cmd/mobile-api "$1" --state "$state" --phone-tls "$cert" "$key"
