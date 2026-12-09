#!/bin/bash
# One private controlling terminal for the lifetime of a GUI authorization.
# Passwords arrive once on stdin and never enter the request files or argv.
set +x
set -euo pipefail
root="${1:?Missing engine}"
workspace="${2:?Missing session directory}"
[[ -d "$workspace" && ! -L "$workspace" && -O "$workspace" ]] || exit 64
[[ "$(/usr/bin/stat -f '%Lp' "$workspace")" == 700 ]] || exit 64
[[ "${MOLE_TEST_MODE:-0}" != 1 && "${MOLE_TEST_NO_AUTH:-0}" != 1 ]] || exit 77
child=""
finish() {
    trap - EXIT TERM INT HUP
    if [[ -n "$child" ]]; then
        /bin/kill -TERM "$child" 2>/dev/null || true
        wait "$child" 2>/dev/null || true
    fi
    /usr/bin/sudo -k 2>/dev/null || true
}
trap finish EXIT
trap 'exit 130' TERM INT HUP
credential=""
IFS= read -r credential || exit 77
[[ -n "$credential" ]] || exit 77
/usr/bin/sudo -k 2>/dev/null || true
if ! printf '%s\n' "$credential" | /usr/bin/sudo -S -p '' -v >/dev/null 2>&1; then
    unset credential
    printf 'DENIED\n'
    exit 77
fi
unset credential
if [[ "$(/usr/bin/sudo -n /usr/bin/id -u 2>/dev/null)" != 0 ]]; then
    printf 'DENIED\n'
    exit 77
fi
# No idle keepalive process. Each actual request checks the existing timestamp;
# if macOS has expired it, the GUI requests authorization again.
printf 'READY\n'
while IFS= read -r request; do
    [[ "$request" =~ ^[A-Fa-f0-9-]{36}$ ]] || exit 64
    folder="$workspace/$request"
    [[ -d "$folder" && ! -L "$folder" && -O "$folder" ]] || exit 64
    [[ "$(/usr/bin/stat -f '%Lp' "$folder")" == 700 ]] || exit 64
    file="$folder/request"
    [[ -f "$file" && ! -L "$file" && -O "$file" ]] || exit 64
    [[ "$(/usr/bin/stat -f '%Lp' "$file")" == 600 ]] || exit 64
    [[ "$(/usr/bin/stat -f '%z' "$file")" -le 1048576 ]] || exit 64
    fields=()
    while IFS= read -r -d '' field; do fields+=("$field"); done < "$file"
    [[ ${#fields[@]} -ge 5 ]] || exit 64
    action="${fields[0]}"
    case "$action" in
        clean-preview|clean-run|apps|uninstall-preview|uninstall-run|uninstall-batch-preview|uninstall-batch-run|maintenance-preview|maintenance-run|maintenance-diagnostics|maintenance-detach|purge-scan|purge-run|installer-scan|installer-run|touchid-run|analyze-read) ;;
        *) exit 64 ;;
    esac
    external="${fields[1]}"
    debug="${fields[2]}"
    mode="${fields[3]}"
    count="${fields[4]}"
    [[ "$count" =~ ^[0-9]+$ && "$count" -le 200 ]] || exit 64
    [[ ${#fields[@]} -eq $((count + 5)) ]] || exit 64
    if [[ "$(/usr/bin/sudo -n /usr/bin/id -u 2>/dev/null)" != 0 ]]; then
        printf 'EXPIRED %s\n' "$request"
        break
    fi
    # The worker gets its own cancellable process group while retaining this
    # terminal's sudo timestamp. It continues to run as the logged-in user.
    transport=()
    case "$action" in purge-*) transport=(--tty-input) ;; esac
    "$root/process-group" "${transport[@]+"${transport[@]}"}" /usr/bin/env \
        LIUBAI_AUTH_SESSION=1 LIUBAI_ADMIN=1 LIUBAI_EXTERNAL="$external" \
        LIUBAI_DEBUG="$debug" LIUBAI_UNINSTALL_MODE="$mode" \
        /bin/bash "$root/bridge.sh" "$action" "${fields[@]:5}" \
        </dev/null >"$folder/stdout" 2>"$folder/stderr" &
    child=$!
    printf 'START %s %s\n' "$request" "$child"
    rc=0
    wait "$child" || rc=$?
    child=""
    printf 'END %s %s\n' "$request" "$rc"
done
