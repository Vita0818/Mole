#!/bin/bash
# The full upstream run stays read-only. Only a confirmed, unchanged file
# candidate reaching its original safe_clean/safe_remove recorder may mutate.
# Owner-managed cleanup commands stay read-only. Privileged file candidates
# become selectable only within a previously authorized administrator session.
set -euo pipefail

gui_clean_file_candidate() {
    local gui_path="$1" gui_size="${2:-0}" gui_caller gui_supported=0 gui_privileged=0
    for gui_caller in "${FUNCNAME[@]}"; do
        case "$gui_caller" in
            safe_sudo_remove)
                [[ "${LIUBAI_ADMIN:-0}" == 1 && "${LIUBAI_AUTH_SESSION:-0}" == 1 ]] || return 0
                gui_supported=1; gui_privileged=1; break ;;
            safe_sudo_find_delete|mole_delete|safe_remove_symlink) return 0 ;;
            _safe_clean_impl|safe_remove) gui_supported=1; break ;;
        esac
    done
    [[ "$gui_supported" == 1 && ! -L "$gui_path" ]] || return 0
    local gui_identity
    gui_identity=$(gui_fingerprint "$gui_path") || return 0
    if [[ "$GUI_ACTION" == clean-preview ]]; then
        printf '%s\0%s\0' "$gui_path" "$gui_identity" >> "$GUI_WORK_DIR/clean-identities.bin"
        return 0
    fi
    [[ "$GUI_ACTION" == clean-run && ! -e "$GUI_WORK_DIR/clean-stopped" ]] || return 0
    local gui_index="" gui_rc=0
    gui_index=$(gui_selected_index "$gui_path") || gui_rc=$?
    [[ "$gui_rc" != 1 ]] || return 0 # Newly discovered/unselected paths never mutate.
    if [[ "$gui_rc" != 0 ]]; then
        printf '已停止：项目在确认后发生变化：%s\n' "$gui_path" >&3
        : > "$GUI_WORK_DIR/clean-stopped"
        return 0
    fi
    [[ ! -e "$GUI_WORK_DIR/result-$gui_index" ]] || return 0

    # Keep any family-specific final guard in its original dynamic scope.
    if [[ -n "${delete_guard:-}" ]]; then
        "$delete_guard" "$gui_path" || gui_rc=$?
    fi
    if [[ "$gui_rc" != 0 ]]; then
        printf '跳过：保护规则不再允许清理：%s\n' "$gui_path" >&3
        printf 'skipped\n' > "$GUI_WORK_DIR/result-$gui_index"
        if [[ "$gui_rc" -eq 124 || "$gui_rc" -ge 128 ]]; then : > "$GUI_WORK_DIR/clean-stopped"; fi
        return 0
    fi
    if [[ "${_MOLE_SAFE_CLEAN_BOUND_PATH:-}" == "$gui_path" ]]; then
        _mole_bound_path_matches "$gui_path" "$_MOLE_SAFE_CLEAN_EXPECTED_PARENT" \
            "$_MOLE_SAFE_CLEAN_EXPECTED_PARENT_ID" "$_MOLE_SAFE_CLEAN_EXPECTED_TARGET_ID" || gui_rc=$?
    fi
    if [[ "$gui_rc" != 0 ]] || ! _mole_snapshot_path_identity "$gui_path"; then
        printf '已停止：项目身份无法确认：%s\n' "$gui_path" >&3
        : > "$GUI_WORK_DIR/clean-stopped"
        return 0
    fi
    local gui_parent="$_MOLE_PATH_SNAPSHOT_PARENT" gui_parent_id="$_MOLE_PATH_SNAPSHOT_PARENT_ID" gui_target_id="$_MOLE_PATH_SNAPSHOT_TARGET_ID"
    if ! gui_selected_index "$gui_path" > /dev/null; then
        printf '已停止：项目或其父目录发生变化：%s\n' "$gui_path" >&3
        : > "$GUI_WORK_DIR/clean-stopped"
        return 0
    fi

    # Only this call leaves dry-run mode. The existing helper rechecks live
    # owners, open databases, whitelist, compiled models and bound identities.
    # Privileged paths use the upstream immutable-ancestor and identity guards.
    # A broad find/delete base never becomes a selectable target.
    local MOLE_DRY_RUN=0
    local MO_NO_OPLOG="${GUI_CLEAN_OPLOG:-1}"
    gui_rc=0
    if [[ "$gui_privileged" == 1 ]]; then
        safe_sudo_remove "$gui_path" "$gui_size" "${_MOLE_CLEAN_SECTION_DEADLINE:-}" \
            "$gui_parent" "$gui_parent_id" "$gui_target_id" || gui_rc=$?
    else
        safe_remove "$gui_path" true "$gui_size" "${_MOLE_CLEAN_SECTION_DEADLINE:-}" \
            "$gui_parent" "$gui_parent_id" "$gui_target_id" || gui_rc=$?
    fi
    if [[ "$gui_rc" -eq 0 && ! -e "$gui_path" && ! -L "$gui_path" ]]; then
        printf '已移除：%s\n' "$gui_path" >&3
        [[ "$gui_size" =~ ^[0-9]+$ ]] || gui_size=0
        printf 'removed %s\n' "$gui_size" > "$GUI_WORK_DIR/result-$gui_index"
    else
        printf '未移除：%s（保护规则或文件访问检查未通过，代码 %s）\n' "$gui_path" "$gui_rc" >&3
        printf 'failed\n' > "$GUI_WORK_DIR/result-$gui_index"
        if [[ "$gui_rc" -eq 124 || "$gui_rc" -ge 128 ]]; then : > "$GUI_WORK_DIR/clean-stopped"; fi
    fi
}

