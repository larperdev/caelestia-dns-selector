#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
UPSTREAM_REPO="caelestia-dots/shell"
# Commit matching caelestia-shell-git 2.5.0.r82.g40bb89f-1.
DEFAULT_REF="40bb89f2fd489929ecfbdbcb31abcda6295ead14"

CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
TARGET="$CONFIG_HOME/quickshell/caelestia"
SHELL_JSON="$CONFIG_HOME/caelestia/shell.json"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/caelestia-dns-selector"
BACKUP_DIR="$STATE_DIR/backups"
MARKER=".dns-selector"
SYSTEM_TREE="${CAELESTIA_SYSTEM_TREE:-/etc/xdg/quickshell/caelestia}"

MODE="install"
REQUESTED_REF=""
REF_ORIGIN=""
UPDATE=0
FORCE=0
RESTART="auto"
WORK_DIR=""

cleanup() {
    if [ -n "$WORK_DIR" ] && [ -d "$WORK_DIR" ]; then
        rm -rf "$WORK_DIR"
    fi
}
trap cleanup EXIT

usage() {
    cat <<'EOF'
Install or update the DNS selector overlay for Caelestia Shell.

Usage: ./install.sh [options]

Options:
  --update        Rebuild the overlay from the installed Caelestia package tree
                  (or the matching upstream commit / main if unavailable)
  --latest        Shorthand for --ref main
  --ref REF       Build from an upstream branch, tag, or commit instead of the
                  local package tree
                  (default when no package tree exists: pinned commit for
                  caelestia-shell-git 2.5.0.r82.g40bb89f)
  --restart       Restart the running Caelestia Shell after applying
  --no-restart    Do not restart the shell
  --uninstall     Remove the managed overlay and the dns status icon entry
  --force         Replace/remove an existing unmanaged ~/.config/quickshell/caelestia
  -h, --help      Show this help
EOF
}

die() {
    echo "error: $*" >&2
    exit 1
}

info() {
    echo "==> $*"
}

require_command() {
    command -v "$1" >/dev/null 2>&1 || die "required command '$1' not found"
}

parse_args() {
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --update)
                UPDATE=1
                ;;
            --latest)
                REQUESTED_REF="main"
                REF_ORIGIN="latest"
                ;;
            --ref)
                shift
                [ "$#" -gt 0 ] || die "--ref requires a value"
                REQUESTED_REF="$1"
                REF_ORIGIN="manual"
                ;;
            --ref=*)
                REQUESTED_REF="${1#*=}"
                [ -n "$REQUESTED_REF" ] || die "--ref requires a value"
                REF_ORIGIN="manual"
                ;;
            --restart)
                RESTART=1
                ;;
            --no-restart)
                RESTART=0
                ;;
            --uninstall)
                MODE="uninstall"
                ;;
            --force)
                FORCE=1
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                usage >&2
                die "unknown option: $1"
                ;;
        esac
        shift
    done
}

detect_package_ref() {
    if command -v pacman >/dev/null 2>&1; then
        local version=""
        version="$(pacman -Qi caelestia-shell-git 2>/dev/null | awk -F': *' '/^Version/{print $2; exit}')" || true
        if [[ "$version" =~ g([0-9a-f]{7,40}) ]]; then
            printf '%s\n' "${BASH_REMATCH[1]}"
            return 0
        fi
    fi
    return 1
}

resolve_ref() {
    local ref="$1"
    if [[ "$ref" =~ ^[0-9a-f]{40}$ ]]; then
        printf '%s\n' "$ref"
        return 0
    fi

    # Resolve short commit hashes through the GitHub API so tarball URLs are stable.
    if [[ "$ref" =~ ^[0-9a-f]{7,39}$ ]]; then
        local api="https://api.github.com/repos/${UPSTREAM_REPO}/commits/${ref}"
        local sha=""
        if command -v curl >/dev/null 2>&1; then
            sha="$(curl -fsSL --connect-timeout 10 "$api" 2>/dev/null \
                | python3 -c 'import json,sys; print(json.load(sys.stdin).get("sha",""))' 2>/dev/null || true)"
        else
            sha="$(wget -qO- --timeout=10 "$api" 2>/dev/null \
                | python3 -c 'import json,sys; print(json.load(sys.stdin).get("sha",""))' 2>/dev/null || true)"
        fi
        if [[ "$sha" =~ ^[0-9a-f]{40}$ ]]; then
            printf '%s\n' "$sha"
            return 0
        fi
    fi

    printf '%s\n' "$ref"
}

