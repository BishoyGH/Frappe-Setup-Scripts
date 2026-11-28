#!/usr/bin/env bash
# Production operations for a Frappe bench:
#   backup    back up every site (database + files) with retention and an optional offsite copy
#   schedule  automatic backups and health checks (cron), offsite storage, alerts
#   restore   restore a site from a local or offsite backup (also from another server)
#   rollback  put the bench back to a restore point taken before an update
#   status    health check: services, workers, sites, scheduler, disk, backups, certificates
#   verify    check that the newest backups are complete and restore them into a throwaway site
#   updates   list apps with new upstream commits (and alert the webhook once per new commit)
#   auto-update  update the bench unattended when apps have new commits (for a maintenance window)
#   secure    firewall, fail2ban, swap, automatic security updates, MariaDB tuning
#   domain    add or remove a custom domain on a site (with HTTPS)
#   ssl       certificate expiry and automatic renewal
#
# Usage: ./ops.sh [command] [options]          (no command opens a menu)
#   ./ops.sh backup  [--site SITE] [--no-files] [--no-offsite]
#   ./ops.sh status  [--quiet] [--notify]      exit code 0 = ok, 1 = warnings, 2 = failures
#   ./ops.sh restore [--site SITE] [--yes]
#   ./ops.sh rollback [--yes]
#   ./ops.sh verify  [--site SITE] [--no-restore] [--notify]   exit code like status
#   ./ops.sh updates [--notify]    ./ops.sh auto-update [--always]
#   ./ops.sh schedule [--remove] [--verify-at 'sun 04:30' | --no-verify]
#                     [--updates none|notify|auto] [--update-at 'sun 03:00']
# Set BENCH_PATH to pick the bench without a prompt.

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/prereqs.sh
. "$SCRIPT_DIR/lib/prereqs.sh"
# shellcheck source=lib/ops.sh
. "$SCRIPT_DIR/lib/ops.sh"
strict_mode

usage() { sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; }

CMD=${1:-}
[[ $# -gt 0 ]] && shift
case "$CMD" in
	-h|--help|help) usage; exit 0 ;;
	''|backup|schedule|restore|rollback|status|verify|updates|auto-update|secure|domain|ssl) ;;
	*) usage; die "Unknown command: $CMD" ;;
esac

if is_root && [[ "$CMD" != secure ]]; then
	die "Run this script as the user that owns the bench, not as root (only 'secure' may run as root)."
fi
detect_os
load_runtime_env
command -v bench >/dev/null 2>&1 || [[ "$CMD" == secure ]] || die "bench is not installed for $(id -un). Run ./install.sh first."

QUIET=0
[[ "$CMD" == status && " $* " == *" --quiet "* ]] && QUIET=1
# Health checks run every few minutes from cron; only the other commands get a log file.
FSS_ARGS="$CMD $*"
[[ "$CMD" == status ]] || setup_logging ops
((QUIET)) || header "Frappe production operations"
select_bench BENCH
BENCH_NAME=$(basename "$BENCH")
ops_load_conf "$BENCH"
PROD=0; bench_is_production "$BENCH" && PROD=1

b() { with_bench "$BENCH" "$@"; }

DB_ROOT_PW=${DB_ROOT_PASSWORD:-}
get_db_root_pw() {
	[[ -n "$DB_ROOT_PW" ]] && mariadb_password_works "$DB_ROOT_PW" && return 0
	local pw
	while true; do
		ask_secret pw "MariaDB root password" no
		if mariadb_password_works "$pw"; then DB_ROOT_PW=$pw; return 0; fi
		warn "That password did not work."
		[[ "${ASSUME_DEFAULTS:-0}" == 1 ]] && die "Invalid DB_ROOT_PASSWORD."
	done
}

# real_sites: the bench's sites without the throwaway sites of a running backup check
real_sites() { bench_sites "$BENCH" | grep -vE "^$RESTORE_TEST_PREFIX" || true; }