gui_run_selected_cleanup() {
    local gui_selection="${1:-}"
    shift || true
    gui_read_selection "$gui_selection"
    local gui_path
    # A stale selection is rejected before the first mutation, then rebound at
    # each selected sink again to cover changes while the read-only scan runs.
    for gui_path in "${GUI_SELECTED_PATHS[@]}"; do
        gui_selected_index "$gui_path" > /dev/null || { printf '清理清单已变化，请重新扫描：%s\n' "$gui_path" >&2; return 65; }
    done
    exec 3>&1
    GUI_CLEAN_OPLOG="${MO_NO_OPLOG:-0}"
    log_operation_session_start clean
    local gui_run_rc=0
    # The upstream dry-run summary counts all candidates. Keep it out of the
    # execution history and let only the authorized sinks log real removals.
    MO_NO_OPLOG=1 main "$@" > "$GUI_WORK_DIR/eligibility.log" 2>&1 || gui_run_rc=$?
    local gui_i gui_state gui_size gui_kb=0 gui_removed=0 gui_failed=0 gui_skipped=0
    for ((gui_i=0; gui_i<${#GUI_SELECTED_PATHS[@]}; gui_i++)); do
        gui_state="skipped"
        if [[ -f "$GUI_WORK_DIR/result-$gui_i" ]]; then
            read -r gui_state gui_size < "$GUI_WORK_DIR/result-$gui_i" || true
        else
            printf '跳过：当前扫描未再次确认可清理：%s\n' "${GUI_SELECTED_PATHS[gui_i]}"
        fi
        case "$gui_state" in
            removed)
                gui_removed=$((gui_removed+1))
                [[ "$gui_size" =~ ^[0-9]+$ ]] && gui_kb=$((gui_kb+gui_size))
                ;;
            failed) gui_failed=$((gui_failed+1)) ;;
            *) gui_skipped=$((gui_skipped+1)) ;;
        esac
    done
    log_operation_session_end clean "$gui_removed" "$gui_kb"
    printf '\n清理结果：已移除 %s 项，跳过 %s 项，失败 %s 项。\n' "$gui_removed" "$gui_skipped" "$gui_failed"
    printf '仅处理本次勾选的精确路径；新增候选和工具管理任务未执行。\n'
    if [[ "$gui_run_rc" != 0 ]]; then printf '资格复查未完整结束（代码 %s）。\n' "$gui_run_rc"; fi
    [[ "$gui_run_rc" == 0 && "$gui_failed" == 0 && "$gui_skipped" == 0 && ! -e "$GUI_WORK_DIR/clean-stopped" ]]
}
