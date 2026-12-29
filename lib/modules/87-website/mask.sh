# shellcheck shell=bash
# =============================================================================
#  87-website/mask.sh - hides secrets in text before it goes to the website:
#  every secret this tool keeps, and anything shaped like a password or token
# =============================================================================

# wb_secrets  - every secret on this server the tool knows, one per line
wb_secrets() {
    local a
    for a in $(dp_list_apps); do dp_env_values "$(dp_app_dir "$a")/.env"; done
    [[ -f $DB_CREDS ]] && awk 'length($3) >= 6 {print $3}' "$DB_CREDS"
    dp_env_values "$DB_ENV"
    dp_env_values "$DP_CFD_DIR/tunnel.env"
    for a in "$TG_CONF" "$DP_CF_CONF"; do
        [[ -f $a ]] && sed -nE 's/^(TG_TOKEN|CF_TOKEN)=(.{6,})$/\2/p' "$a"
    done
    if [[ -s $SB_KEY ]]; then head -n1 "$SB_KEY"; sb_key_show | head -n1; fi
    return 0
}

# wb_mask  - stdin -> stdout without secrets
wb_mask() {
    mask_values <(wb_secrets) | sed -E \
        -e 's#(://[^:/@[:space:]]*):[^@/[:space:]]+@#\1:***@#g' \
        -e 's#(Bearer[[:space:]]+)[A-Za-z0-9._~+/=-]+#\1***#gI' \
        -e "s#((password|passwd|secret|token|api[_-]?key)[\"']?[[:space:]]*[=:][[:space:]]*[\"']?)[^[:space:]\"'\&,;]+#\1***#gI"
}
