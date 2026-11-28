#!/usr/bin/env bash
# shellcheck shell=bash
# Production operations: backup sets with retention, offsite copies (rclone), restore points
# with rollback, health checks, notifications and cron jobs.
# Requires lib/common.sh (and lib/prereqs.sh for package installs) to be sourced first.

[[ -n "${_FSS_OPS_LOADED:-}" ]] && return 0
_FSS_OPS_LOADED=1

# --------------------------------------------------------------------------
# Per-bench settings, stored in <bench>/.frappe-ops.conf
# Values already in the environment win over the file (useful for cron and CI).
# --------------------------------------------------------------------------
OPS_KEYS=(BACKUP_DIR BACKUP_KEEP_DAYS BACKUP_KEEP_MIN BACKUP_WITH_FILES
	OFFSITE_REMOTE OFFSITE_KEEP_DAYS RESTORE_POINTS_KEEP NOTIFY_WEBHOOK)

ops_conf_path() { printf '%s/.frappe-ops.conf\n' "$1"; }

# ops_load_conf <bench>
# shellcheck disable=SC2034  # the settings are used by ops.sh
ops_load_conf() {
	local bench=$1 k conf
	local -A from_env=()
	for k in "${OPS_KEYS[@]}"; do
		[[ -n "${!k+x}" ]] && from_env[$k]=${!k}
	done
	BACKUP_DIR="$HOME/frappe-backups/$(basename "$bench")"
	BACKUP_KEEP_DAYS=14
	BACKUP_KEEP_MIN=7
	BACKUP_WITH_FILES=1
	OFFSITE_REMOTE=''
	OFFSITE_KEEP_DAYS=30
	RESTORE_POINTS_KEEP=3
	NOTIFY_WEBHOOK=''
	conf=$(ops_conf_path "$bench")
	# shellcheck disable=SC1090
	[[ -f "$conf" ]] && . "$conf"
	for k in "${!from_env[@]}"; do printf -v "$k" '%s' "${from_env[$k]}"; done
	return 0
}

# ops_save_conf <bench>
ops_save_conf() {
	local bench=$1 conf k
	conf=$(ops_conf_path "$bench")
	{
		echo "# Written by Frappe-Setup-Scripts (ops.sh). Safe to edit."
		for k in "${OPS_KEYS[@]}"; do printf '%s=%q\n' "$k" "${!k}"; done
	} >"$conf"
	chmod 600 "$conf"
	info "Saved settings to $conf"
}

# --------------------------------------------------------------------------
# Notifications (Slack, Discord, Mattermost, ntfy-style JSON webhooks)
# --------------------------------------------------------------------------
# ops_notify <level: ok|warn|fail> <message>
ops_notify() {
	local level=$1 msg=$2 payload
	[[ -n "${NOTIFY_WEBHOOK:-}" ]] || return 0
	msg="[$(hostname -s 2>/dev/null || echo frappe)] ${level^^}: $msg"
	payload=$(python3 -c 'import json,sys; m=sys.argv[1]; print(json.dumps({"text": m, "content": m}))' "$msg" 2>/dev/null) \
		|| payload="{\"text\": \"${msg//\"/\'}\"}"
	curl -fsS -m 20 -o /dev/null -H 'Content-Type: application/json' -d "$payload" "$NOTIFY_WEBHOOK" \
		|| warn "Could not send the notification to the webhook."
}

# --------------------------------------------------------------------------
# Site database access with the site's own credentials (no MariaDB root password needed)
# --------------------------------------------------------------------------
# site_db_info <bench> <site>: sets SDB_NAME SDB_USER SDB_PASS SDB_HOST SDB_PORT SDB_TYPE
site_db_info() {
	local bench=$1 site=$2 py out
	py="$bench/env/bin/python"
	[[ -x "$py" ]] || py=python3
	out=$("$py" - "$bench" "$site" <<'PY'
import json, os, shlex, sys
bench, site = sys.argv[1], sys.argv[2]
conf = {}
for p in (os.path.join(bench, "sites", "common_site_config.json"), os.path.join(bench, "sites", site, "site_config.json")):
    try:
        with open(p) as f:
            conf.update(json.load(f))
    except (OSError, ValueError):
        pass
vals = {
    "SDB_NAME": conf.get("db_name", ""),
    "SDB_USER": conf.get("db_user") or conf.get("db_name", ""),
    "SDB_PASS": conf.get("db_password", ""),
    "SDB_HOST": conf.get("db_host") or "127.0.0.1",
    "SDB_PORT": str(conf.get("db_port") or 3306),
    "SDB_TYPE": conf.get("db_type") or "mariadb",
}
print("\n".join(f"{k}={shlex.quote(str(v))}" for k, v in vals.items()))
PY
	) || return 1
	eval "$out"
	[[ -n "$SDB_NAME" ]]
}

