#!/bin/sh
# Restore the rotated token state before running daily.py, then save it back.
# Without this, the bootstrap RT in the Secret would be re-added as a new
# account on every run and overwrite the rotated tokens.

set -u

APP_DIR="${WB_APP_DIR:-/app}"
STATE_DIR="${WB_STATE_DIR:-/data}"
STORE_NAME="wb_refresh_tokens.json"
TOKEN_NAME="WORKBUDDY_ACCESS_TOKEN.txt"

restore_state() {
    if [ -f "$STATE_DIR/$STORE_NAME" ]; then
        cp -f "$STATE_DIR/$STORE_NAME" "$APP_DIR/$STORE_NAME"
    fi
    if [ -f "$STATE_DIR/$TOKEN_NAME" ]; then
        cp -f "$STATE_DIR/$TOKEN_NAME" "$APP_DIR/$TOKEN_NAME"
    fi
}

persist_state() {
    ok=0
    if [ -f "$APP_DIR/$STORE_NAME" ]; then
        cp -f "$APP_DIR/$STORE_NAME" "$STATE_DIR/$STORE_NAME" || ok=1
    fi
    if [ -f "$APP_DIR/$TOKEN_NAME" ]; then
        cp -f "$APP_DIR/$TOKEN_NAME" "$STATE_DIR/$TOKEN_NAME" || ok=1
    fi
    return "$ok"
}

mkdir -p "$STATE_DIR" 2>/dev/null || true
restore_state

if [ -s "$APP_DIR/$STORE_NAME" ]; then
    echo "[entrypoint] Token state restored from $STATE_DIR; bootstrap secret ignored."
    unset WORKBUDDY_REFRESH_TOKEN
else
    echo "[entrypoint] No token state yet; bootstrapping from WORKBUDDY_REFRESH_TOKEN."
fi

python "$APP_DIR/daily.py" --no-desktop "$@"
code=$?

if ! persist_state; then
    echo "[entrypoint] Failed to save token state to $STATE_DIR" >&2
    [ "$code" -eq 0 ] && code=1
fi
echo "[entrypoint] Token state saved to $STATE_DIR (exit=$code)."
exit "$code"
