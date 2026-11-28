#!/usr/bin/env bash
# Remove a Frappe bench from this machine, cleanly: a final backup of every site, then the sites'
# databases and database users, the bench's supervisor programs and nginx config, its cron jobs,
# Let's Encrypt certificates, /etc/hosts entries, installer state, and the bench directory itself.
# Backups are kept unless you ask otherwise. Nothing is removed before you confirm by typing the
# bench's name.
#
# Usage: ./remove-bench.sh [options] [bench-path]
#   --bench PATH        the bench to remove (asked when there are several)
#   --no-backup         skip the final backup of every site
#   --delete-backups    also delete the bench's backups and restore points (~/frappe-backups/<bench>)
#   --keep-certs        keep the sites' Let's Encrypt certificates
#   --dry-run           only show what would be removed
#   --yes --confirm NAME   do not ask anything; NAME must be the bench's directory name
# DB_ROOT_PASSWORD (environment) is the MariaDB root password, used to drop the databases.

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/prereqs.sh
. "$SCRIPT_DIR/lib/prereqs.sh"
# shellcheck source=lib/ops.sh
. "$SCRIPT_DIR/lib/ops.sh"
# shellcheck source=lib/unattended.sh
. "$SCRIPT_DIR/lib/unattended.sh"
strict_mode
FSS_ARGS="$*"
ui_parse_flags "$@"; set -- "${FSS_REST_ARGS[@]}"

usage() { sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; echo; ui_flags_help; }

DO_BACKUP=1 DELETE_BACKUPS=0 KEEP_CERTS=0 DRY_RUN=0 CONFIRM_ARG=''
_need_value() { [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || die "$1 needs a value (see --help)."; }
while (($#)); do
	case "$1" in
		--bench) _need_value "$@"; BENCH_PATH=$2; shift ;;
		--no-backup) DO_BACKUP=0 ;;
		--delete-backups) DELETE_BACKUPS=1 ;;
		--keep-certs) KEEP_CERTS=1 ;;
		--dry-run) DRY_RUN=1 ;;
		--confirm) _need_value "$@"; CONFIRM_ARG=$2; shift ;;
		-y|--yes|--non-interactive) export ASSUME_DEFAULTS=1 ;;
		-h|--help) usage; exit 0 ;;
		-*) die "Unknown option: $1 (see --help)" ;;
		*) BENCH_PATH=$1 ;;
	esac
	shift
done
if [[ "${ASSUME_DEFAULTS:-0}" == 1 ]] && ((!DRY_RUN)); then
	[[ -n "${BENCH_PATH:-}" ]] || die "With --yes, name the bench with --bench PATH."
	[[ -n "$CONFIRM_ARG" ]] || die "With --yes, confirm with --confirm <bench name> (the directory name of the bench)."
fi

((DRY_RUN)) || setup_logging remove-bench
ui_set_title "Frappe Setup Scripts · Remove a bench"
header "Remove a bench"
is_root && die "Run this script as the user that owns the bench, not as root."
detect_os
load_runtime_env
select_bench BENCH
BENCH_NAME=$(basename "$BENCH")
ops_load_conf "$BENCH"
PROD=0; bench_is_production "$BENCH" && PROD=1
[[ -O "$BENCH" ]] || die "$BENCH belongs to $(stat -c %U "$BENCH"); run this script as that user."
# Never run anything from inside the directory that is about to disappear.
cd "$HOME"

mapfile -t SITES < <(bench_sites "$BENCH")

# --------------------------------------------------------------------------
# What there is to remove
# --------------------------------------------------------------------------
# Host names the bench serves (sites and custom domains); certificates and hosts entries use them.
NAMES=()
mapfile -t NAMES < <(mb_bench_names "$BENCH" | awk 'NF && !seen[$0]++')

# name_used_elsewhere <name>: another bench has a site or domain of that name (for example the new
# bench of a blue/green upgrade, which took over the old bench's sites and certificates).
name_used_elsewhere() {
	local o names
	while IFS= read -r o; do
		[[ -n "$o" ]] || continue
		names=$(mb_bench_names "$o")
		grep -qxF "$1" <<<"$names" && return 0
	done < <(mb_other_benches "$BENCH")
	return 1
}
SHARED_NAMES=()
CERTS=()
for n in "${NAMES[@]}"; do
	if name_used_elsewhere "$n"; then SHARED_NAMES+=("$n"); continue; fi
	[[ -d "/etc/letsencrypt/live/$n" ]] && CERTS+=("$n")
