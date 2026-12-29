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

# wb_mask  - stdin -> stdout without secrets: the known ones, then what looks like one
wb_mask() {
    local name='(password|passwd|passphrase|secret|token|(api|access|private)[_-]?key|[_-]pass)(key|[_-][A-Za-z0-9_-]+)?'
    local is="${name}(\\\\*[\"'])?[[:space:]]*[=:][[:space:]]*"          # also inside JSON inside JSON: \"password\":
    mask_values <(wb_secrets) | sed -E \
        -e 's#(://[^:/@[:space:]]*):[^/[:space:]]+@#\1:***@#g' \
        -e 's#((Bearer|Basic)[[:space:]]+)[A-Za-z0-9._~+/=-]{6,}#\1***#gI' \
        -e "s#(${is}\\\\*\")([^\"\\\\]|\\\\[^\"])*#\\1***#gI" \
        -e "s#(${is}')[^']*#\\1***#gI" \
        -e "s#(${is})[^][:space:]\"'\\\\\&,;*][^[:space:]\"'\&,;]*#\\1***#gI" \
        -e "s#(password[[:space:]]+')[^']*#\\1***#gI" \
        -e 's#(--?(password|passwd|pass|token|secret)[[:space:]]+)[^[:space:]]+#\1***#gI' \
        -e 's#(gh[pousr]_|github_pat_)[A-Za-z0-9_]{20,}|tskey-[A-Za-z0-9-]+|[0-9]{8,10}:[A-Za-z0-9_-]{35,}#***#g'
}