# pick_site <varname> [prompt] [preset]
pick_site() {
	local __var=$1 __prompt=${2:-Which site?} __preset=${3:-} __s
	local -a sites=()
	mapfile -t sites < <(real_sites)
	((${#sites[@]})) || { warn "This bench has no sites yet."; return 1; }
	if [[ -n "$__preset" ]]; then
		[[ " ${sites[*]} " == *" $__preset "* ]] || die "No site named $__preset in $BENCH."
		__s=$__preset
	elif ((${#sites[@]} == 1)); then __s=${sites[0]}; info "Site: ${C_BOLD}$__s${C_RESET}"
	else choose __s "$__prompt" 1 "${sites[@]}"
	fi
	printf -v "$__var" '%s' "$__s"
}

# set_label <dir> <set>: "date time, size, parts" description of a backup set
set_label() {
	local dir=$1 set=$2 ts parts=() f
	ts=${set%%-*}
	for f in database files private-files; do backup_set_part "$dir" "$set" "$f" >/dev/null && parts+=("$f"); done
	printf '%s-%s-%s %s:%s, %s, %s' "${ts:0:4}" "${ts:4:2}" "${ts:6:2}" "${ts:9:2}" "${ts:11:2}" \
		"$(human_size "$dir/$set"-*)" "$(IFS=+; echo "${parts[*]}")"
}

# --------------------------------------------------------------------------
# backup
# --------------------------------------------------------------------------
cmd_backup() {
	local only='' files=$BACKUP_WITH_FILES offsite=1 s dest
	while (($#)); do
		case "$1" in
			--site) only=$2; shift ;;
			--no-files) files=0 ;;
			--no-offsite) offsite=0 ;;
			*) die "Unknown option for backup: $1" ;;
		esac
		shift
	done
	local -a sites=() failed=()
	if [[ -n "$only" ]]; then sites=("$only"); else mapfile -t sites < <(real_sites); fi
	((${#sites[@]})) || { warn "No sites to back up."; return 0; }
	if [[ -z "$OFFSITE_REMOTE" ]]; then offsite=0
	elif ((offsite)) && ! command -v rclone >/dev/null 2>&1; then
		warn "rclone is missing; skipping the offsite copy. Run ./ops.sh schedule to set it up again."
		offsite=0; failed+=("offsite (rclone missing)")
	fi
	mkdir -p "$BACKUP_DIR"; chmod 700 "$BACKUP_DIR"
	ensure_bench_redis "$BENCH"
	info "Backing up ${#sites[@]} site(s) to $BACKUP_DIR$( ((offsite)) && printf ' and %s' "$OFFSITE_REMOTE")"
	for s in "${sites[@]}"; do
		header "Backing up $s"
		dest="$BACKUP_DIR/$s"
		if ! ops_backup_site "$BENCH" "$s" "$dest" "$files"; then
			error "Backup of $s failed."
			failed+=("$s")
			continue
		fi
		info "Newest set: $(set_label "$dest" "$(backup_sets "$dest" | head -1)")"
		prune_backup_sets "$dest" "$BACKUP_KEEP_DAYS" "$BACKUP_KEEP_MIN"
		if ((offsite)); then
			if offsite_push "$dest" "$s"; then offsite_prune "$s"
			else error "Offsite copy of $s failed."; failed+=("$s (offsite)")
			fi
		fi
	done
	local free
	free=$(df -Ph "$BACKUP_DIR" | awk 'NR == 2 { print $4 " free (" $5 " used)" }')
	info "Backup disk: $free"
	if ((${#failed[@]})); then
		ops_notify fail "Backup of bench $BENCH_NAME failed for: ${failed[*]}"
		die "Backup failed for: ${failed[*]}"
	fi
	date +%s >"$BACKUP_DIR/.last-success"
	[[ "${NOTIFY_ON_SUCCESS:-0}" == 1 ]] && ops_notify ok "Backup of ${#sites[@]} site(s) on $BENCH_NAME finished."
	success "Backups finished."
}

# --------------------------------------------------------------------------
# offsite storage
# --------------------------------------------------------------------------
configure_offsite() {
	header "Offsite backup storage"
	ensure_rclone
	local kind base remote provider endpoint region key secret bucket prefix name
	name=$(printf '%s' "fo-$BENCH_NAME" | tr -c 'A-Za-z0-9_-' '-')
	choose kind "Where should backups be copied?" 1 \
		"s3|S3-compatible storage: AWS S3, Cloudflare R2, Backblaze B2, Wasabi, DO Spaces, MinIO" \
		"rclone|A remote you already set up with 'rclone config' (SFTP, Google Drive, ...)" \
		"none|Do not copy backups offsite"
	case "$kind" in
		none) OFFSITE_REMOTE=''; return 0 ;;
		s3)
			choose provider "Storage provider" 1 "AWS|Amazon S3" "Cloudflare|Cloudflare R2" "Other|Backblaze B2 (S3 API) or any other S3 service" \
				"Wasabi|Wasabi" "DigitalOcean|DigitalOcean Spaces" "Minio|MinIO (self-hosted)"
			endpoint=''
			if [[ "$provider" != AWS ]]; then
				ask endpoint "Endpoint URL (e.g. https://<account>.r2.cloudflarestorage.com, https://s3.<region>.backblazeb2.com)" "${S3_ENDPOINT:-}"
			fi
			case "$provider" in
				AWS) region=us-east-1 ;;
				Cloudflare) region=auto ;;
				*) region='' ;;
			esac
			ask_optional region "Region" "${S3_REGION:-$region}"
			ask key "Access key ID" "${S3_ACCESS_KEY_ID:-}"
			ask_secret secret "Secret access key" no S3_SECRET_ACCESS_KEY
			ask bucket "Bucket name (must already exist)" "${S3_BUCKET:-}"
			ask prefix "Folder inside the bucket" "frappe/$(hostname -s 2>/dev/null || echo server)/$BENCH_NAME"
			rclone_write_remote "$name" <<EOF
type = s3
provider = $provider
access_key_id = $key
secret_access_key = $secret
region = $region
endpoint = $endpoint
no_check_bucket = true
EOF
			remote="$name:$bucket/${prefix#/}"
			;;
		rclone)
			local -a remotes=()
			mapfile -t remotes < <(rclone listremotes 2>/dev/null | sed 's/:$//')
			((${#remotes[@]})) || { warn "No rclone remotes found. Create one with 'rclone config' first."; OFFSITE_REMOTE=''; return 1; }
			choose base "Which rclone remote?" 1 "${remotes[@]}"
			ask prefix "Folder on $base" "frappe/$(hostname -s 2>/dev/null || echo server)/$BENCH_NAME"
			remote="$base:$prefix"
			;;
	esac

	if ask_yes_no "Encrypt backups before they leave this server (rclone crypt)?" y; then
		local pw='' obscured keyfile
		ask_optional pw "Encryption password (leave empty to generate a strong one)" "${OFFSITE_CRYPT_PASSWORD:-}"
		[[ -n "$pw" ]] || pw=$(head -c 32 /dev/urandom | base64 | tr -d '/+=\n' | head -c 32)
		obscured=$(printf '%s' "$pw" | rclone obscure -)
		rclone_write_remote "$name-crypt" <<EOF
type = crypt
remote = $remote
password = $obscured
EOF
		remote="$name-crypt:"
		keyfile="$BACKUP_DIR/OFFSITE-ENCRYPTION-PASSWORD.txt"
		mkdir -p "$BACKUP_DIR"
		( umask 077; printf 'rclone crypt password for %s\n%s\n' "$remote" "$pw" >"$keyfile" )
		# Shown on the terminal only, so it does not end up in the log file.
		if { : >/dev/tty; } 2>/dev/null; then
			printf '%s!%s  Encryption password: %s%s%s\n' "$C_YELLOW$C_BOLD" "$C_RESET" "$C_BOLD" "$pw" "$C_RESET" >/dev/tty
		else
			warn "Encryption password: see $keyfile"
		fi
		warn "Store it in a password manager NOW. Without it the offsite backups cannot be restored on another server."
		warn "(A copy is in $keyfile, which is lost together with this server.)"
		pause
	fi

	info "Testing write access to $remote"
	if printf 'frappe-ops test %s\n' "$(date)" | rclone rcat "$(offsite_join "$remote" .frappe-ops-test)" && rclone deletefile "$(offsite_join "$remote" .frappe-ops-test)"; then
		success "Offsite storage works."
	else
		warn "Could not write to $remote."
		ask_yes_no "Keep this setting anyway?" n || { OFFSITE_REMOTE=''; return 1; }
	fi
	OFFSITE_REMOTE=$remote
	ask OFFSITE_KEEP_DAYS "Delete offsite backups older than (days, 0 = never)" "$OFFSITE_KEEP_DAYS"
}

# --------------------------------------------------------------------------
# schedule
# --------------------------------------------------------------------------
cron_cmd() {
	local sub=$1 log=$2
	printf 'cd %q && BENCH_PATH=%q ASSUME_DEFAULTS=1 NO_COLOR=1 flock -n %q bash ops.sh %s >>%q 2>&1' \
		"$SCRIPT_DIR" "$BENCH" "$BACKUP_DIR/.lock-${sub%% *}" "$sub" "$log"
}

# schedule_verify <at> <off>: weekly backup check with a test restore
schedule_verify() {
	local at=$1 off=$2 sched cur
	cur=$(cron_get "verify:$BENCH")
	if ((off)); then cron_remove "verify:$BENCH"; [[ -n "$cur" ]] && info "Removed the weekly backup check."; return 0; fi
	if [[ -z "$at" ]]; then
		ask_yes_no "Check every week that the newest backups restore (into a throwaway site that is dropped again)?" y \
			|| { cron_remove "verify:$BENCH"; return 0; }
		ask_when at "When" "$( [[ -n "$cur" ]] && cron_day_time "$cur" || echo 'sun 04:30')"
	fi
	sched=$(when_cron "$at" sun)
	schedule_root_password
	cron_set "verify:$BENCH" "$sched" "$(cron_cmd 'verify --notify' "$BACKUP_DIR/verify.log")"
	success "Backup check scheduled: $sched (log: $BACKUP_DIR/verify.log)"
	[[ -n "$NOTIFY_WEBHOOK" ]] || warn "No webhook set: broken backups only show in the log and in ./ops.sh status."
}

# schedule_updates <none|notify|auto|""> <at>: alert about new upstream commits, or install them
schedule_updates() {
	local mode=$1 at=$2 sched def=1 cur
	cur=$(cron_get "updates:$BENCH")
	[[ "$cur" == *auto-update* ]] && def=3
	[[ "$cur" == *'updates --notify'* ]] && def=2
	if [[ -z "$mode" ]]; then
		choose mode "App updates" "$def" \
			"none|Do not check for updates" \
			"notify|Alert the webhook when installed apps have new upstream commits (daily check)" \
			"auto|Install updates unattended in a weekly maintenance window (restore point + rollback)"
	fi
	case "$mode" in
		none) cron_remove "updates:$BENCH"; [[ -n "$cur" ]] && info "Removed the update job."; return 0 ;;
		notify)
			if [[ -z "$NOTIFY_WEBHOOK" ]]; then warn "Update alerts need a webhook URL; not scheduled."; return 0; fi
			[[ -n "$at" ]] || ask_when at "Check at" "daily 07:00"
			sched=$(when_cron "$at" daily)
			cron_set "updates:$BENCH" "$sched" "$(cron_cmd 'updates --notify' "$BACKUP_DIR/updates.log")"
			success "Update check scheduled: $sched. You get one alert per batch of new commits."
			;;
		auto)
			((PROD)) || warn "$BENCH is a development bench; unattended updates are meant for servers."
			[[ -n "$at" ]] || ask_when at "Maintenance window starts" "sun 03:00"
			sched=$(when_cron "$at" sun)
			cron_set "updates:$BENCH" "$sched" "$(cron_cmd auto-update "$BACKUP_DIR/update.log")"
			success "Unattended updates scheduled: $sched (only when apps have new commits; log: $BACKUP_DIR/update.log)"
			info "Each run takes a restore point first and rolls back if the update or the health check fails."
			[[ -n "$NOTIFY_WEBHOOK" ]] || warn "No webhook set: you will not hear about failed or rolled-back updates."
			;;
	esac
}

# ask_when <varname> <prompt> <default "day HH:MM">: a validated weekly (or daily) time
ask_when() {
	local __v=$1 __p=$2 __d=$3 __w
	while true; do
		ask __w "$__p (e.g. sun 04:30, or daily 03:00; server time $(date +%Z))" "$__d"
		when_cron "$__w" >/dev/null && break
		warn "Use a day (sun..sat or daily) and a 24-hour HH:MM time."
		[[ "${ASSUME_DEFAULTS:-0}" == 1 ]] && die "Invalid time: $__w"
	done
	printf -v "$__v" '%s' "$__w"
}

# schedule_root_password: make sure the weekly restore test can log in to MariaDB as root.
schedule_root_password() {
	local pw saved=''
	saved=$(DB_ROOT_PASSWORD='' ops_db_root_password "$BENCH" || true)
	if [[ -n "$saved" ]] && mariadb_password_works "$saved"; then
		[[ -z "${DB_ROOT_PASSWORD:-}" || "$DB_ROOT_PASSWORD" == "$saved" ]] && return 0
	fi
	if [[ -n "${DB_ROOT_PASSWORD:-}" ]] && mariadb_password_works "$DB_ROOT_PASSWORD"; then
		ops_save_db_root_password "$BENCH" "$DB_ROOT_PASSWORD"; return 0
	fi
	if [[ "${ASSUME_DEFAULTS:-0}" == 1 ]]; then
		warn "No working MariaDB root password (set DB_ROOT_PASSWORD): the weekly check only tests the files, not a restore."
		return 0
	fi
	info "The test restore creates and drops a database, which needs the MariaDB root password."
	if ask_yes_no "Save the MariaDB root password (mode 600, in ~/.frappe-credentials) for the weekly test restore?" y; then
		get_db_root_pw
		pw=$DB_ROOT_PW
		ops_save_db_root_password "$BENCH" "$pw"
	else
		warn "The weekly check will only test the backup files, not a restore."
	fi
}

cmd_schedule() {
	local remove=0 verify_at='' no_verify=0 updates='' update_at=''
	while (($#)); do
		case "$1" in
			--remove) remove=1 ;;
			--verify-at) verify_at=${2:-}; shift ;;
			--no-verify) no_verify=1 ;;
			--updates) updates=${2:-}; shift ;;
			--update-at) update_at=${2:-}; shift ;;
			*) die "Unknown option for schedule: $1" ;;
		esac
		shift
	done
	case "$updates" in ''|none|notify|auto) ;; *) die "--updates takes none, notify or auto." ;; esac
	[[ -z "$verify_at" ]] || when_cron "$verify_at" sun >/dev/null || die "Invalid --verify-at: $verify_at (e.g. 'sun 04:30')"
	[[ -z "$update_at" ]] || when_cron "$update_at" sun >/dev/null || die "Invalid --update-at: $update_at (e.g. 'sun 03:00')"
	header "Automatic backups and monitoring for $BENCH_NAME"
	local cur when freq hh mm sched tag
	cur=$(cron_get "backup:$BENCH")
	[[ -n "$cur" ]] && info "Current schedule: ${cur%% cd *}"
	if ((remove)); then
		for tag in backup status verify updates; do cron_remove "$tag:$BENCH"; done
		success "Removed the backup, health check, backup check and update jobs of $BENCH_NAME."
		return 0
	fi
	ask BACKUP_DIR "Local backup folder" "$BACKUP_DIR"
	ask BACKUP_KEEP_DAYS "Keep local backups for (days)" "$BACKUP_KEEP_DAYS"
	ask BACKUP_KEEP_MIN "Always keep at least this many recent backups per site" "$BACKUP_KEEP_MIN"
	if ask_yes_no "Include uploaded files (public + private) in scheduled backups?" "$( ((BACKUP_WITH_FILES)) && echo y || echo n)"; then
		BACKUP_WITH_FILES=1; else BACKUP_WITH_FILES=0
	fi
	choose freq "How often?" 1 "daily|once a day" "12h|every 12 hours" "6h|every 6 hours" "hourly|every hour (database only is recommended)"
	when=02:30
	if [[ "$freq" != hourly ]]; then
		while true; do
			ask when "At what time (HH:MM, server time $(date +%Z))" "$when"
			[[ "$when" =~ ^([01]?[0-9]|2[0-3]):([0-5][0-9])$ ]] && break
			warn "Use 24-hour HH:MM."
		done
	fi
	hh=$((10#${when%%:*})); mm=$((10#${when##*:}))
	case "$freq" in
		daily) sched="$mm $hh * * *" ;;
		12h) sched="$mm $((hh % 12)),$((hh % 12 + 12)) * * *" ;;
		6h) sched="$mm $((hh % 6)),$((hh % 6 + 6)),$((hh % 6 + 12)),$((hh % 6 + 18)) * * *" ;;
		hourly) sched="$mm * * * *" ;;
	esac

	if [[ -n "$OFFSITE_REMOTE" ]]; then
		info "Offsite copies go to $OFFSITE_REMOTE"
		ask_yes_no "Change the offsite storage?" n && { configure_offsite || true; }
	elif ask_yes_no "Also copy every backup offsite (S3, R2, B2, SFTP, ...)? Strongly recommended." y; then
		configure_offsite || true
	fi

	ask_optional NOTIFY_WEBHOOK "Webhook URL for alerts (Slack, Discord, Mattermost; empty = none)" "$NOTIFY_WEBHOOK"
	mkdir -p "$BACKUP_DIR"; chmod 700 "$BACKUP_DIR"
	ops_save_conf "$BENCH"

	ensure_cron
	cron_set "backup:$BENCH" "$sched" "$(cron_cmd backup "$BACKUP_DIR/backup.log")"
	success "Backups scheduled: $sched (log: $BACKUP_DIR/backup.log)"
	if [[ -n "$NOTIFY_WEBHOOK" ]] && ask_yes_no "Run a health check every 10 minutes and alert the webhook when something breaks or recovers?" y; then
		cron_set "status:$BENCH" "*/10 * * * *" "$(cron_cmd 'status --quiet --notify' "$BACKUP_DIR/health.log")"
		success "Health checks scheduled every 10 minutes."
		ops_notify ok "Alerts for bench $BENCH_NAME are set up."
	fi
	schedule_verify "$verify_at" "$no_verify"
	schedule_updates "$updates" "$update_at"
	if ask_yes_no "Run a backup now to test the setup?" y; then cmd_backup; fi
}