fetch_tarball() {
    local ref="$1"
    local output="$2"
    local url="https://github.com/${UPSTREAM_REPO}/archive/${ref}.tar.gz"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --retry 3 --connect-timeout 15 "$url" -o "$output"
    else
        wget -qO "$output" --timeout=15 "$url"
    fi
}

backup_current() {
    local timestamp backup
    timestamp="$(date +%Y%m%d-%H%M%S)"
    backup="$BACKUP_DIR/$timestamp"
    mkdir -p "$backup"

    if [ -f "$SHELL_JSON" ]; then
        cp -a "$SHELL_JSON" "$backup/shell.json"
    fi
    if [ -d "$TARGET" ]; then
        tar -czf "$backup/overlay.tar.gz" -C "$(dirname "$TARGET")" "$(basename "$TARGET")"
    fi

    # Keep the three most recent backups.
    find "$BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\n' 2>/dev/null \
        | sort -nr | awk 'NR>3 {print $2}' | xargs -r rm -rf
}

write_state() {
    local requested="$1"
    local resolved="$2"
    local origin="$3"
    mkdir -p "$STATE_DIR"
    python3 - "$STATE_DIR/state.json" "$requested" "$resolved" "$origin" "$TARGET" "$SCRIPT_DIR" <<'PY'
import datetime
import json
import subprocess
import sys

path, requested, resolved, origin, target, repo = sys.argv[1:7]
commit = ""
try:
    commit = subprocess.check_output(
        ["git", "-C", repo, "rev-parse", "--short", "HEAD"],
        stderr=subprocess.DEVNULL,
        text=True,
    ).strip()
except Exception:
    pass

state = {
    "requested_ref": requested,
    "resolved_ref": resolved,
    "origin": origin,
    "target": target,
    "script_commit": commit,
    "installed_at": datetime.datetime.now(datetime.timezone.utc)
    .isoformat(timespec="seconds")
    .replace("+00:00", "Z"),
}
with open(path, "w", encoding="utf-8") as handle:
    json.dump(state, handle, indent=4)
    handle.write("\n")
PY
}

restart_shell() {
    local mode="$1"
    if [ "$mode" = "0" ]; then
        return 0
    fi
    if [ -z "${WAYLAND_DISPLAY:-}" ]; then
        info "No Wayland session detected; the shell will use the overlay on next start"
        return 0
    fi
    if ! command -v qs >/dev/null 2>&1; then
        info "qs not found; skipping shell restart"
        return 0
    fi
    if ! pgrep -x qs >/dev/null 2>&1; then
        info "Caelestia Shell is not running; it will use the overlay on next start"
        return 0
    fi

    if command -v caelestia >/dev/null 2>&1 && timeout 20 caelestia shell -r -d >/dev/null 2>&1; then
        sleep 1
        if pgrep -x qs >/dev/null 2>&1; then
            info "Restarted Caelestia Shell"
            return 0
        fi
    fi

    info "Restarting shell directly"
    pkill -x qs 2>/dev/null || true
    for _ in $(seq 1 30); do
        pgrep -x qs >/dev/null 2>&1 || break
        sleep 0.1
    done
    if pgrep -x qs >/dev/null 2>&1; then
        pkill -9 -x qs 2>/dev/null || true
        sleep 0.2
    fi

    if command -v caelestia >/dev/null 2>&1; then
        caelestia shell -d >/dev/null 2>&1 || true
    else
        qs -c caelestia -n -d >/dev/null 2>&1 || true
    fi
    sleep 1
    if pgrep -x qs >/dev/null 2>&1; then
        info "Restarted Caelestia Shell"
    else
        echo "warning: Caelestia Shell did not restart; start it manually" >&2
    fi
}

uninstall() {
    if [ -e "$TARGET" ]; then
        if [ ! -f "$TARGET/$MARKER" ] && [ "$FORCE" -ne 1 ]; then
            die "$TARGET is not managed by this script (missing $MARKER); use --force to remove it anyway"
        fi
        backup_current
        rm -rf "$TARGET"
        info "Removed $TARGET"
    else
        info "$TARGET is not installed"
    fi

    python3 "$SCRIPT_DIR/scripts/apply.py" config --file "$SHELL_JSON" --remove-dns
    rm -f "$STATE_DIR/state.json"
    info "Kept your Caelestia config (backups in $BACKUP_DIR)"
    restart_shell "$RESTART"
}

