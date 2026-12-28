# shellcheck shell=bash
# =============================================================================
#  12-alerts/forecast.sh - disk-full forecast
#  Once a day the used bytes of each disk go into $STATE_DIR/disk-history
#  ("<YYYY-MM-DD> <mount> <used> <size>", 30 days kept). The growth per day is
#  the least-squares slope over the last 14 days; at least 3 days are needed.
# =============================================================================

AL_FC_KEEP=30               # days of samples kept
AL_FC_WINDOW=14             # days used for the slope
AL_FC_MIN_DAYS=3
AL_FC_MIN_GROWTH=1048576    # under 1 MB a day = not growing

_al_fc_file() { echo "${AL_DISK_HISTORY:-$STATE_DIR/disk-history}"; }

# _al_disk_bytes  - "<mount> <used bytes> <size bytes>" per disk
_al_disk_bytes() {
    df -PB1 -x tmpfs -x devtmpfs -x overlay -x squashfs -x efivarfs 2>/dev/null |
        awk 'NR > 1 {print $6, $3, $2}'
}

# al_disk_sample  - today's sample, once a day; drops samples older than 30 days
al_disk_sample() {
    local f today old m u s
    f=$(_al_fc_file); today=$(date +%F)
    [[ -f $f ]] && [[ $(tail -n1 "$f" | cut -d' ' -f1) == "$today" ]] && return 0
    mkdir -p "${f%/*}"
    old=$(date -d "-$AL_FC_KEEP days" +%F)
    if [[ -f $f ]]; then awk -v o="$old" '$1 >= o' "$f" >"$f.tmp" && mv -f "$f.tmp" "$f"; fi
    while read -r m u s; do
        [[ -n $m && $u =~ ^[0-9]+$ && $s =~ ^[0-9]+$ ]] && echo "$today $m $u $s" >>"$f"
    done < <(_al_disk_bytes)
    return 0
}

# al_forecast <mount>  - "few <days>" | "flat 0 <days>" | "grow <days left> <bytes a day>"
al_forecast() {
    local f from; f=$(_al_fc_file)
    from=$(date -d "-$(( AL_FC_WINDOW - 1 )) days" +%F)
    [[ -f $f ]] || { echo "few 0"; return; }
    # x = day number, y = used bytes; the newest sample gives used and size now
    awk -v m="$1" -v from="$from" -v minn="$AL_FC_MIN_DAYS" -v ming="$AL_FC_MIN_GROWTH" '
        $2 == m && $1 >= from {
            cmd = "date -d " $1 " +%s"; cmd | getline t; close(cmd)
            x = int(t / 86400)
            if (!(x in seen)) { seen[x] = 1; n++ }
            X[x] = x; Y[x] = $3                    # the last sample of a day wins
            if ($1 >= last) { last = $1; used = $3; size = $4 }
        }
        END {
            if (n < minn) { print "few", n + 0; exit }
            for (k in X) { sx += X[k]; sy += Y[k]; sxy += X[k] * Y[k]; sxx += X[k] * X[k] }
            d = n * sxx - sx * sx
            slope = (d == 0) ? 0 : (n * sxy - sx * sy) / d
            if (slope < ming) { print "flat 0", n; exit }
            printf "grow %d %d\n", int((size - used) / slope + 0.5), int(slope + 0.5)
        }' "$f"
}

# al_forecast_text <mount>  - for people: "full in ~41 days" | "not growing" | ...
al_forecast_text() {
    local st a _b
    read -r st a _b < <(al_forecast "$1")
    case $st in
        grow) echo "full in ~$a days" ;;
        flat) echo "not growing" ;;
        *)    echo "forecast after $AL_FC_MIN_DAYS days of data" ;;
    esac
}

# al_forecast_check  - sample, then a problem for each disk full within FORECAST_DAYS
al_forecast_check() {
    local m st d bpd
    al_disk_sample
    while read -r m _ _; do
        [[ -n $m ]] || continue
        read -r st d bpd < <(al_forecast "$m")
        [[ $st == grow ]] && (( d < FORECAST_DAYS )) &&
            alert_problem "disk-forecast-$m" "Disk $m will be full in about $d days (grows $(human_kb $(( bpd / 1024 )))/day). Free space: Disk Manager."
    done < <(_al_disk_bytes)
    return 0
}