# --------------------------------------------------------------------------
# restore
# --------------------------------------------------------------------------
cmd_restore() {
	local preset='' yes=0
	while (($#)); do
		case "$1" in
			--site) preset=$2; shift ;;
			--yes) yes=1 ;;
			*) die "Unknown option for restore: $1" ;;
		esac
		shift
	done
	header "Restore a site"
	local site src from dir set db pub priv f
	pick_site site "Restore into which site? (create it first with manage-sites.sh if needed)" "$preset" || return 0
	local -a srcs=("local|a backup in $BACKUP_DIR")
	[[ -n "$OFFSITE_REMOTE" ]] && srcs+=("offsite|a backup in $OFFSITE_REMOTE")
	srcs+=("bench|a backup made by bench (sites/<site>/private/backups)" "path|a backup file somewhere else")
	choose src "Restore from" 1 "${srcs[@]}"

	case "$src" in
		local|offsite|bench)
			local -a from_opts=()
			if [[ "$src" == offsite ]]; then
				from_opts=("$site")
				while read -r f; do [[ -n "$f" && "$f" != "$site" ]] && from_opts+=("$f"); done \
					< <(rclone lsf --dirs-only "${OFFSITE_REMOTE%/}" 2>/dev/null | sed 's#/$##')
			else
				from_opts=("$site")
				local -a dirs=()
				if [[ "$src" == bench ]]; then dirs=("$BENCH"/sites/*/private/backups/); else dirs=("$BACKUP_DIR"/*/); fi
				for f in "${dirs[@]}"; do
					[[ -d "$f" ]] || continue
					f=${f%/}; [[ "$src" == bench ]] && f=${f%/private/backups}
					f=$(basename "$f")
					[[ "$f" == "$site" || "$f" == restore-points ]] || from_opts+=("$f")
				done
			fi
			[[ "${#from_opts[@]}" -gt 1 ]] && choose from "Backups of which site? (another site = copy it into $site)" 1 "${from_opts[@]}"
			from=${from:-$site}
			local -a sets=() opts=()
			case "$src" in
				local) dir="$BACKUP_DIR/$from"; mapfile -t sets < <(backup_sets "$dir") ;;
				bench) dir="$BENCH/sites/$from/private/backups"; mapfile -t sets < <(backup_sets "$dir") ;;
				offsite) dir="$BACKUP_DIR/$from"; mapfile -t sets < <(offsite_sets "$from") ;;
			esac
			((${#sets[@]})) || die "No backups found for $from."
			for set in "${sets[@]:0:15}"; do
				if [[ "$src" == offsite ]]; then opts+=("$set|${set:0:4}-${set:4:2}-${set:6:2} ${set:9:2}:${set:11:2}")
				else opts+=("$set|$(set_label "$dir" "$set")")
				fi
			done
			choose set "Which backup?" 1 "${opts[@]}"
			if [[ "$src" == offsite ]]; then
				info "Downloading $set from $OFFSITE_REMOTE"
				offsite_fetch "$from" "$set" "$dir"
			fi
			;;
		path)
			ask db "Path to the database backup (.sql or .sql.gz)"
			[[ -f "$db" ]] || die "File not found: $db"
			dir=$(cd "$(dirname "$db")" && pwd)
			set=$(basename "$db"); set=${set%-database.sql.gz}; set=${set%-database.sql}
			;;
	esac
	db=$(backup_set_part "$dir" "$set" database) || die "No database file in $set."
	pub=$(backup_set_part "$dir" "$set" files || true)
	priv=$(backup_set_part "$dir" "$set" private-files || true)

	local -a args=(--site "$site" restore "$db")
	[[ -n "$pub" ]] && ask_yes_no "Restore public files ($(basename "$pub"))?" y && args+=(--with-public-files "$pub")
	[[ -n "$priv" ]] && ask_yes_no "Restore private files ($(basename "$priv"))?" y && args+=(--with-private-files "$priv")

	warn "This replaces ALL data of $site with the backup $set."
	local def=n; ((yes)) && def=y
	ask_yes_no "Restore now?" "$def" || return 0
	if ask_yes_no "Back up the current state of $site first?" y; then
		ops_backup_site "$BENCH" "$site" "$BACKUP_DIR/$site" 1
	fi
	get_db_root_pw
	args+=(--db-root-password "$DB_ROOT_PW" --force)
	ensure_bench_redis "$BENCH"
	b "${args[@]}"

	# A backup from another server or site needs its encryption key, or saved passwords stay unreadable.
	local cfg old_key cur_key
	cfg=$(backup_set_part "$dir" "$set" site_config_backup || true)
	if [[ -n "$cfg" ]]; then
		old_key=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("encryption_key",""))' "$cfg" 2>/dev/null || true)
		cur_key=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("encryption_key",""))' "$BENCH/sites/$site/site_config.json" 2>/dev/null || true)
		if [[ -n "$old_key" && "$old_key" != "$cur_key" ]]; then
			warn "The backup was encrypted with a different encryption_key (another server or site)."
			if ask_yes_no "Use the backup's encryption_key for $site so saved passwords and API keys keep working?" y; then
				b --site "$site" set-config encryption_key "$old_key"
			fi
		fi
	fi
	b --site "$site" migrate
	b --site "$site" clear-cache
	((PROD)) && { b restart || true; }
	success "$site restored from $set."
}

