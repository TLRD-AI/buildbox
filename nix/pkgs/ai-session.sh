#!/usr/bin/env bash
# ==============================================================================
# ai-session — Phone-Friendly Persistent AI Task Wrapper (tmux + systemd-run)
# ==============================================================================
# Usage:
#   ai-session [name]                  Attach to or create a tmux session (default: ai)
#   ai-session list                    Show active tmux sessions & systemd user AI jobs
#   ai-session run <name> <cmd...>     Start a detached AI task in tmux (logs to ~/Documents/dev)
#   ai-session bg <name> <cmd...>      Start a headless systemd user unit (ai-<name>.service)
#   ai-session logs <name>             Tail journalctl logs for a headless ai-<name> unit
# ==============================================================================

set -euo pipefail

WORKSPACE="${BUILDBOX_WORKSPACE:-${HOME}/Documents/dev}"
[ -d "${WORKSPACE}" ] || WORKSPACE="${HOME}"

usage() {
    cat <<'EOF'
Usage:
  ai-session [name]                Attach to or create a tmux session (default: ai)
  ai-session list                  List active tmux sessions and ai-* user units
  ai-session run <name> <cmd...>   Launch an interactive command in a detached tmux session
  ai-session bg <name> <cmd...>    Launch a headless background job via systemd-run --user
  ai-session logs <name>           Follow journalctl logs for ai-<name>.service
EOF
}

require_cmd() {
    if ! command -v "$1" >/dev/null 2>&1; then
        echo "Error: '$1' is required but not installed on PATH." >&2
        exit 1
    fi
}

cmd_attach() {
    local session="${1:-ai}"
    require_cmd tmux
    if tmux has-session -t "${session}" 2>/dev/null; then
        exec tmux attach-session -t "${session}"
    else
        exec tmux new-session -s "${session}" -c "${WORKSPACE}"
    fi
}

cmd_list() {
    echo "=== tmux sessions ==="
    if command -v tmux >/dev/null 2>&1; then
        tmux list-sessions 2>/dev/null || echo "  (none)"
    else
        echo "  (tmux not installed)"
    fi

    echo ""
    echo "=== systemd user AI units (ai-*) ==="
    if command -v systemctl >/dev/null 2>&1; then
        local units
        units="$(systemctl --user list-units 'ai-*' --all --no-legend --no-pager 2>/dev/null || true)"
        if [ -n "${units}" ]; then
            printf '%s\n' "${units}"
        else
            echo "  (none)"
        fi
    else
        echo "  (systemctl not available)"
    fi
}

cmd_run() {
    local session="${1:-}"
    shift || true
    if [ -z "${session}" ] || [ "$#" -eq 0 ]; then
        usage >&2
        exit 2
    fi
    require_cmd tmux

    local cmd_str
    cmd_str="$(printf '%q ' "$@")"

    if tmux has-session -t "${session}" 2>/dev/null; then
        tmux new-window -t "${session}" -c "${WORKSPACE}" "bash -lc ${cmd_str@Q}"
        echo "Started new window in existing tmux session '${session}'. Attach with: ai-session ${session}"
    else
        tmux new-session -d -s "${session}" -c "${WORKSPACE}" "bash -lc ${cmd_str@Q}"
        echo "Started detached tmux session '${session}'. Attach with: ai-session ${session}"
    fi
}

cmd_bg() {
    local name="${1:-}"
    shift || true
    if [ -z "${name}" ] || [ "$#" -eq 0 ]; then
        usage >&2
        exit 2
    fi
    require_cmd systemd-run

    local unit="ai-${name}"
    systemd-run --user --unit="${unit}" --working-directory="${WORKSPACE}" -- "$@"
    echo "Started background unit '${unit}.service'. View logs with: ai-session logs ${name}"
}

cmd_logs() {
    local name="${1:-}"
    if [ -z "${name}" ]; then
        usage >&2
        exit 2
    fi
    require_cmd journalctl
    exec journalctl --user -u "ai-${name}.service" -n 100 -f
}

case "${1:-}" in
    -h|--help|help)
        usage
        ;;
    list|ls)
        cmd_list
        ;;
    run)
        shift
        cmd_run "$@"
        ;;
    bg)
        shift
        cmd_bg "$@"
        ;;
    logs)
        shift
        cmd_logs "$@"
        ;;
    *)
        cmd_attach "${1:-ai}"
        ;;
esac