# _site_sql <args...>: run the MariaDB client as the site user (after site_db_info).
_site_sql() {
	local cli=mysql
	command -v mariadb >/dev/null 2>&1 && cli=mariadb
	MYSQL_PWD="$SDB_PASS" "$cli" -u"$SDB_USER" -h"$SDB_HOST" -P"$SDB_PORT" "$@"
}

# site_db_reachable <bench> <site>
site_db_reachable() {
	site_db_info "$1" "$2" || return 1
	[[ "$SDB_TYPE" == mariadb ]] || return 1
	_site_sql -N -B -e 'SELECT 1' "$SDB_NAME" >/dev/null 2>&1
}

# site_db_load <bench> <site> <dump.sql[.gz]>: replace the site's database with a dump.
# Every table is dropped first so tables created by a newer version do not linger.
site_db_load() {
	local bench=$1 site=$2 dump=$3 sql='' name type
	site_db_info "$bench" "$site" || { error "Cannot read the database settings of $site."; return 1; }
	[[ "$SDB_TYPE" == mariadb ]] || { error "$site uses $SDB_TYPE; only MariaDB is supported here."; return 1; }
	[[ -f "$dump" ]] || { error "Dump not found: $dump"; return 1; }
	while IFS=$'\t' read -r name type; do
		[[ -n "$name" ]] || continue
		name=${name//\`/\`\`}
		if [[ "$type" == VIEW ]]; then sql+="DROP VIEW IF EXISTS \`$name\`;"
		else sql+="DROP TABLE IF EXISTS \`$name\`;"
		fi
	done < <(_site_sql -N -B -e 'SHOW FULL TABLES' "$SDB_NAME")
	if [[ -n "$sql" ]]; then
		_site_sql "$SDB_NAME" -e "SET FOREIGN_KEY_CHECKS=0; $sql SET FOREIGN_KEY_CHECKS=1;" || return 1
	fi
	info "Loading $(basename "$dump") into $site"
	# A dump can carry DEFINER=`root`@... on triggers and views; the site user may not create objects
	# for another user, so they are recreated as the site user.
	if [[ "$dump" == *.gz ]]; then
		gzip -dc "$dump" | strip_sql_definers | _site_sql "$SDB_NAME"
	else
		strip_sql_definers <"$dump" | _site_sql "$SDB_NAME"
	fi
}

# strip_sql_definers: remove DEFINER clauses from the version comments of a mysqldump (stdin to stdout).
# Only lines that start with a version comment are touched, never the data rows.
# shellcheck disable=SC2016  # the backticks are SQL, not shell
strip_sql_definers() {
	sed -E '/^\/\*!/{ s/\/\*!50017 DEFINER=`[^`]*`@`[^`]*`\*\/ ?//g; s/ DEFINER=`[^`]*`@`[^`]*`//g; }'
}

# --------------------------------------------------------------------------
# Backup sets
# A set is every file in a directory that shares a "YYYYMMDD_HHMMSS-<site>" prefix, as
# written by `bench backup --backup-path <dir>`.
# --------------------------------------------------------------------------
# ops_backup_site <bench> <site> <dest-dir> <with-files 0|1>
ops_backup_site() {
	local bench=$1 site=$2 dest=$3 files=$4
	local -a args=(--site "$site" backup --backup-path "$dest")
	((files)) && args+=(--with-files --compress)
	mkdir -p "$dest"
	chmod 700 "$dest"
	( cd "$bench" && run bench "${args[@]}" )
}

# backup_sets <dir>: list set prefixes (timestamp-site), newest first.
backup_sets() {
	local dir=$1
	[[ -d "$dir" ]] || return 0
	find "$dir" -maxdepth 1 -type f -name '*-database.sql*' -printf '%f\n' 2>/dev/null \
		| sed -E 's/-database\.sql(\.gz)?$//' | sort -ru
}

# backup_set_files <dir> <set>: every file of a set
backup_set_files() {
	local dir=$1 set=$2
	find "$dir" -maxdepth 1 -type f -name "$set-*" | sort
}

# backup_set_part <dir> <set> <database|files|private-files|site_config_backup>
backup_set_part() {
	local dir=$1 set=$2 part=$3 f
	for f in "$dir/$set-$part".*; do
		[[ -f "$f" ]] && { printf '%s\n' "$f"; return 0; }
	done
	return 1
}

# prune_backup_sets <dir> <keep-days> <keep-min>
# Removes sets older than <keep-days>, but always keeps the <keep-min> newest ones.
prune_backup_sets() {
	local dir=$1 days=$2 min=$3 cutoff set n=0 removed=0
	cutoff=$(date -d "-$days days" +%Y%m%d_%H%M%S)
	while read -r set; do
		[[ -n "$set" ]] || continue
		n=$((n + 1))
		((n <= min)) && continue
		[[ "${set%%-*}" < "$cutoff" ]] || continue
		backup_set_files "$dir" "$set" | xargs -r rm -f --
		removed=$((removed + 1))
	done < <(backup_sets "$dir")
	((removed)) && info "Removed $removed old backup set(s) from $dir (older than $days days, kept the newest $min)."
	return 0
}

# human_size <path...>
human_size() { du -shc "$@" 2>/dev/null | tail -1 | cut -f1; }

# newest_backup_age_hours <dir>: hours since the newest set in <dir>, or empty
newest_backup_age_hours() {
	local dir=$1 newest
	[[ -d "$dir" ]] || return 0
	newest=$(find "$dir" -maxdepth 2 -type f -name '*-database.sql*' -printf '%T@\n' 2>/dev/null | sort -rn | head -1)
	[[ -n "$newest" ]] || return 0
	echo $(( ($(date +%s) - ${newest%.*}) / 3600 ))
}

# --------------------------------------------------------------------------
# Offsite copies with rclone (S3-compatible storage, Backblaze, SFTP, Google Drive, ...)
# --------------------------------------------------------------------------
ensure_rclone() {
	command -v rclone >/dev/null 2>&1 && return 0
	header "Installing rclone"
	pkg_install rclone
	command -v rclone >/dev/null 2>&1 || die "rclone was not installed."
}

rclone_conf_file() {
	local f
	f=$(rclone config file 2>/dev/null | tail -1)
	[[ "$f" == /* ]] || f="$HOME/.config/rclone/rclone.conf"
	printf '%s\n' "$f"
}

# rclone_write_remote <name> <<'EOF' key = value lines EOF
# Replaces the [name] section of the rclone config (keys never show up in `ps`).
rclone_write_remote() {
	local name=$1 file body tmp
	body=$(cat)
	file=$(rclone_conf_file)
	mkdir -p "$(dirname "$file")"
	touch "$file"
	chmod 600 "$file"
	tmp=$(mktemp)
	awk -v s="[$name]" '
		/^\[.*\]$/ { skip = ($0 == s) }
		!skip { print }
	' "$file" >"$tmp"
	printf '\n[%s]\n%s\n' "$name" "$body" >>"$tmp"
	cat "$tmp" >"$file"
	rm -f "$tmp"
}

# offsite_target <site>: remote path for a site
offsite_target() { offsite_join "$OFFSITE_REMOTE" "$1"; }

# offsite_join <remote> <name>: "r:" + "x" -> "r:x", "r:dir" + "x" -> "r:dir/x"
offsite_join() {
	local r=${1%/}
	if [[ "$r" == *: ]]; then printf '%s%s\n' "$r" "$2"; else printf '%s/%s\n' "$r" "$2"; fi
}

# offsite_push <local-dir> <site>
offsite_push() {
	local dir=$1 site=$2 target
	[[ -n "${OFFSITE_REMOTE:-}" ]] || return 0
	target=$(offsite_target "$site")
	info "Copying backups of $site to $target"
	run rclone copy --transfers 2 --retries 5 --low-level-retries 10 "$dir" "$target"
}

# offsite_prune <site>: delete offsite files older than OFFSITE_KEEP_DAYS.
# Only called right after a successful upload, so the newest set is always there.
offsite_prune() {
	local site=$1
	[[ -n "${OFFSITE_REMOTE:-}" && "${OFFSITE_KEEP_DAYS:-0}" -gt 0 ]] || return 0
	run rclone delete --min-age "${OFFSITE_KEEP_DAYS}d" "$(offsite_target "$site")" || warn "Could not prune old offsite backups of $site."
}

# offsite_sets <site>: backup sets stored offsite, newest first
offsite_sets() {
	rclone lsf --files-only "$(offsite_target "$1")" 2>/dev/null \
		| grep -E -- '-database\.sql(\.gz)?$' | sed -E 's/-database\.sql(\.gz)?$//' | sort -ru
}

# offsite_fetch <site> <set> <dest-dir>
offsite_fetch() {
	local site=$1 set=$2 dest=$3
	mkdir -p "$dest"
	run rclone copy --include "$set-*" "$(offsite_target "$site")" "$dest"
}

# --------------------------------------------------------------------------
# Restore points: app commits + Python/Node versions + database dumps of every site,
# taken before an update so a failed update can be rolled back.
# --------------------------------------------------------------------------
restore_points_dir() { printf '%s/restore-points\n' "$BACKUP_DIR"; }

# bench_node_major <bench>: Node major version pinned in <bench>/.nvmrc, else the one on PATH.
bench_node_major() {
	local v=''
	[[ -s "$1/.nvmrc" ]] && v=$(tr -d '[:space:]' <"$1/.nvmrc")
	[[ -n "$v" ]] || v=$(node --version 2>/dev/null || true)
	v=${v#v}
	printf '%s\n' "${v%%.*}"
}

bench_python_version() {
	"$1/env/bin/python" -c 'import sys;print(f"{sys.version_info[0]}.{sys.version_info[1]}")' 2>/dev/null || echo ''
}

# restore_point_create <bench> <label>: prints the restore point directory on stdout.
restore_point_create() {
	local bench=$1 label=${2:-manual} root dir a s commit
	root=$(restore_points_dir)
	dir="$root/$(date +%Y%m%d_%H%M%S)-$label"
	mkdir -p "$dir/sites"
	chmod 700 "$root" "$dir"
	header "Creating a restore point"
	{
		for a in $(bench_apps "$bench"); do
			[[ -d "$bench/apps/$a/.git" ]] || continue
			commit=$(git -C "$bench/apps/$a" rev-parse HEAD)
			# Keep the commit reachable even if a later shallow fetch or gc would drop it.
			git -C "$bench/apps/$a" update-ref refs/frappe-ops/restore-point "$commit" 2>/dev/null || true
			printf '%s %s %s\n' "$a" "$(app_branch "$bench" "$a")" "$commit"
		done
	} >"$dir/apps.lock"
	bench_python_version "$bench" >"$dir/python.version"
	# The Node major the bench builds with: its .nvmrc, or (benches made by install.sh have none)
	# the node on PATH, so a rollback can undo an upgrade that switched Node.
	bench_node_major "$bench" >"$dir/nvmrc"
	[[ -s "$dir/nvmrc" ]] || rm -f "$dir/nvmrc"
	cp "$bench/sites/apps.txt" "$dir/apps.txt" 2>/dev/null || true
	for s in $(bench_sites "$bench"); do
		if ! site_db_reachable "$bench" "$s"; then
			warn "Cannot log in to the database of $s with its own credentials; the rollback could not restore it."
		fi
		ops_backup_site "$bench" "$s" "$dir/sites/$s" 0 >&2 || { error "Backup of $s failed."; return 1; }
	done
	printf '%s\n' "$dir" >"$root/LATEST"
	prune_restore_points
	success "Restore point: $dir ($(human_size "$dir"))"
	printf '%s\n' "$dir"
}

prune_restore_points() {
	local root keep=${RESTORE_POINTS_KEEP:-3} d n=0
	root=$(restore_points_dir)
	while read -r d; do
		[[ -n "$d" ]] || continue
		n=$((n + 1))
		((n > keep)) && rm -rf -- "${root:?}/$d"
	done < <(find "$root" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | sort -r)
	return 0
}

# list_restore_points: directory names, newest first
list_restore_points() {
	find "$(restore_points_dir)" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | sort -r
}

# bench_maintenance <bench> on|off
bench_maintenance() {
	local bench=$1 state=$2 v s
	[[ "$state" == on ]] && v=1 || v=0
	( cd "$bench" && bench set-config -g maintenance_mode "$v" >/dev/null 2>&1 && bench set-config -g pause_scheduler "$v" >/dev/null 2>&1 ) || true
	if [[ "$state" == off ]]; then
		for s in $(bench_sites "$bench"); do
			( cd "$bench" && bench --site "$s" set-maintenance-mode off >/dev/null 2>&1 ) || true
		done
	fi
}

# restore_point_rollback <bench> <restore-point-dir>
# Puts every app back on the recorded commit, restores Python/Node and every site's database.
restore_point_rollback() {
	local bench=$1 dir=$2 app branch commit d cur want_py have_py s dump failed=0
	local -a soft=()
	[[ -f "$dir/apps.lock" ]] || { error "Not a restore point: $dir"; return 1; }
	header "Rolling back to $(basename "$dir")"
	bench_maintenance "$bench" on

	while read -r app branch commit; do
		d="$bench/apps/$app"
		[[ -d "$d/.git" && -n "$commit" ]] || continue
		cur=$(git -C "$d" rev-parse HEAD 2>/dev/null || true)
		if [[ "$cur" == "$commit" && "$(app_branch "$bench" "$app")" == "$branch" ]]; then continue; fi
		info "$app: back to $branch @ ${commit:0:10}"
		if [[ "$branch" == HEAD ]]; then
			run git -C "$d" checkout -q --detach "$commit" || failed=1
		else
			run git -C "$d" checkout -q -B "$branch" "$commit" || failed=1
		fi
	done <"$dir/apps.lock"
	[[ -f "$dir/apps.txt" ]] && cp "$dir/apps.txt" "$bench/sites/apps.txt"

	local node_changed=0
	if [[ -s "$dir/nvmrc" && "$(bench_node_major "$bench")" != "$(tr -d '[:space:]' <"$dir/nvmrc")" ]]; then
		info "Node is $(bench_node_major "$bench"); going back to $(tr -d '[:space:]' <"$dir/nvmrc")"
		cp "$dir/nvmrc" "$bench/.nvmrc"
		node_changed=1
	fi
	use_node_for_bench "$bench"

	want_py=$(cat "$dir/python.version" 2>/dev/null || true)
	have_py=$(bench_python_version "$bench")
	if [[ -n "$want_py" && "$want_py" != "$have_py" ]]; then
		info "Python env is $have_py; going back to $want_py"
		install_uv
		( cd "$bench" && run bench migrate-env "$(install_python "$want_py")" ) || failed=1
	fi

	header "Reinstalling the previous requirements"
	( cd "$bench" && run bench setup requirements ) || { warn "bench setup requirements reported errors."; soft+=("bench setup requirements"); }

	for s in $(bench_sites "$bench"); do
		dump=$(backup_set_part "$dir/sites/$s" "$(backup_sets "$dir/sites/$s" | head -1)" database 2>/dev/null || true)
		if [[ -z "$dump" ]]; then warn "No database dump of $s in this restore point; leaving it as is."; continue; fi
		site_db_load "$bench" "$s" "$dump" || { error "Database restore of $s failed."; failed=1; }
	done

	header "Rebuilding assets"
	( cd "$bench" && run bench build ) || { warn "bench build failed."; soft+=("bench build"); }
	for s in $(bench_sites "$bench"); do ( cd "$bench" && bench --site "$s" clear-cache >/dev/null 2>&1 ) || true; done
	bench_maintenance "$bench" off
	if bench_is_production "$bench"; then
		if ((node_changed)) && declare -F reload_production >/dev/null; then
			# The socketio process runs the Node chosen when the supervisor config was written.
			reload_production "$bench" || warn "Could not regenerate the supervisor/nginx config."
		else
			( cd "$bench" && run bench restart ) || as_root supervisorctl restart all || true
		fi
	fi
	if ((failed)); then
		error "Rollback finished with errors (see above). Restore point kept at $dir"
		return 1
	fi
	success "Rolled back to $(basename "$dir"): app code and databases are restored."
	if ((${#soft[@]})); then
		warn "These steps failed and need a re-run once the cause (often the network) is fixed:"
		warn "  cd $bench && $(printf '%s && ' "${soft[@]}" | sed 's/ && $//')"
	fi
}

# --------------------------------------------------------------------------
# Health checks
# --------------------------------------------------------------------------
# site_responds <bench> <site>: 0 when /api/method/ping answers "pong"
site_responds() {
	local bench=$1 site=$2 port body
	if bench_is_production "$bench"; then
		body=$(curl -s -m 15 -H "Host: $site" "http://127.0.0.1/api/method/ping" 2>/dev/null || true)
		if [[ "$body" != *pong* ]]; then
			body=$(curl -sk -m 15 --resolve "$site:443:127.0.0.1" "https://$site/api/method/ping" 2>/dev/null || true)
		fi
	else
		port=$(grep -oE '"webserver_port"\s*:\s*[0-9]+' "$bench/sites/common_site_config.json" 2>/dev/null | grep -oE '[0-9]+$' || echo 8000)
		body=$(curl -s -m 15 -H "Host: $site" "http://127.0.0.1:${port:-8000}/api/method/ping" 2>/dev/null || true)
	fi
	[[ "$body" == *pong* ]]
}

# wait_site_responds <bench> <site> [seconds]
wait_site_responds() {
	local bench=$1 site=$2 secs=${3:-90} i
	for ((i = 0; i < secs; i += 5)); do
		site_responds "$bench" "$site" && return 0
		sleep 5
	done
	return 1
}

# cert_days_left <site>: days until the Let's Encrypt/nginx certificate of <site> expires
cert_days_left() {
	local site=$1 crt="/etc/letsencrypt/live/$1/fullchain.pem" end=''
	if [[ -r "$crt" ]]; then
		end=$(openssl x509 -enddate -noout -in "$crt" 2>/dev/null | cut -d= -f2)
	else
		end=$(echo | timeout 10 openssl s_client -servername "$site" -connect 127.0.0.1:443 2>/dev/null \
			| openssl x509 -enddate -noout 2>/dev/null | cut -d= -f2)
	fi
	[[ -n "$end" ]] || return 1
	echo $(( ($(date -d "$end" +%s) - $(date +%s)) / 86400 ))
}

# --------------------------------------------------------------------------
# Cron
# --------------------------------------------------------------------------
ensure_cron() {
	if ! command -v crontab >/dev/null 2>&1; then
		case "$OS_FAMILY" in
			debian) pkg_install cron ;;
			arch) pkg_install cronie ;;
		esac
	fi
	pgrep -x cron >/dev/null 2>&1 || pgrep -x crond >/dev/null 2>&1 && return 0
	if [[ "$OS_FAMILY" == arch ]]; then service_enable_start cronie crond || true
	else service_enable_start cron cron || true
	fi
}

# cron_set <tag> <schedule> <command>: add or replace a crontab line tagged "# frappe-ops:<tag>"
cron_set() {
	local tag=$1 sched=$2 cmd=$3
	{ crontab -l 2>/dev/null | grep -vF "# frappe-ops:$tag" || true; printf '%s %s # frappe-ops:%s\n' "$sched" "$cmd" "$tag"; } | crontab -
}

cron_remove() {
	local tag=$1
	{ crontab -l 2>/dev/null | grep -vF "# frappe-ops:$tag" || true; } | crontab -
}

cron_get() { crontab -l 2>/dev/null | grep -F "# frappe-ops:$1" | head -1 || true; }

# --------------------------------------------------------------------------
# Backup verification: are the newest backups complete, and do they restore?
# --------------------------------------------------------------------------
# backup_file_problem <file>: prints why a backup file is unreadable; returns 1 if it is.
backup_file_problem() {
	local f=$1
	[[ -f "$f" ]] || { echo "$(basename "$f") is missing"; return 1; }
	[[ -s "$f" ]] || { echo "$(basename "$f") is empty"; return 1; }
	case "$f" in
		*.gz|*.tgz) gzip -t "$f" 2>/dev/null || { echo "$(basename "$f") is not a valid gzip file (truncated or corrupt)"; return 1; } ;;
		*.tar) tar -tf "$f" >/dev/null 2>&1 || { echo "$(basename "$f") is not a valid tar archive"; return 1; } ;;
		*.json) python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$f" 2>/dev/null \
			|| { echo "$(basename "$f") is not valid JSON"; return 1; } ;;
	esac
	return 0
}

# _dump_has <dump> <fixed-string>: the (possibly gzipped) dump contains the string.
_dump_has() {
	if [[ "$1" == *.gz ]]; then { gzip -dc "$1" 2>/dev/null || true; } | grep -qF -- "$2"
	else grep -qF -- "$2" "$1"
	fi
}

_file_kb() { local s; s=$(stat -c %s "$1" 2>/dev/null || echo 0); echo $(( (s + 1023) / 1024 )); }

# verify_backup_set <dir> <set>: file checks of one backup set. Prints one line per problem
# and returns 1 when there is any. Size limits: VERIFY_MIN_DB_KB (default 20) and
# VERIFY_SHRINK_PCT (default 50: the dump may not be less than half of the previous one).
verify_backup_set() {
	local dir=$1 set=$2 f db prev pdb kb pkb bad=0 min=${VERIFY_MIN_DB_KB:-20} pct=${VERIFY_SHRINK_PCT:-50}
	db=$(backup_set_part "$dir" "$set" database) || { echo "$set has no database dump"; return 1; }
	while read -r f; do
		[[ -n "$f" ]] || continue
		backup_file_problem "$f" || bad=1
	done < <(backup_set_files "$dir" "$set")
	((bad)) && return 1
	kb=$(_file_kb "$db")
	if ((kb < min)); then echo "database dump is only ${kb} KB (expected at least ${min} KB)"; bad=1; fi
	if ! _dump_has "$db" 'CREATE TABLE'; then echo "database dump has no tables"; bad=1
	elif ! _dump_has "$db" 'tabDocType'; then echo "database dump has no tabDocType table (not a Frappe site?)"; bad=1
	fi
	prev=$(backup_sets "$dir" | grep -vxF -- "$set" | head -1 || true)
	if [[ -n "$prev" ]] && pdb=$(backup_set_part "$dir" "$prev" database); then
		pkb=$(_file_kb "$pdb")
		# Compare like with like: a .sql next to a .sql.gz says nothing.
		if [[ "${db##*.}" == "${pdb##*.}" ]] && ((pkb > min && kb * 100 < pkb * pct)); then
			echo "database dump shrank from ${pkb} KB to ${kb} KB since the previous backup"; bad=1
		fi
	fi
	((bad == 0))
}

# ops_db_root_password <bench>: the MariaDB root password for unattended jobs: DB_ROOT_PASSWORD,
# else the one saved by `ops.sh schedule` or generated by install.sh (~/.frappe-credentials/).
ops_db_root_password() {
	local name f line
	if [[ -n "${DB_ROOT_PASSWORD:-}" ]]; then printf '%s' "$DB_ROOT_PASSWORD"; return 0; fi
	name=$(basename "$1")
	for f in "$HOME/.frappe-credentials/$name-ops.txt" "$HOME/.frappe-credentials/$name.txt"; do
		[[ -r "$f" ]] || continue
		line=$(grep -m1 '^MariaDB root password: ' "$f" || true)
		[[ -n "$line" ]] && { printf '%s' "${line#MariaDB root password: }"; return 0; }
	done
	return 1
}

# ops_save_db_root_password <bench> <password>
ops_save_db_root_password() {
	local d="$HOME/.frappe-credentials" f
	f="$d/$(basename "$1")-ops.txt"
	mkdir -p "$d"; chmod 700 "$d"
	( umask 077; printf '# Used by the scheduled restore test of ops.sh (verify). Delete to stop it.\nMariaDB root password: %s\n' "$2" >"$f" )
	info "Saved the MariaDB root password for the restore test in $f (mode 600)."
}

# Throwaway sites are named like this, so leftovers of an interrupted run can be found.
RESTORE_TEST_PREFIX=fss-verify-
_RT_SITE='' _RT_PW='' _RT_BENCH=''

# restore_test_drop <bench> <site> <root-password>: remove a throwaway site, also half-made ones.
restore_test_drop() {
	local bench=$1 site=$2 pw=$3 arch
	[[ "$site" == "$RESTORE_TEST_PREFIX"* && -n "$site" ]] || return 1
	arch=$(mktemp -d)
	if ! ( cd "$bench" && bench drop-site "$site" --db-root-password "$pw" --force --no-backup --archived-sites-path "$arch" ) >/dev/null 2>&1; then
		# drop-site needs a working site; clean up by hand when new-site stopped half-way.
		if site_db_info "$bench" "$site" 2>/dev/null && [[ "$SDB_NAME" =~ ^[A-Za-z0-9_]+$ ]]; then
			MYSQL_PWD="$pw" "$(command -v mariadb || command -v mysql)" -uroot -h"$SDB_HOST" -P"$SDB_PORT" \
				-e "DROP DATABASE IF EXISTS \`$SDB_NAME\`; DROP USER IF EXISTS '$SDB_NAME'@'localhost'; DROP USER IF EXISTS '$SDB_NAME'@'%';" >/dev/null 2>&1 || true
		fi
		rm -rf -- "${bench:?}/sites/$site"
	fi
	rm -rf -- "$arch"
	[[ ! -e "$bench/sites/$site" ]]
}

# restore_test_cleanup: exit hook, so an interrupted test does not leave its site behind.
restore_test_cleanup() {
	[[ -n "$_RT_SITE" ]] || return 0
	restore_test_drop "$_RT_BENCH" "$_RT_SITE" "$_RT_PW" || warn "Could not remove the test site $_RT_SITE; remove it with: bench drop-site $_RT_SITE"
	_RT_SITE=''
}

# restore_test_leftovers <bench>: throwaway sites left by an interrupted run
restore_test_leftovers() { bench_sites "$1" | grep -E "^$RESTORE_TEST_PREFIX" || true; }

_table_count() { _site_sql -N -B -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='$SDB_NAME'" 2>/dev/null || echo 0; }

# restore_test <bench> <source-site> <dir> <set> <root-password>
# Restores the set into a new throwaway site (scheduler paused, emails muted, maintenance mode on),
# checks that Frappe can read it, and drops it again. Prints problems; returns 1 on failure.
restore_test() {
	local bench=$1 src=$2 dir=$3 set=$4 pw=$5 site db pub priv need free live=0 got doctypes
	local -a args=()
	db=$(backup_set_part "$dir" "$set" database) || { echo "no database dump in $set"; return 1; }
	pub=$(backup_set_part "$dir" "$set" files || true)
	priv=$(backup_set_part "$dir" "$set" private-files || true)
	# Room for the unpacked database (about 6x the gzipped dump) and the files.
	need=$(( $(_file_kb "$db") * 6 + $( [[ -n "$pub" ]] && _file_kb "$pub" || echo 0) * 2 + $( [[ -n "$priv" ]] && _file_kb "$priv" || echo 0) * 2 + 102400 ))
	free=$(df -Pk "$bench" | awk 'NR == 2 { print $4 }')
	if ((free < need)); then echo "not enough free disk for a test restore (need $((need / 1024)) MB, have $((free / 1024)) MB)"; return 1; fi
	if site_db_info "$bench" "$src" 2>/dev/null && [[ "$SDB_TYPE" == mariadb ]]; then live=$(_table_count); fi

	site="$RESTORE_TEST_PREFIX$(date +%Y%m%d%H%M%S)-$$.localhost"
	_RT_SITE=$site _RT_PW=$pw _RT_BENCH=$bench
	mask_secret "$pw"
	info "Test restore of $set into the throwaway site $site"
	if ! ( cd "$bench" && run bench new-site "$site" --db-root-password "$pw" --admin-password "$(gen_password 24)" ) >&2; then
		echo "could not create a throwaway site (bench new-site failed)"; restore_test_cleanup; return 1
	fi
	# Restored data must never send emails or run jobs, and nobody should reach the site.
	local k
	for k in pause_scheduler mute_emails maintenance_mode; do
		( cd "$bench" && bench --site "$site" set-config -p "$k" 1 ) >/dev/null 2>&1 || true
	done
	args=(--site "$site" restore "$db")
	[[ -n "$pub" ]] && args+=(--with-public-files "$pub")
	[[ -n "$priv" ]] && args+=(--with-private-files "$priv")
	if ! ( cd "$bench" && run bench "${args[@]}" --db-root-password "$pw" --force ) >&2; then
		echo "bench restore of $set failed"; restore_test_cleanup; return 1
	fi
	local bad=0
	if site_db_info "$bench" "$site"; then
		got=$(_table_count)
		doctypes=$(_site_sql -N -B -e 'SELECT COUNT(*) FROM tabDocType' "$SDB_NAME" 2>/dev/null || echo 0)
		if ((doctypes == 0)); then echo "the restored database has no DocTypes"; bad=1; fi
		# The live site may have gained tables since the backup, but not 10% of them.
		if ((live > 0 && got * 10 < live * 9)); then echo "the restored database has $got tables, the live site $live"; bad=1; fi
		info "Restored: $got tables, $doctypes DocTypes (live site: $live tables)"
	else
		echo "cannot read the database settings of the test site"; bad=1
	fi
	if ! ( cd "$bench" && bench --site "$site" list-apps ) >/dev/null 2>&1; then echo "Frappe cannot read the restored site (bench list-apps failed)"; bad=1; fi
	restore_test_cleanup
	((bad == 0))
}

# --------------------------------------------------------------------------
# Upstream updates: which apps have new commits on the branch they follow?
# --------------------------------------------------------------------------
# app_new_commits <bench> <app>: prints "<app> <branch> <count> <upstream-sha>" when the app's
# remote branch has commits the app does not; nothing when it is up to date or not tracked.
# Only FETCH_HEAD changes in the app's repository.
app_new_commits() {
	local d="$1/apps/$2" branch remote sha n
	[[ -d "$d/.git" || -f "$d/.git" ]] || return 0
	branch=$(git -C "$d" rev-parse --abbrev-ref HEAD 2>/dev/null || true)
	[[ -n "$branch" && "$branch" != HEAD ]] || return 0
	remote=$(git -C "$d" config "branch.$branch.remote" 2>/dev/null || true)
	if [[ -z "$remote" ]]; then
		if git -C "$d" remote get-url upstream >/dev/null 2>&1; then remote=upstream; else remote=origin; fi
	fi
	git -C "$d" remote get-url "$remote" >/dev/null 2>&1 || return 0
	GIT_TERMINAL_PROMPT=0 timeout 120 git -C "$d" fetch -q --no-tags "$remote" "$branch" 2>/dev/null || return 2
	sha=$(git -C "$d" rev-parse FETCH_HEAD 2>/dev/null) || return 2
	n=$(git -C "$d" rev-list --count "HEAD..$sha" 2>/dev/null || echo '?')
	[[ "$n" == 0 ]] && return 0
	printf '%s %s %s %s\n' "$2" "$branch" "$n" "$sha"
}

# bench_new_commits <bench>: app_new_commits for every app; apps that could not be checked are
# listed as "<app> <branch> ? -" so the caller can warn about them.
bench_new_commits() {
	local bench=$1 a rc
	for a in $(bench_apps "$bench"); do
		rc=0
		app_new_commits "$bench" "$a" || rc=$?
		((rc == 2)) && printf '%s %s ? -\n' "$a" "$(app_branch "$bench" "$a")"
	done
	return 0
}

# --------------------------------------------------------------------------
# Weekly schedules
# --------------------------------------------------------------------------
# weekly_cron <day> <HH:MM>: cron fields for a weekly job; day is sun..sat, 0-7, or "daily".
weekly_cron() {
	local day=${1,,} when=$2 dow hh mm
	[[ "$when" =~ ^([01]?[0-9]|2[0-3]):([0-5][0-9])$ ]] || return 1
	hh=$((10#${when%%:*})); mm=$((10#${when##*:}))
	case "$day" in
		daily|'*') dow='*' ;;
		sun*|0|7) dow=0 ;; mon*|1) dow=1 ;; tue*|2) dow=2 ;; wed*|3) dow=3 ;;
		thu*|4) dow=4 ;; fri*|5) dow=5 ;; sat*|6) dow=6 ;;
		*) return 1 ;;
	esac
	printf '%s %s * * %s\n' "$mm" "$hh" "$dow"
}

# when_cron <"day HH:MM" | "HH:MM"> [default-day]
when_cron() {
	local spec=$1 day=${2:-daily}
	[[ "$spec" == *' '* ]] && { day=${spec%% *}; spec=${spec##* }; }
	weekly_cron "$day" "$spec"
}

# cron_day_time <crontab line>: "sun 04:30" for an existing weekly line (to offer it as default)
cron_day_time() {
	local -a f days=(sun mon tue wed thu fri sat sun)
	read -ra f <<<"$1"
	local d=daily
	[[ "${f[4]}" =~ ^[0-7]$ ]] && d=${days[${f[4]}]}
	printf '%s %02d:%02d\n' "$d" "$((10#${f[1]}))" "$((10#${f[0]}))"
}

# notify_once <state-file> <key> <level> <message>: send the alert only when <key> differs from
# the one sent last time (the same pending updates or the same broken backup are told once).
notify_once() {
	local state=$1 key=$2 prev=''
	[[ -f "$state" ]] && prev=$(cat "$state")
	[[ "$key" == "$prev" ]] && return 0
	ops_notify "$3" "$4"
	mkdir -p "$(dirname "$state")"
	printf '%s\n' "$key" >"$state"
}