# --------------------------------------------------------------------------
# rollback
# --------------------------------------------------------------------------
cmd_rollback() {
	local yes=0
	[[ " $* " == *" --yes "* ]] && yes=1
	header "Roll back to a restore point"
	local -a points=() opts=()
	mapfile -t points < <(list_restore_points)
	((${#points[@]})) || die "No restore points in $(restore_points_dir). update-bench.sh creates one before each update."
	local p rp app branch commit cur
	for p in "${points[@]}"; do opts+=("$p|$(human_size "$(restore_points_dir)/$p")"); done
	choose p "Which restore point?" 1 "${opts[@]}"
	rp="$(restore_points_dir)/$p"
	printf '\n   %-22s %-26s %s\n' APP "RESTORE POINT" NOW >&2
	while read -r app branch commit; do
		cur="$(app_branch "$BENCH" "$app") @ $(git -C "$BENCH/apps/$app" rev-parse --short=10 HEAD 2>/dev/null || echo '?')"
		printf '   %-22s %-26s %s\n' "$app" "$branch @ ${commit:0:10}" "$cur" >&2
	done <"$rp/apps.lock"
	echo >&2
	warn "Every site's database goes back to ${p%%-*}; data entered since then is lost."
	local def=n; ((yes)) && def=y
	ask_yes_no "Roll back now?" "$def" || return 0
	if ask_yes_no "Back up the current databases first (in case you need today's data)?" y; then
		local s
		for s in $(bench_sites "$BENCH"); do ops_backup_site "$BENCH" "$s" "$BACKUP_DIR/$s" 0; done
	fi
	ensure_bench_redis "$BENCH"
	restore_point_rollback "$BENCH" "$rp" || die "Rollback finished with errors."
}

# --------------------------------------------------------------------------
# status
# --------------------------------------------------------------------------
ST_LEVEL=0 ST_PROBLEMS=()
st() { # st <ok|warn|fail|info> <check> <detail>
	local lvl=$1 name=$2 detail=$3 mark color
	case "$lvl" in
		ok) mark='ok'; color=$C_GREEN ;;
		info) mark='--'; color=$C_DIM ;;
		warn) mark='WARN'; color=$C_YELLOW; ((ST_LEVEL < 1)) && ST_LEVEL=1; ST_PROBLEMS+=("$name: $detail") ;;
		fail) mark='FAIL'; color=$C_RED; ST_LEVEL=2; ST_PROBLEMS+=("$name: $detail") ;;
	esac
	if ((QUIET)) && [[ "$lvl" == ok || "$lvl" == info ]]; then return 0; fi
	printf '   %s%-5s%s %-28s %s\n' "$color$C_BOLD" "$mark" "$C_RESET" "$name" "$detail" >&2
}

