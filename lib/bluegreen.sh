#!/usr/bin/env bash
# shellcheck shell=bash
# Blue/green upgrades (bluegreen-upgrade.sh): the pair file, copying configs, moving cron jobs.
# Requires lib/common.sh, lib/prereqs.sh (multibench) and lib/ops.sh.

[[ -n "${_FSS_BLUEGREEN_LOADED:-}" ]] && return 0
_FSS_BLUEGREEN_LOADED=1

# Each bench of a pair records the other in .frappe-bluegreen (BLUE=old, GREEN=new, STATE=...).
BG_FILE=.frappe-bluegreen
bg_get() { [[ -f "$1/$BG_FILE" ]] && sed -n "s/^$2=//p" "$1/$BG_FILE" | tail -1; return 0; }
bg_save() { # bg_save <bench> KEY=VALUE...
	local bgf=$1/$BG_FILE kv; shift
	for kv in "$@"; do
		[[ -f "$bgf" ]] && sed -i "/^${kv%%=*}=/d" "$bgf"
		printf '%s\n' "$kv" >>"$bgf"
	done
}

# Site settings that belong to the database of the old bench; the copy gets its own database.
SITE_SKIP_KEYS='db_name db_password db_user'
# Bench settings that the new bench keeps as bench init made them (its own ports and Redis).
# shellcheck disable=SC2034  # used by bluegreen-upgrade.sh
BENCH_SKIP_KEYS='webserver_port socketio_port file_watcher_port redis_cache redis_queue redis_socketio maintenance_mode pause_scheduler'

# copy_config <from.json> <to.json> <skip-keys>: copy every key except the skipped ones.
copy_config() {
	python3 -I - "$1" "$2" "$3" <<'PY'
import json, os, secrets, sys
src, dst, skip = sys.argv[1], sys.argv[2], set(sys.argv[3].split())
a = json.load(open(src))
b = json.load(open(dst)) if os.path.exists(dst) and os.path.getsize(dst) else {}
for k, v in a.items():
    if k not in skip:
        b[k] = v
mode = os.stat(dst).st_mode & 0o7777 if os.path.exists(dst) else 0o644
json.dump(b, open(dst + ".tmp", "w"), indent=1, sort_keys=True)
os.chmod(dst + ".tmp", mode)
os.replace(dst + ".tmp", dst)
PY
}

# new_site_config <old-site-config> <new-site-config>: the old site's settings with a new database.
new_site_config() {
	local src=$1 dst=$2
	mkdir -p "$(dirname "$dst")"
	if [[ ! -s "$dst" ]] || ! grep -q '"db_name"' "$dst"; then
		python3 -I - "$dst" <<'PY'
import json, secrets, sys
json.dump({"db_name": "_" + secrets.token_hex(8), "db_password": secrets.token_hex(12)}, open(sys.argv[1], "w"), indent=1)
PY
	fi
	copy_config "$src" "$dst" "$SITE_SKIP_KEYS"
}

# move_cron <from> <to>: point the ops.sh jobs of one bench at the other, with its settings.
move_cron() {
	local from=$1 to=$2 line out='' moved=0
	command -v crontab >/dev/null 2>&1 || return 0
	[[ -f "$(ops_conf_path "$from")" && ! -f "$(ops_conf_path "$to")" ]] && cp -p "$(ops_conf_path "$from")" "$(ops_conf_path "$to")"
	while IFS= read -r line; do
		if [[ "$line" =~ \#\ frappe-ops:[A-Za-z0-9_-]+:(.*)$ && "${BASH_REMATCH[1]}" == "$from" ]]; then
			line=${line//"$from"/"$to"}; moved=$((moved + 1))
		fi
		out+=$line$'\n'
	done < <(crontab -l 2>/dev/null || true)
	((moved)) || return 0
	printf '%s' "$out" | crontab -
	info "Moved $moved scheduled job(s) (backups, health checks) to $(basename "$to")."
}
