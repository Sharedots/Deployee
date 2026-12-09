#!/bin/sh
set -eu

if [ "$#" -ne 1 ] && [ "$#" -ne 2 ]; then
    echo 'Usage: deployee-runner APP_CHECKOUT [STATE_DIRECTORY]' >&2
    exit 2
fi

checkout=$(realpath "$1")
state=${2:-/var/lib/deployee/runner}
case "$state" in
    /*) ;;
    *) state="$PWD/$state" ;;
esac

cd /opt/deployee
exec sh runner/phone/start.sh "$checkout" "$state"