cmd_status() {
	local notify=0 a
	for a in "$@"; do case "$a" in --notify) notify=1 ;; --quiet) ;; *) die "Unknown option for status: $a" ;; esac; done
	((QUIET)) || header "Health of $BENCH ($( ((PROD)) && echo production || echo development))"
	local -a sites=()
	mapfile -t sites < <(real_sites)

	# Database
	if ((${#sites[@]})) && site_db_reachable "$BENCH" "${sites[0]}"; then st ok MariaDB "reachable"
	elif (exec 3<>/dev/tcp/127.0.0.1/3306) 2>/dev/null; then st ok MariaDB "port 3306 open"
	else st fail MariaDB "not reachable on 127.0.0.1:3306"
	fi
	# Redis
	local conf port
	for conf in "$BENCH"/config/redis_*.conf; do
		[[ -f "$conf" ]] || continue
		port=$(awk '$1 == "port" { print $2; exit }' "$conf")
		[[ -n "$port" ]] || continue
		if redis_port_up "$port"; then st ok "$(basename "$conf" .conf)" "port $port"
		elif ((PROD)); then st fail "$(basename "$conf" .conf)" "not answering on port $port"
		else st info "$(basename "$conf" .conf)" "not running (starts with bench start)"
		fi
	done
	# Web server and workers
	if ((PROD)); then
		if pgrep -x nginx >/dev/null 2>&1; then st ok nginx running; else st fail nginx "not running"; fi
		local sv
		if sv=$(sudo -n supervisorctl status 2>/dev/null) || sv=$(supervisorctl status 2>/dev/null); then
			local total down
			total=$(grep -c "^$BENCH_NAME-" <<<"$sv" || true)
			down=$(grep "^$BENCH_NAME-" <<<"$sv" | grep -v RUNNING | awk '{print $1 " " $2}' | paste -sd, - || true)
			if [[ -z "$down" && "$total" -gt 0 ]]; then st ok "bench processes" "$total running"
			elif [[ "$total" -eq 0 ]]; then st fail "bench processes" "none found in supervisor"
			else st fail "bench processes" "not running: $down"
			fi
		elif pgrep -f supervisord >/dev/null 2>&1; then st info supervisor "running (no permission to list processes)"
		else st fail supervisor "not running"
		fi
	fi
	# Sites
	local s web_up=1 sched maint
	if ((!PROD)); then
		port=$(grep -oE '"webserver_port"\s*:\s*[0-9]+' "$BENCH/sites/common_site_config.json" 2>/dev/null | grep -oE '[0-9]+$' || echo 8000)
		(exec 3<>"/dev/tcp/127.0.0.1/${port:-8000}") 2>/dev/null || { web_up=0; st info "web server" "bench start is not running"; }
	fi
	for s in "${sites[@]}"; do
		if ((web_up)); then
			if site_responds "$BENCH" "$s"; then st ok "$s" "answers /api/method/ping"
			else st fail "$s" "does not answer /api/method/ping"
			fi
		fi
		maint=$(grep -oE '"maintenance_mode"\s*:\s*1' "$BENCH/sites/$s/site_config.json" "$BENCH/sites/common_site_config.json" 2>/dev/null || true)
		[[ -n "$maint" ]] && st warn "$s" "maintenance mode is on"
		if ((PROD)) && site_db_info "$BENCH" "$s" && [[ "$SDB_TYPE" == mariadb ]]; then
			sched=$(_site_sql -N -B "$SDB_NAME" -e "SELECT value FROM tabSingles WHERE doctype='System Settings' AND field='enable_scheduler'" 2>/dev/null || true)
			if [[ "$sched" == 1 ]]; then st ok "$s scheduler" enabled
			else st warn "$s scheduler" "disabled (bench --site $s enable-scheduler)"
			fi
		fi
		if ((PROD)) && grep -qE '"(ssl_certificate|domains)"' "$BENCH/sites/$s/site_config.json" 2>/dev/null; then
			local days
			if days=$(cert_days_left "$s"); then
				if ((days < 7)); then st fail "$s certificate" "expires in $days days"
				elif ((days < 21)); then st warn "$s certificate" "expires in $days days"
				else st ok "$s certificate" "valid for $days days"
				fi
			fi
		fi
	done
	# Disk and memory
	local use mount avail
	while read -r use mount; do
		use=${use%\%}
		if ((use >= 90)); then st fail "disk $mount" "$use% used"
		elif ((use >= 80)); then st warn "disk $mount" "$use% used"
		else st ok "disk $mount" "$use% used"
		fi
	done < <(df -P "$BENCH" "$( [[ -d "$BACKUP_DIR" ]] && echo "$BACKUP_DIR" || echo "$BENCH")" 2>/dev/null | awk 'NR > 1 && !seen[$6]++ { print $5, $6 }')
	avail=$(awk '/^MemAvailable:/ { print int($2 / 1024) }' /proc/meminfo)
	if ((avail < 150)); then st fail memory "${avail} MB available"
	elif ((avail < 400)); then st warn memory "${avail} MB available"
	else st ok memory "${avail} MB available"
	fi
	# Backups
	local age
	age=$(newest_backup_age_hours "$BACKUP_DIR")
	if [[ -z "$age" ]]; then
		if ((PROD)); then st warn backups "none in $BACKUP_DIR (./ops.sh schedule)"; else st info backups "none in $BACKUP_DIR"; fi
	elif ((age > 26)); then st warn backups "newest is $age hours old"
	else st ok backups "newest is $age hour(s) old"
	fi
	if ((PROD)); then
		if [[ -n "$(cron_get "backup:$BENCH")" ]]; then st ok "backup schedule" "$(cron_get "backup:$BENCH" | awk '{print $1, $2, $3, $4, $5}')"
		else st warn "backup schedule" "not set up (./ops.sh schedule)"
		fi
		if [[ -n "$OFFSITE_REMOTE" ]]; then st ok "offsite copy" "$OFFSITE_REMOTE"; else st warn "offsite copy" "not set up"; fi
	fi
	# Result of the last ./ops.sh verify
	local vlevel vtime vmsg vdays
	if [[ -f "$BACKUP_DIR/.verify-state" ]] && read -r vlevel vtime vmsg <"$BACKUP_DIR/.verify-state" && [[ "$vtime" =~ ^[0-9]+$ ]]; then
		vdays=$(( ($(date +%s) - vtime) / 86400 ))
		case "$vlevel" in
			ok) if ((vdays > 8)) && [[ -n "$(cron_get "verify:$BENCH")" ]]; then st warn "backup check" "last passed $vdays days ago"
				else st ok "backup check" "passed $vdays day(s) ago"; fi ;;
			*) st warn "backup check" "${vmsg:-problems} ($vdays day(s) ago, ./ops.sh verify)" ;;
		esac
	elif ((PROD)); then st info "backup check" "never run (./ops.sh verify)"
	fi

	local label
	case "$ST_LEVEL" in 0) label=ok ;; 1) label=warn ;; *) label=fail ;; esac
	if ((!QUIET)); then
		echo >&2
		case "$ST_LEVEL" in
			0) success "Everything looks healthy." ;;
			1) warn "${#ST_PROBLEMS[@]} warning(s)." ;;
			*) error "Problems found: ${#ST_PROBLEMS[@]}." ;;
		esac
	elif ((ST_LEVEL)); then
		printf '%s %s: %s\n' "$(date '+%F %T')" "$label" "$(IFS=';'; echo "${ST_PROBLEMS[*]}")"
	fi
	((notify)) && status_notify "$label"
	exit "$ST_LEVEL"
}

