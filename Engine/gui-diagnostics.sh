#!/bin/bash
# Transport the upstream diagnosis offer; detachment still uses its implementation.
gui_offer_detach() {
    local image mount identity
    while IFS=$'\t' read -r image mount; do
        [[ -n "$image" && -n "$mount" ]] || continue
        identity=$(gui_fingerprint "$mount") || continue
        printf '%s\0%s\0%s\0' "$image" "$mount" "$image"$'\t'"$identity" >> "$GUI_DETACH_FILE"
        printf 'Mounted image: %s → %s\n' "$(mole_terminal_safe_text "$image")" "$(mole_terminal_safe_text "$mount")"
    done <<< "$1"
}

gui_detach_images() {
    gui_read_selection "$1"
    local info pairs candidates image mount identity i found selected=""
    # Do not accept a stale preview or a mount now occupied by another image.
    info=$(run_with_timeout 8 hdiutil info) || return 1
    pairs=$(opt_diag_parse_image_mount_pairs "$info")
    candidates=$(opt_diag_collect_detach_candidates "$pairs")
    for ((i=0; i<${#GUI_SELECTED_PATHS[@]}; i++)); do
        found=0
        while IFS=$'\t' read -r image mount; do
            [[ "$mount" == "${GUI_SELECTED_PATHS[i]}" ]] || continue
            identity=$(gui_fingerprint "$mount") || return 65
            [[ "$image"$'\t'"$identity" == "${GUI_SELECTED_IDENTITIES[i]}" ]] || return 65
            selected+="$image"$'\t'"$mount"$'\n'
            found=1
            break
        done <<< "$candidates"
        [[ $found == 1 ]] || { printf 'Mounted image changed or is protected. Run diagnosis again.\n' >&2; return 65; }
    done
    opt_diag_detach_candidates "$selected"
    # The CLI reports individual failures in text but returns success. Preserve
    # its report and also give the GUI a failed outcome if a target remains.
    info=$(run_with_timeout 8 hdiutil info) || return 1
    pairs=$(opt_diag_parse_image_mount_pairs "$info")
    while IFS=$'\t' read -r image mount; do
        for ((i=0; i<${#GUI_SELECTED_PATHS[@]}; i++)); do
            [[ "$mount" != "${GUI_SELECTED_PATHS[i]}" ]] || return 1
        done
    done <<< "$pairs"
}