done

SUP_LINK=$(supervisor_conf_link "$BENCH_NAME")
NGINX_LINK=/etc/nginx/conf.d/$BENCH_NAME.conf
PROD_FILES=()
for f in "$SUP_LINK" "$NGINX_LINK"; do [[ -e "$f" || -L "$f" ]] && PROD_FILES+=("$f"); done

# Cron lines: the ones ops.sh tags with this bench, plus any other line that names the bench's path.
CRON_TAGGED=() CRON_OTHER=()
if command -v crontab >/dev/null 2>&1; then
	while IFS= read -r line; do
		[[ -z "$line" || "$line" == \#* ]] && continue
		if [[ "$line" =~ \#\ frappe-ops:[A-Za-z0-9_-]+:(.*)$ ]] && [[ "${BASH_REMATCH[1]}" == "$BENCH" ]]; then
			CRON_TAGGED+=("$line")
		# The path on its own, not as the start of another one (/home/x/bench-v16 is not /home/x/bench).
		elif [[ "$line" =~ (^|[^A-Za-z0-9._/-])"$BENCH"([^A-Za-z0-9._-]|$) ]]; then
			CRON_OTHER+=("$line")
		fi
	done < <(crontab -l 2>/dev/null || true)
fi

HOSTS_LINES=()
for n in "${NAMES[@]}"; do
	# Only exact "127.0.0.1 <site>" lines, as bench add-to-hosts writes them.
	[[ " ${SHARED_NAMES[*]} " == *" $n "* ]] && continue
	grep -qE "^127\.0\.0\.1[[:space:]]+${n//./\\.}[[:space:]]*$" /etc/hosts 2>/dev/null && HOSTS_LINES+=("$n")
done

STATE_FILES=()
for f in "$FSS_STATE_DIR/install-$BENCH_NAME".*; do [[ -e "$f" ]] && STATE_FILES+=("$f"); done
CRED_FILE="$HOME/.frappe-credentials/$BENCH_NAME.txt"

# Processes still running from the bench (bench start, its Redis, a stray worker), development only:
# supervisor stops the production ones.
# Only bench programs count (Redis, Python workers, node, honcho): a shell you started in the bench
# directory, or this script's own parents, are never touched.
bench_pids() {
	local p cwd me comm a ancestors=" "
	me=$(cd "$BENCH" && pwd -P)
	a=$$
	while [[ -n "$a" && "$a" != 0 && "$a" != 1 ]]; do
		ancestors+="$a "
		a=$(awk '{print $4}' "/proc/$a/stat" 2>/dev/null || true)
	done
	for p in /proc/[0-9]*; do
		p=${p#/proc/}
		[[ "$ancestors" == *" $p "* || "$p" == "$BASHPID" ]] && continue
		cwd=$(readlink "/proc/$p/cwd" 2>/dev/null) || continue
		[[ "$cwd" == "$me" || "$cwd" == "$me"/* ]] || continue
		comm=$(cat "/proc/$p/comm" 2>/dev/null || true)
		case "$comm" in
			redis-server|valkey-server|python*|node|honcho|bench|gunicorn*|frappe*|esbuild) printf '%s\n' "$p" ;;
		esac
	done
	return 0
}
mapfile -t PIDS < <(bench_pids)

OTHER_BENCHES=()
mapfile -t OTHER_BENCHES < <(mb_other_benches "$BENCH")
# Another bench writing its backups into the same folder (the new bench of a blue/green upgrade).
BACKUPS_SHARED=''
for o in "${OTHER_BENCHES[@]}"; do
	if [[ "$(sed -n 's/^BACKUP_DIR=//p' "$(ops_conf_path "$o")" 2>/dev/null | tail -1)" == "$(printf '%q' "$BACKUP_DIR")" ]]; then BACKUPS_SHARED=$o; fi
done
if ((DELETE_BACKUPS)) && [[ -n "$BACKUPS_SHARED" ]]; then
	warn "$BACKUP_DIR is also the backup folder of $BACKUPS_SHARED; it is kept."
	DELETE_BACKUPS=0
fi

plan=$(
	printf '   %-22s %s\n' "Bench" "$BENCH ($( ((PROD)) && echo production || echo development), $(du -sh "$BENCH" 2>/dev/null | cut -f1))"
	if ((${#SITES[@]})); then
		printf '   %-22s %s\n' "Sites" "${SITES[*]}"
		if ((DO_BACKUP)); then printf '   %-22s %s\n' "Final backup" "every site, with files, to $BACKUP_DIR"
		else printf '   %-22s %s\n' "Final backup" "none (--no-backup)"
		fi
		printf '   %-22s %s\n' "Databases" "dropped, with their database users"
	else
		printf '   %-22s %s\n' "Sites" "(none)"
	fi
	((${#PROD_FILES[@]})) && printf '   %-22s %s\n' "nginx / supervisor" "${PROD_FILES[*]}"
	((${#SHARED_NAMES[@]})) && printf '   %-22s %s\n' "Kept, used elsewhere" "${SHARED_NAMES[*]} (another bench serves these names: their certificates stay)"
	((${#CERTS[@]})) && printf '   %-22s %s\n' "Certificates" "${CERTS[*]}$( ((KEEP_CERTS)) && echo ' (kept: --keep-certs)')"
	((${#CRON_TAGGED[@]})) && printf '   %-22s %s\n' "Cron jobs" "${#CRON_TAGGED[@]} backup/health job(s) of this bench"
	((${#CRON_OTHER[@]})) && printf '   %-22s %s\n' "Other cron lines" "${#CRON_OTHER[@]} that mention $BENCH (asked)"
	((${#HOSTS_LINES[@]})) && printf '   %-22s %s\n' "/etc/hosts" "${HOSTS_LINES[*]}"
	((${#PIDS[@]})) && printf '   %-22s %s\n' "Running processes" "${#PIDS[@]} (bench start, Redis, ...): stopped"
	((${#STATE_FILES[@]})) && printf '   %-22s %s\n' "Installer state" "$FSS_STATE_DIR/install-$BENCH_NAME.*"
	[[ -f "$CRED_FILE" ]] && printf '   %-22s %s\n' "Saved passwords" "$CRED_FILE (asked; may hold the MariaDB root password)"
	if [[ -d "$BACKUP_DIR" ]]; then
		if ((DELETE_BACKUPS)); then printf '   %-22s %s\n' "Backups" "$BACKUP_DIR: deleted (--delete-backups)"
		else printf '   %-22s %s\n' "Backups" "$BACKUP_DIR: kept"
		fi
	fi
)
ui_details "This removes:"$'\n'"$plan"
if ((${#OTHER_BENCHES[@]})); then
	info "Other benches on this machine are not touched: ${OTHER_BENCHES[*]}"
fi
if ((DRY_RUN)); then
	success "Dry run: nothing was removed."
	exit 0
fi

# --------------------------------------------------------------------------
# Confirm
# --------------------------------------------------------------------------
if [[ "${ASSUME_DEFAULTS:-0}" == 1 ]]; then
	[[ "$CONFIRM_ARG" == "$BENCH_NAME" ]] || die "--confirm $CONFIRM_ARG does not match the bench name ($BENCH_NAME); nothing removed."
else
	warn "This cannot be undone (apart from restoring the backups)."
	ask confirm "Type the bench name ($BENCH_NAME) to remove it"
	[[ "$confirm" == "$BENCH_NAME" ]] || die "The name did not match; nothing removed."
fi
# sudo only when something outside the user's home has to go.
if ((${#PROD_FILES[@]} || ${#HOSTS_LINES[@]})) || ((${#CERTS[@]} && !KEEP_CERTS)); then ensure_sudo; fi

FAILED=()
step_failed() { warn "$1"; FAILED+=("$1"); }

# --------------------------------------------------------------------------
# 1. Final backup (stops here if it fails, before anything is removed)
# --------------------------------------------------------------------------
if ((DO_BACKUP && ${#SITES[@]})); then
	header "Final backup"
	ensure_bench_redis "$BENCH"
	for s in "${SITES[@]}"; do
		if ! ops_backup_site "$BENCH" "$s" "$BACKUP_DIR/$s" 1; then
			die "The backup of $s failed, so nothing was removed. Fix it, or run again with --no-backup."
		fi
		info "$s: $(backup_sets "$BACKUP_DIR/$s" | head -1)"
	done
	# The site configs hold the encryption keys needed to restore into another bench.
	for s in "${SITES[@]}"; do
		cp -p "$BENCH/sites/$s/site_config.json" "$BACKUP_DIR/$s/site_config-final.json" 2>/dev/null || true
	done
	cp -p "$BENCH/sites/common_site_config.json" "$BACKUP_DIR/common_site_config-final.json" 2>/dev/null || true
	success "Backed up ${#SITES[@]} site(s) to $BACKUP_DIR"
fi

# --------------------------------------------------------------------------
# 2. Databases
# --------------------------------------------------------------------------
# drop_site_db <site>: drop the database and user named in the site's config, as MariaDB root.
drop_site_db() {
	local site=$1 q_name q_user cli
	site_db_info "$BENCH" "$site" || { step_failed "Cannot read the database settings of $site; drop its database yourself."; return 0; }
	if [[ "$SDB_TYPE" != mariadb ]]; then
		step_failed "$site uses $SDB_TYPE; drop its database $SDB_NAME yourself."
		return 0
	fi
	cli=$(_mysql_cli)
	q_name=${SDB_NAME//\`/\`\`}
	q_user=${SDB_USER//\'/\'\'}
	info "Dropping database $SDB_NAME and user $SDB_USER"
	if MYSQL_PWD="$DB_ROOT_PW" "$cli" -uroot -h"$SDB_HOST" -P"$SDB_PORT" -e \
		"DROP DATABASE IF EXISTS \`$q_name\`; DROP USER IF EXISTS '$q_user'@'%'; DROP USER IF EXISTS '$q_user'@'localhost'; DROP USER IF EXISTS '$q_user'@'127.0.0.1'; FLUSH PRIVILEGES;"; then
		return 0
	fi
	step_failed "Could not drop the database of $site ($SDB_NAME on $SDB_HOST)."
}

if ((${#SITES[@]})); then
	header "Databases"
	DB_ROOT_PW=${DB_ROOT_PASSWORD:-}
	mask_secret "$DB_ROOT_PW"
	if [[ -z "$DB_ROOT_PW" ]] || ! mariadb_password_works "$DB_ROOT_PW"; then
		[[ "${ASSUME_DEFAULTS:-0}" == 1 ]] && die "Set DB_ROOT_PASSWORD to the MariaDB root password (needed to drop the databases); nothing removed yet apart from the backup."
		while true; do
			ask_secret DB_ROOT_PW "MariaDB root password" no
			mariadb_password_works "$DB_ROOT_PW" && break
			warn "That password did not work."
		done
	fi
	for s in "${SITES[@]}"; do drop_site_db "$s"; done
fi

# --------------------------------------------------------------------------
# 3. Services
# --------------------------------------------------------------------------
if ((${#PROD_FILES[@]})); then
	header "nginx and supervisor"
	if [[ -e "$SUP_LINK" || -L "$SUP_LINK" ]]; then
		run as_root rm -f "$SUP_LINK"
		# reread + update stops and forgets the bench's programs.
		run as_root supervisorctl reread || true
		run as_root supervisorctl update || step_failed "supervisorctl update failed; check 'sudo supervisorctl status'."
	fi
	if [[ -e "$NGINX_LINK" || -L "$NGINX_LINK" ]]; then
		run as_root rm -f "$NGINX_LINK"
		if pgrep -x nginx >/dev/null 2>&1; then nginx_apply || step_failed "nginx did not reload; check 'sudo nginx -t'."; fi
	fi
fi

if ((${#PIDS[@]})); then
	header "Running processes"
	mapfile -t PIDS < <(bench_pids)
	if ((${#PIDS[@]})); then
		info "Stopping ${#PIDS[@]} process(es) that run from $BENCH"
		kill "${PIDS[@]}" 2>/dev/null || true
		sleep 2
		mapfile -t PIDS < <(bench_pids)
		((${#PIDS[@]})) && { kill -9 "${PIDS[@]}" 2>/dev/null || true; }
	fi
fi
stop_bench_redis

# --------------------------------------------------------------------------
# 4. Certificates, cron, /etc/hosts
# --------------------------------------------------------------------------
if ((${#CERTS[@]} && !KEEP_CERTS)); then
	header "Certificates"
	for n in "${CERTS[@]}"; do
		if command -v certbot >/dev/null 2>&1; then
			run as_root certbot delete --non-interactive --cert-name "$n" || step_failed "certbot could not delete the certificate of $n."
		else
			step_failed "certbot is missing; the certificate in /etc/letsencrypt/live/$n stays."
		fi
	done
fi

if ((${#CRON_TAGGED[@]} + ${#CRON_OTHER[@]})); then
	header "Cron jobs"
	drop_other=0
	if ((${#CRON_OTHER[@]})); then
		ui_details "Other cron lines that mention $BENCH:"$'\n'"$(printf '   %s\n' "${CRON_OTHER[@]}")"
		ask_yes_no "Remove these lines too?" y && drop_other=1
	fi
	new_cron=$(crontab -l 2>/dev/null | while IFS= read -r line; do
		keep_line=1
		for l in "${CRON_TAGGED[@]}"; do [[ "$line" == "$l" ]] && keep_line=0; done
		if ((drop_other)); then for l in "${CRON_OTHER[@]}"; do [[ "$line" == "$l" ]] && keep_line=0; done; fi
		((keep_line)) && printf '%s\n' "$line"
	done || true)
	if [[ -n "$new_cron" ]]; then printf '%s\n' "$new_cron" | crontab -; else crontab -r 2>/dev/null || true; fi
	success "Removed $(( ${#CRON_TAGGED[@]} + drop_other * ${#CRON_OTHER[@]} )) cron line(s)."
fi

if ((${#HOSTS_LINES[@]})); then
	header "/etc/hosts"
	for n in "${HOSTS_LINES[@]}"; do
		run as_root sed -i -E "/^127\.0\.0\.1[[:space:]]+${n//./\\.}[[:space:]]*$/d" /etc/hosts || step_failed "Could not remove $n from /etc/hosts."
	done
fi

# --------------------------------------------------------------------------
# 5. Files
# --------------------------------------------------------------------------
header "Files"
# Some files (logs written by supervisor, assets built as root) may not belong to us.
if ! rm -rf -- "$BENCH" 2>/dev/null; then
	run as_root rm -rf -- "$BENCH" || step_failed "Could not delete $BENCH completely."
fi
[[ -e "$BENCH" ]] || success "Deleted $BENCH"
((${#STATE_FILES[@]})) && rm -f -- "${STATE_FILES[@]}"
if [[ -f "$CRED_FILE" ]]; then
	if ask_yes_no "Delete the saved passwords in $CRED_FILE? Keep them if they hold the MariaDB root password you still need." n; then
		rm -f -- "$CRED_FILE"
	else
		info "Kept $CRED_FILE"
	fi
fi
if ((DELETE_BACKUPS)) && [[ -d "$BACKUP_DIR" ]]; then
	rm -rf -- "$BACKUP_DIR" && success "Deleted the backups in $BACKUP_DIR"
fi

# The bench user's sudoers file (bench setup sudoers) and nginx's log format are shared by every
# production bench of this user; they go only with the last one.
production_bench_left() {
	local o
	while IFS= read -r o; do
		[[ -n "$o" ]] && bench_is_production "$o" && return 0
	done < <(find_benches)
	return 1
}
if ((PROD)) && ! production_bench_left; then
	sudoers=/etc/sudoers.d/$(id -un)
	if as_root test -f "$sudoers" && as_root grep -q 'supervisorctl\|nginx' "$sudoers" 2>/dev/null; then
		ask_yes_no "No production bench is left. Remove $sudoers (lets $(id -un) restart nginx/supervisor without a password)?" y \
			&& run as_root rm -f "$sudoers"
	fi
fi

# --------------------------------------------------------------------------
# Done
# --------------------------------------------------------------------------
box=("$(kv Removed "$BENCH")")
((${#SITES[@]})) && box+=("$(kv Sites "${SITES[*]}")")
if [[ -d "$BACKUP_DIR" ]]; then
	box+=("$(kv Backups "$BACKUP_DIR")")
	box+=("Restore a site into another bench with: ./ops.sh restore")
fi
((${#FAILED[@]})) && box+=("" "${C_YELLOW}Not done${C_RESET} (see above):" "${FAILED[@]/#/  }")
ui_box "Bench removed" "${box[@]}"
((${#FAILED[@]} == 0)) || exit 1
success "$BENCH_NAME is removed."