# status_notify <ok|warn|fail>: alert on a change of state, and every 6 hours while failing.
status_notify() {
	local now=$1 state="$BACKUP_DIR/.health-state" prev='ok' since=0 t
	t=$(date +%s)
	mkdir -p "$BACKUP_DIR"
	[[ -f "$state" ]] && read -r prev since <"$state"
	if [[ "$now" != "$prev" ]] || { [[ "$now" == fail ]] && ((t - since > 21600)); }; then
		if [[ "$now" == ok ]]; then ops_notify ok "Bench $BENCH_NAME is healthy again."
		else ops_notify "$now" "Bench $BENCH_NAME: $(IFS=';'; echo "${ST_PROBLEMS[*]}")"
		fi
		printf '%s %s\n' "$now" "$t" >"$state"
	fi
}

# --------------------------------------------------------------------------
# verify: are the newest backups complete, and do they restore?
# --------------------------------------------------------------------------
cmd_verify() {
	local only='' restore=1 notify=0
	while (($#)); do
		case "$1" in
			--site) only=${2:-}; shift ;;
			--no-restore) restore=0 ;;
			--notify) notify=1 ;;
			*) die "Unknown option for verify: $1" ;;
		esac
		shift
	done
	local -a sites=() fails=() warns=()
	if [[ -n "$only" ]]; then pick_site only "" "$only"; sites=("$only")
	else mapfile -t sites < <(real_sites)
	fi
	((${#sites[@]})) || { warn "This bench has no sites."; return 0; }
	header "Checking the newest backups of $BENCH_NAME"

	local pw=''
	if ((restore)); then
		pw=$(ops_db_root_password "$BENCH" || true)
		if [[ -n "$pw" ]] && ! mariadb_password_works "$pw"; then warn "The saved MariaDB root password does not work."; pw=''; fi
		if [[ -z "$pw" && "${ASSUME_DEFAULTS:-0}" != 1 ]] && ask_yes_no "The test restore needs the MariaDB root password. Enter it now?" y; then
			get_db_root_pw; pw=$DB_ROOT_PW
		fi
		if [[ -z "$pw" ]]; then
			restore=0
			warns+=("restore test skipped: no MariaDB root password (save one with ./ops.sh schedule, or set DB_ROOT_PASSWORD)")
			warn "${warns[-1]}"
		else
			mask_secret "$pw"
			ensure_bench_redis "$BENCH"
			on_exit restore_test_cleanup
			local left
			for left in $(restore_test_leftovers "$BENCH"); do
				info "Removing $left, left behind by an interrupted check"
				restore_test_drop "$BENCH" "$left" "$pw" || warn "Could not remove $left."
			done
		fi
	fi

	local s dir set out line
	out=$(mktemp)
	for s in "${sites[@]}"; do
		dir="$BACKUP_DIR/$s"
		set=$(backup_sets "$dir" | head -1)
		if [[ -z "$set" ]]; then warns+=("$s: no backups in $dir"); warn "$s: no backups in $dir"; continue; fi
		info "$s: newest backup $(set_label "$dir" "$set")"
		if ! verify_backup_set "$dir" "$set" >"$out"; then
			while IFS= read -r line; do fails+=("$s ($set): $line"); error "$s: $line"; done <"$out"
			continue
		fi
		success "$s: every file of $set is complete."
		((restore)) || continue
		if restore_test "$BENCH" "$s" "$dir" "$set" "$pw" >"$out"; then
			success "$s: $set restored into a throwaway site, which was dropped again."
		else
			while IFS= read -r line; do fails+=("$s ($set): $line"); error "$s: $line"; done <"$out"
		fi
	done
	rm -f "$out"

	local level=0 state="$BACKUP_DIR/.verify-state" prev=''
	((${#warns[@]})) && level=1
	((${#fails[@]})) && level=2
	[[ -f "$state" ]] && read -r prev _ <"$state"
	mkdir -p "$BACKUP_DIR"
	echo >&2
	case "$level" in
		0) printf 'ok %s\n' "$(date +%s)" >"$state"; success "All backups checked out." ;;
		1) printf 'warn %s %s\n' "$(date +%s)" "$(IFS=';'; echo "${warns[*]}")" >"$state"; warn "Checked with ${#warns[@]} warning(s)." ;;
		2) printf 'fail %s %s\n' "$(date +%s)" "$(IFS=';'; echo "${fails[*]}")" >"$state"; error "Broken backups: ${#fails[@]} problem(s)." ;;
	esac
	if ((notify)); then
		if ((level == 2)); then ops_notify fail "Backups of bench $BENCH_NAME exist but are broken: $(IFS=';'; echo "${fails[*]}")"
		elif ((level == 1)); then ops_notify warn "Backup check of bench $BENCH_NAME: $(IFS=';'; echo "${warns[*]}")"
		elif [[ "$prev" == fail || "$prev" == warn ]]; then ops_notify ok "Backups of bench $BENCH_NAME check out again."
		elif [[ "${NOTIFY_ON_SUCCESS:-0}" == 1 ]]; then ops_notify ok "Backups of bench $BENCH_NAME check out (${#sites[@]} site(s))."
		fi
	fi
	exit "$level"
}

# --------------------------------------------------------------------------
# updates: new upstream commits; auto-update: install them unattended
# --------------------------------------------------------------------------
# collect_updates: fills UPD_LIST ("app (N new on branch)"), UPD_KEY and UPD_UNKNOWN
UPD_LIST=() UPD_UNKNOWN=() UPD_KEY=''
collect_updates() {
	local app branch n sha
	UPD_LIST=() UPD_UNKNOWN=() UPD_KEY=''
	while read -r app branch n sha; do
		[[ -n "$app" ]] || continue
		if [[ "$n" == '?' ]]; then UPD_UNKNOWN+=("$app"); continue; fi
		UPD_LIST+=("$app ($n new on $branch)")
		UPD_KEY+="$app@$sha "
	done < <(bench_new_commits "$BENCH")
	((${#UPD_UNKNOWN[@]})) && warn "Could not reach the repository of: ${UPD_UNKNOWN[*]}"
	return 0
}

cmd_updates() {
	local notify=0 a
	for a in "$@"; do case "$a" in --notify) notify=1 ;; *) die "Unknown option for updates: $a" ;; esac; done
	header "Upstream updates for $BENCH_NAME"
	collect_updates
	local state="$BACKUP_DIR/.updates-state"
	if ((${#UPD_LIST[@]} == 0)); then
		success "Every app is up to date with its branch."
		rm -f "$state"
		return 0
	fi
	for a in "${UPD_LIST[@]}"; do info "$a"; done
	info "Install them with ./update-bench.sh (or schedule unattended updates with ./ops.sh schedule)."
	((notify)) && notify_once "$state" "$UPD_KEY" info \
		"Updates available on bench $BENCH_NAME: $(printf '%s, ' "${UPD_LIST[@]}" | sed 's/, $//'). Install with ./update-bench.sh"
	return 0
}

cmd_auto_update() {
	local always=0 a rc=0 out
	for a in "$@"; do case "$a" in --always) always=1 ;; *) die "Unknown option for auto-update: $a" ;; esac; done
	header "Unattended update of $BENCH_NAME"
	collect_updates
	if ((${#UPD_LIST[@]} == 0 && !always)); then
		info "No new upstream commits; nothing to do."
		return 0
	fi
	local what
	what=$(printf '%s, ' "${UPD_LIST[@]}" | sed 's/, $//')
	info "Updating: ${what:-every app (--always)}"
	out=$(mktemp)
	# update-bench.sh takes a restore point and rolls back on failure; it stays quiet here so that
	# exactly one alert says how the run ended.
	NOTIFY_WEBHOOK='' ASSUME_DEFAULTS=1 BENCH_PATH=$BENCH \
		bash "$SCRIPT_DIR/update-bench.sh" --yes --plain --action update "$BENCH" 2>&1 | tee "$out" >&2 || rc=${PIPESTATUS[0]}
	if ((rc == 0)); then
		rm -f "$out" "$BACKUP_DIR/.updates-state"
		ops_notify ok "Bench $BENCH_NAME updated: ${what:-all apps}."
		success "Update finished."
		return 0
	fi
	local how="failed (exit $rc)"
	if grep -q 'the bench was rolled back' "$out"; then how='failed and was rolled back; the sites run the previous version'
	elif grep -q 'Rollback had errors' "$out"; then how='failed and the rollback had errors: run ./ops.sh rollback'
	fi
	rm -f "$out"
	ops_notify fail "Unattended update of bench $BENCH_NAME $how. Log: ${FSS_LOG_DIR:-~/frappe-setup-logs}"
	die "The update $how."
}

# --------------------------------------------------------------------------
# secure
# --------------------------------------------------------------------------
ssh_ports() {
	local p
	{
		[[ -n "${SSH_CONNECTION:-}" ]] && awk '{print $4}' <<<"$SSH_CONNECTION"
		as_root sshd -T 2>/dev/null | awk '$1 == "port" { print $2 }'
		grep -hE '^\s*Port\s+[0-9]+' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null | awk '{print $2}'
	} | sort -un | grep -E '^[0-9]+$' >/tmp/.fss-ssh-ports.$$ || true
	p=$(paste -sd' ' /tmp/.fss-ssh-ports.$$); rm -f /tmp/.fss-ssh-ports.$$
	printf '%s\n' "${p:-22}"
}

secure_firewall() {
	if ((IS_WSL)); then info "WSL: skipping the firewall (Windows handles it)."; return 0; fi
	local ports p
	ports=$(ssh_ports)
	ask_yes_no "Turn on the firewall (ufw): allow SSH (port ${ports// /, }), HTTP and HTTPS, block everything else?" y || return 0
	command -v ufw >/dev/null 2>&1 || pkg_install ufw
	for p in $ports; do run as_root ufw allow "$p/tcp" comment 'SSH'; done
	run as_root ufw allow 80/tcp comment 'HTTP'
	run as_root ufw allow 443/tcp comment 'HTTPS'
	run as_root ufw default deny incoming
	run as_root ufw default allow outgoing
	run as_root ufw --force enable
	[[ "$OS_FAMILY" == arch ]] && { service_enable_start ufw || true; }
	as_root ufw status verbose >&2 || true
	success "Firewall on."
}

secure_fail2ban() {
	ask_yes_no "Install fail2ban (ban IPs after repeated failed SSH logins)?" y || return 0
	if [[ "$OS_FAMILY" == arch ]]; then pkg_install fail2ban python-systemd; else pkg_install fail2ban; fi
	local backend=auto ports
	if has_systemd && [[ ! -s /var/log/auth.log && ! -s /var/log/secure ]]; then backend=systemd; fi
	ports=$(ssh_ports)
	as_root tee /etc/fail2ban/jail.d/frappe-setup-scripts.local >/dev/null <<EOF
# Added by Frappe-Setup-Scripts (ops.sh secure)
[DEFAULT]
bantime = 1h
findtime = 10m
maxretry = 5
bantime.increment = true

[sshd]
enabled = true
port = ${ports// /,}
backend = $backend
EOF
	if has_systemd; then run as_root systemctl enable fail2ban >/dev/null 2>&1 || true; run as_root systemctl restart fail2ban
	else service_enable_start fail2ban || true
	fi
	success "fail2ban is protecting SSH."
}

secure_auto_updates() {
	[[ "$OS_FAMILY" == debian ]] || { info "Automatic updates are not recommended on Arch; skipping."; return 0; }
	ask_yes_no "Install security updates automatically (unattended-upgrades)?" y || return 0
	apt_install unattended-upgrades
	as_root tee /etc/apt/apt.conf.d/20auto-upgrades >/dev/null <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF
	success "Security updates will install automatically."
}

secure_swap_sysctl() {
	local ram_mb size
	ram_mb=$(awk '/^MemTotal:/ { print int($2 / 1024) }' /proc/meminfo)
	if ((IS_WSL)); then info "WSL: swap is managed by Windows; skipping."
	elif [[ -n "$(swapon --show --noheadings 2>/dev/null)" ]]; then info "Swap already enabled: $(swapon --show --noheadings | awk '{print $1 " " $3}' | paste -sd, -)"
	elif ((ram_mb < 8192)); then
		size=$(( ram_mb < 4096 ? 2 : 4 ))
		if ask_yes_no "No swap and ${ram_mb} MB RAM. Create a ${size} GB swap file (avoids crashes during asset builds)?" y; then
			if run as_root fallocate -l "${size}G" /swapfile && run as_root chmod 600 /swapfile && run as_root mkswap /swapfile >/dev/null && run as_root swapon /swapfile; then
				grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' | as_root tee -a /etc/fstab >/dev/null
				success "Swap enabled."
			else
				as_root rm -f /swapfile; warn "Could not enable swap here (containers often do not allow it)."
			fi
		fi
	fi
	if ask_yes_no "Apply kernel settings recommended for Redis and MariaDB (vm.overcommit_memory=1, low swappiness)?" y; then
		printf '# Added by Frappe-Setup-Scripts\nvm.overcommit_memory = 1\nvm.swappiness = 10\n' | as_root tee /etc/sysctl.d/90-frappe.conf >/dev/null
		as_root sysctl -q -p /etc/sysctl.d/90-frappe.conf 2>/dev/null || warn "Could not apply sysctl settings now; they apply after a reboot."
	fi
}

# mariadb_tuning_values: prints "<buffer-pool-MB> <log-file-MB>" for this machine's RAM.
mariadb_tuning_values() {
	local ram_mb pool log
	ram_mb=$(awk '/^MemTotal:/ { print int($2 / 1024) }' /proc/meminfo)
	# The app (gunicorn, workers, Redis) shares the machine: 25% of RAM on small hosts, 40% on large ones.
	if ((ram_mb <= 4096)); then pool=$((ram_mb * 25 / 100)); else pool=$((ram_mb * 40 / 100)); fi
	((pool < 256)) && pool=256
	pool=$(( pool / 128 * 128 ))
	((pool < 256)) && pool=256
	log=$((pool / 4)); ((log < 64)) && log=64; ((log > 2048)) && log=2048
	printf '%s %s\n' "$pool" "$log"
}

secure_mariadb() {
	local pool log conf
	read -r pool log < <(mariadb_tuning_values)
	ask_yes_no "Tune MariaDB for this machine (buffer pool ${pool} MB, slow query log)? MariaDB restarts for a few seconds." y || return 0
	conf="$(dirname "$(mariadb_conf_path)")/zz-frappe-tuning.cnf"
	as_root tee "$conf" >/dev/null <<EOF
# Added by Frappe-Setup-Scripts (ops.sh secure); sized for $(awk '/^MemTotal:/ { print int($2 / 1024) }' /proc/meminfo) MB RAM.
[mysqld]
innodb_buffer_pool_size = ${pool}M
innodb_log_file_size = ${log}M
innodb_flush_method = O_DIRECT
tmp_table_size = 64M
max_heap_table_size = 64M
max_connections = 300
slow_query_log = 1
long_query_time = 2
EOF
	info "Wrote $conf"
	start_mariadb
	success "MariaDB tuned."
}

cmd_secure() {
	header "Secure and tune this server"
	ensure_sudo
	((PROD)) || warn "$BENCH is a development bench; these settings are meant for servers."
	secure_firewall
	secure_fail2ban
	secure_auto_updates
	secure_swap_sysctl
	secure_mariadb
	success "Done. Check the result with ./ops.sh status"
}

# --------------------------------------------------------------------------
# domains and certificates
# --------------------------------------------------------------------------
ensure_certbot() {
	command -v certbot >/dev/null 2>&1 && return 0
	pkg_install certbot
}

site_domains() {
	python3 -c '
import json, sys
c = json.load(open(sys.argv[1]))
for d in c.get("domains", []):
    print(d["domain"] if isinstance(d, dict) else d)
' "$BENCH/sites/$1/site_config.json" 2>/dev/null || true
}

cmd_domain() {
	((PROD)) || die "Custom domains need a production bench (nginx)."
	header "Custom domains"
	local site act domain other
	pick_site site "Which site?" || return 0
	local -a doms=()
	mapfile -t doms < <(site_domains "$site")
	info "Domains of $site: ${doms[*]:-(none besides $site)}"
	choose act "What do you want to do?" 1 "add|Add a domain" "remove|Remove a domain" "quit|Nothing"
	case "$act" in
		add)
			ask domain "Domain (DNS must point to this server, e.g. erp.example.com)"
			[[ "$domain" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?\.[A-Za-z]{2,}$ ]] || die "Not a valid domain: $domain"
			if other=$(mb_name_owner "$BENCH" "$domain"); then die "$domain is already served by the bench in $other; remove it there first."; fi
			grep -q '"dns_multitenant"\s*:\s*true' "$BENCH/sites/common_site_config.json" 2>/dev/null || b config dns_multitenant on
			b setup add-domain --site "$site" "$domain"
			reload_production "$BENCH"
			if ask_yes_no "Get a free Let's Encrypt certificate for $domain now?" y; then
				ensure_sudo; ensure_certbot
				( cd "$BENCH" && run as_root env "PATH=$PATH" "$(command -v bench)" setup lets-encrypt "$site" --custom-domain "$domain" )
			fi
			success "$domain now serves $site."
			;;
		remove)
			((${#doms[@]})) || { warn "No custom domains."; return 0; }
			choose domain "Remove which domain?" 1 "${doms[@]}"
			b setup remove-domain --site "$site" "$domain"
			reload_production "$BENCH"
			success "$domain removed from $site."
			;;
	esac
}

cmd_ssl() {
	((PROD)) || die "Certificates are only used on production benches."
	header "Certificates"
	local s d days
	for s in $(bench_sites "$BENCH"); do
		for d in "$s" $(site_domains "$s"); do
			if days=$(cert_days_left "$d"); then printf '   %-40s valid for %s days\n' "$d" "$days" >&2
			else printf '   %-40s no certificate\n' "$d" >&2
			fi
		done
	done
	echo >&2
	local renew=''
	if has_systemd && systemctl list-timers --all 2>/dev/null | grep -q certbot; then renew='systemd timer certbot.timer'
	elif as_root crontab -l 2>/dev/null | grep -qE 'certbot|renew-lets-encrypt'; then renew="root's crontab"
	elif grep -rqsE 'certbot' /etc/cron.d/; then renew='/etc/cron.d'
	fi
	ensure_sudo
	if [[ -n "$renew" ]]; then
		success "Automatic renewal is scheduled ($renew)."
	elif ask_yes_no "No automatic renewal found. Add a daily renewal job (/etc/cron.d/frappe-certbot)?" y; then
		ensure_certbot
		printf '# Added by Frappe-Setup-Scripts\n17 3 * * * root certbot renew --quiet --deploy-hook "nginx -s reload"\n' \
			| as_root tee /etc/cron.d/frappe-certbot >/dev/null
		success "Certificates renew automatically."
	fi
	if command -v certbot >/dev/null 2>&1 && ask_yes_no "Test the renewal now (certbot renew --dry-run)?" n; then
		run as_root certbot renew --dry-run
	fi
}

# --------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------
run_cmd() {
	local c=$1; shift
	case "$c" in
		backup) cmd_backup "$@" ;;
		schedule) cmd_schedule "$@" ;;
		restore) cmd_restore "$@" ;;
		rollback) cmd_rollback "$@" ;;
		status) cmd_status "$@" ;;
		verify) cmd_verify "$@" ;;
		updates) cmd_updates "$@" ;;
		auto-update) cmd_auto_update "$@" ;;
		secure) cmd_secure "$@" ;;
		domain) cmd_domain "$@" ;;
		ssl) cmd_ssl "$@" ;;
	esac
}

if [[ -n "$CMD" ]]; then
	run_cmd "$CMD" "$@"
	exit 0
fi

menu=(
	"status|Health check of services, sites, disk, backups"
	"backup|Back up all sites now"
	"schedule|Automatic backups, offsite copies and alerts"
	"restore|Restore a site from a backup"
	"rollback|Undo an update (restore point)"
	"verify|Check that the newest backups restore (throwaway site)"
	"updates|Show apps with new upstream commits"
)
((PROD)) && menu+=("secure|Firewall, fail2ban, swap, security updates, MariaDB tuning" "domain|Add or remove a custom domain" "ssl|Certificates and renewal")
menu+=("quit|Exit")
while true; do
	echo >&2
	choose ACTION "What do you want to do? (bench: $BENCH)" 1 "${menu[@]}"
	[[ "$ACTION" == quit ]] && break
	# A separate process, so a failing step stops that action (set -e) and returns to the menu.
	BENCH_PATH=$BENCH bash "$0" "$ACTION" || warn "$ACTION finished with problems."
	[[ "${ASSUME_DEFAULTS:-0}" == 1 ]] && break
done
