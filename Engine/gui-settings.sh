#!/bin/bash
set -euo pipefail

gui_settings() {
    local mode="${1:-}" path row
    case "$mode" in
        clean|optimize)
            if [[ "$GUI_ACTION" == config-read ]]; then
                load_whitelist "$mode"
                printf '%s\n' "${CURRENT_WHITELIST_PATTERNS[@]+"${CURRENT_WHITELIST_PATTERNS[@]}"}"
            else
                gui_require_confirmation "${2:-}"
                shift 2
                save_whitelist_patterns "$mode" "$@"
            fi
            ;;
        purge)
            if [[ "$GUI_ACTION" == config-read ]]; then
                printf '%s\n' "${PURGE_SEARCH_PATHS[@]+"${PURGE_SEARCH_PATHS[@]}"}"
            else
                gui_require_confirmation "${2:-}"
                shift 2
                for path in "$@"; do
                    [[ "$path" == /* || "$path" == '~/'* ]] || return 64
                    [[ "$path" != *$'\n'* ]] || return 64
                done
                write_purge_config '# Mole purge paths (configured in GUI)' "$@"
            fi
            ;;
        *) return 64 ;;
    esac
}