system_tree_available() {
    [ -d "$SYSTEM_TREE" ] && [ -f "$SYSTEM_TREE/shell.qml" ]
}

install_overlay() {
    require_command python3

    if [ -e "$TARGET" ] && [ ! -f "$TARGET/$MARKER" ] && [ "$FORCE" -ne 1 ]; then
        die "$TARGET already exists and is not managed by this script; re-run with --force to replace it"
    fi

    local source_type=""
    local requested_ref=""
    local resolved_ref=""
    local ref_origin=""

    if [ -n "$REQUESTED_REF" ]; then
        source_type="github"
        requested_ref="$REQUESTED_REF"
        ref_origin="${REF_ORIGIN:-manual}"
        resolved_ref="$(resolve_ref "$requested_ref")"
    elif system_tree_available; then
        source_type="system"
        ref_origin="system"
    elif [ "$UPDATE" -eq 1 ]; then
        source_type="github"
        if requested_ref="$(detect_package_ref)"; then
            ref_origin="package"
        else
            requested_ref="main"
            ref_origin="update-fallback"
        fi
        resolved_ref="$(resolve_ref "$requested_ref")"
    else
        source_type="github"
        requested_ref="$DEFAULT_REF"
        ref_origin="default"
        resolved_ref="$DEFAULT_REF"
    fi

    WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/caelestia-dns-selector.XXXXXX")"
    local tmp="$WORK_DIR"
    local stage="$tmp/caelestia"

    if [ "$source_type" = "system" ]; then
        info "Using installed Caelestia package tree: $SYSTEM_TREE"
        cp -a "$SYSTEM_TREE" "$stage"
        requested_ref="system:$SYSTEM_TREE"
        resolved_ref="local"
    else
        require_command tar
        if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
            die "curl or wget is required to download Caelestia Shell"
        fi

        info "Using upstream ${UPSTREAM_REPO}@${resolved_ref} (requested ${requested_ref}) [$ref_origin]"
        if [ "$UPDATE" -eq 1 ] && [ "$ref_origin" = "update-fallback" ]; then
            echo "note: no local package tree and no package commit hash detected; using upstream main" >&2
        fi

        info "Downloading ${UPSTREAM_REPO}@${resolved_ref}"
        if ! fetch_tarball "$resolved_ref" "$tmp/upstream.tar.gz"; then
            die "failed to download ${UPSTREAM_REPO}@${resolved_ref}"
        fi

        mkdir -p "$tmp/upstream"
        tar -xzf "$tmp/upstream.tar.gz" -C "$tmp/upstream"
        local upstream_root
        upstream_root="$(find "$tmp/upstream" -maxdepth 2 -type f -name shell.qml -printf '%h\n' | head -n 1)"
        [ -n "$upstream_root" ] || die "downloaded archive did not contain shell.qml"

        cp -a "$upstream_root" "$stage"
    fi

    python3 "$SCRIPT_DIR/scripts/apply.py" tree --tree "$stage" --src "$SCRIPT_DIR/src/Dns.qml"

    mkdir -p "$(dirname "$TARGET")" "$STATE_DIR"
    backup_current

    rm -rf "$TARGET.new"
    mv "$stage" "$TARGET.new"
    cat > "$TARGET.new/$MARKER" <<'EOF'
Managed by caelestia-dns-selector.
Re-run install.sh from the repo to update; see README.md in the repo.
EOF

    rm -rf "$TARGET"
    mv "$TARGET.new" "$TARGET"
    info "Installed overlay to $TARGET"

    python3 "$SCRIPT_DIR/scripts/apply.py" config --file "$SHELL_JSON"
    write_state "$requested_ref" "$resolved_ref" "$ref_origin"
    info "Recorded state in $STATE_DIR/state.json"
    info "Done"
    restart_shell "$RESTART"
}

main() {
    parse_args "$@"
    if [ "$MODE" = "uninstall" ]; then
        uninstall
    else
        install_overlay
    fi
}

main "$@"
