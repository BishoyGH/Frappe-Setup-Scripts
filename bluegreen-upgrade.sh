#!/usr/bin/env bash
# Blue/green major upgrade: build a new bench on the new Frappe version next to the old one, copy
# every site into it, migrate them there, then switch nginx over. The old bench is left as it was
# (stopped, in maintenance mode), so going back is one command and takes seconds.
#
# Usage: ./bluegreen-upgrade.sh [options] [old-bench-path]     build the new bench, copy, switch
#        ./bluegreen-upgrade.sh switch [--bench NEW] [--yes]    copy the sites again and switch (after --no-switch)
#        ./bluegreen-upgrade.sh back   [--bench NEW] [--yes]    switch back to the old bench
#        ./bluegreen-upgrade.sh status [--bench NEW]
# Options for the first form:
#   --to BRANCH     Frappe branch of the new bench (default: the next major version)
#   --name NAME     directory name of the new bench (default: <old>-v<major>)
#   --no-switch     build and copy only, to try the new bench on its own ports first
#   --yes           do not ask; DB_ROOT_PASSWORD must be set
# Development benches are copied but never "switched": both benches keep their own ports.

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/prereqs.sh
. "$SCRIPT_DIR/lib/prereqs.sh"
# shellcheck source=lib/apps.sh
. "$SCRIPT_DIR/lib/apps.sh"
# shellcheck source=lib/ops.sh
. "$SCRIPT_DIR/lib/ops.sh"
# shellcheck source=lib/bluegreen.sh
. "$SCRIPT_DIR/lib/bluegreen.sh"
strict_mode
FSS_ARGS="$*"
ui_parse_flags "$@"; set -- "${FSS_REST_ARGS[@]}"

usage() { sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; echo; ui_flags_help; }

CMD=build TARGET='' NEW_NAME='' NO_SWITCH=0
_need_value() { [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || die "$1 needs a value (see --help)."; }
while (($#)); do
	case "$1" in
		--bench) _need_value "$@"; BENCH_PATH=$2; shift ;;
		--to) _need_value "$@"; TARGET=$2; shift ;;
		--name) _need_value "$@"; NEW_NAME=$2; shift ;;
		--no-switch) NO_SWITCH=1 ;;
		-y|--yes|--non-interactive) export ASSUME_DEFAULTS=1 ;;
		-h|--help) usage; exit 0 ;;
		-*) die "Unknown option: $1 (see --help)" ;;
		# The command may come after options too (--yes back --bench ...).
		switch|back|status) [[ "$CMD" == build ]] || die "Give one command only (see --help)."; CMD=$1 ;;
		*) BENCH_PATH=$1 ;;
	esac
	shift
done

[[ "$CMD" == status ]] || setup_logging bluegreen
ui_set_title "Frappe Setup Scripts · Blue/green upgrade"
header "Blue/green upgrade"
is_root && die "Run this script as the user that owns the bench, not as root."
detect_os
wsl_strip_windows_path
load_runtime_env
command -v bench >/dev/null 2>&1 || die "bench is not installed for $(id -un). Run ./install.sh first."

b_in() { local bench=$1; shift; with_bench "$bench" "$@"; }
web_port() { grep -oE '"webserver_port"[[:space:]]*:[[:space:]]*[0-9]+' "$1/sites/common_site_config.json" 2>/dev/null | grep -oE '[0-9]+$' || echo 8000; }
dns_multitenant() { grep -qs '"dns_multitenant"[[:space:]]*:[[:space:]]*\(1\|true\)' "$1/sites/common_site_config.json"; }

# site_ok_direct <bench> <site>: the bench's own web server answers for the site (no nginx).
site_ok_direct() {
	curl -fsS -m 15 -H "Host: $2" "http://127.0.0.1:$(web_port "$1")/api/method/ping" 2>/dev/null | grep -q pong
}
# site_ok_nginx <bench> <site>: nginx answers for the site with this bench (port 80/443, or its own port).
site_ok_nginx() {
	local bench=$1 site=$2 port=80 p s
	if ! dns_multitenant "$bench"; then
		while read -r p s; do [[ "$s" == "$site" ]] && port=$p; done < <(mb_nginx_site_ports "$bench/config/nginx.conf")
	fi
	curl -fsS -m 15 -H "Host: $site" "http://127.0.0.1:$port/api/method/ping" 2>/dev/null | grep -q pong && return 0
	curl -fsSk -m 15 --resolve "$site:443:127.0.0.1" "https://$site/api/method/ping" 2>/dev/null | grep -q pong
}
wait_ok() { # wait_ok <check-fn> <bench> <site> [seconds]
	local i
	for ((i = 0; i < ${4:-120}; i += 5)); do "$1" "$2" "$3" && return 0; sleep 5; done
	return 1
}

DB_ROOT_PW=${DB_ROOT_PASSWORD:-}
mask_secret "$DB_ROOT_PW"
get_db_root_pw() {
	[[ -n "$DB_ROOT_PW" ]] && mariadb_password_works "$DB_ROOT_PW" && return 0
	[[ "${ASSUME_DEFAULTS:-0}" == 1 ]] && die "Set DB_ROOT_PASSWORD to the MariaDB root password."
	while true; do
		ask_secret DB_ROOT_PW "MariaDB root password" no
		mariadb_password_works "$DB_ROOT_PW" && return 0
		warn "That password did not work."
	done
}

# --------------------------------------------------------------------------
# Copying sites: old bench -> new bench
# --------------------------------------------------------------------------
# copy_site <blue> <green> <site>: back up the site on the old bench and restore it into the new
# one under its own database, with its files and encryption key, then migrate it there.
copy_site() {
	local blue=$1 green=$2 site=$3 dir set db pub priv
	header "Copying $site"
	dir="$BACKUP_DIR/$site"
	ops_backup_site "$blue" "$site" "$dir" 1 || { error "The backup of $site failed."; return 1; }
	set=$(backup_sets "$dir" | head -1)
	db=$(backup_set_part "$dir" "$set" database) || { error "No database dump for $site."; return 1; }
	pub=$(backup_set_part "$dir" "$set" files || true)
	priv=$(backup_set_part "$dir" "$set" private-files || true)
	new_site_config "$blue/sites/$site/site_config.json" "$green/sites/$site/site_config.json"
	local -a args=(--site "$site" --force restore "$db" --db-root-password "$DB_ROOT_PW")
	[[ -n "$pub" ]] && args+=(--with-public-files "$pub")
	[[ -n "$priv" ]] && args+=(--with-private-files "$priv")
	b_in "$green" "${args[@]}" || { error "Restoring $site into $green failed."; return 1; }
	b_in "$green" --site "$site" migrate || { error "Migrating $site on the new bench failed."; return 1; }
	# On a bench that serves sites by port, keep each site on the port it had.
	if ! dns_multitenant "$blue"; then
		local p s
		while read -r p s; do
			[[ "$s" == "$site" ]] && bc_write "$(bc_site_file "$green" "$site")" nginx_port "$p"
		done < <(mb_nginx_site_ports "$blue/config/nginx.conf")
	fi
	b_in "$green" --site "$site" execute frappe.ping | grep -q pong || { error "$site does not answer on the new bench."; return 1; }
	success "$site copied and migrated."
}

copy_all_sites() {
	local blue=$1 green=$2 s failed=()
	get_db_root_pw
	ensure_bench_redis "$blue"
	ensure_bench_redis "$green"
	for s in $(bench_sites "$blue"); do copy_site "$blue" "$green" "$s" || failed+=("$s"); done
	if [[ -s "$blue/sites/currentsite.txt" ]]; then cp "$blue/sites/currentsite.txt" "$green/sites/currentsite.txt"; fi
	((${#failed[@]} == 0)) || { error "Not copied: ${failed[*]}"; return 1; }
}

# --------------------------------------------------------------------------
# Switching nginx, supervisor and cron between the two benches
# --------------------------------------------------------------------------
link_supervisor() { run as_root ln -sfn "$1/config/supervisor.conf" "$(supervisor_conf_link "$(basename "$1")")"; }
unlink_supervisor() { run as_root rm -f "$(supervisor_conf_link "$(basename "$1")")"; }
link_nginx() { run as_root ln -sfn "$1/config/nginx.conf" "/etc/nginx/conf.d/$(basename "$1").conf"; }
unlink_nginx() { run as_root rm -f "/etc/nginx/conf.d/$(basename "$1").conf"; }
supervisor_apply() { run as_root supervisorctl reread || true; run as_root supervisorctl update; }

# switch_to <from> <to>: put <to> in production in place of <from>. <from> keeps its files.
# Returns 1 (after putting <from> back) when <to> does not answer through nginx.
switch_to() {
	local from=$1 to=$2 s bad=()
	export MB_IGNORE_BENCH=$from
	header "Starting $(basename "$to") under supervisor"
	# Supervisor runs the bench's Redis from now on; stop any copy this script started.
	stop_bench_redis
	use_node_for_bench "$to"
	bench_setup_supervisor "$to"
	link_supervisor "$to"
	supervisor_apply || { unlink_supervisor "$to"; supervisor_apply || true; return 1; }
	for s in $(bench_sites "$to"); do
		wait_ok site_ok_direct "$to" "$s" 120 || bad+=("$s")
	done
	if ((${#bad[@]})); then
		error "Not answering on $(basename "$to")'s own web server: ${bad[*]}"
		unlink_supervisor "$to"; supervisor_apply || true
		return 1
	fi

	header "Switching nginx to $(basename "$to")"
	bench_setup_nginx "$to"
	unlink_nginx "$from"
	link_nginx "$to"
	if ! nginx_apply; then
		error "nginx refused the new configuration; going back to $(basename "$from")."
		unlink_nginx "$to"; link_nginx "$from"; nginx_apply || true
		unlink_supervisor "$to"; supervisor_apply || true
		return 1
	fi
	for s in $(bench_sites "$to"); do
		wait_ok site_ok_nginx "$to" "$s" 60 || bad+=("$s")
	done
	if ((${#bad[@]})); then
		error "Not answering through nginx: ${bad[*]}; going back to $(basename "$from")."
		unlink_nginx "$to"; link_nginx "$from"; nginx_apply || true
		unlink_supervisor "$to"; supervisor_apply || true
		return 1
	fi
	success "nginx now serves $(basename "$to")."

	header "Stopping $(basename "$from")"
	unlink_supervisor "$from"
	supervisor_apply || warn "supervisorctl update failed; check 'sudo supervisorctl status'."
	move_cron "$from" "$to"
	unset MB_IGNORE_BENCH
}

# --------------------------------------------------------------------------
# Commands
# --------------------------------------------------------------------------
cmd_status() {
	select_bench BENCH
	local blue green
	green=$(bg_get "$BENCH" GREEN); blue=$(bg_get "$BENCH" BLUE)
	if [[ -n "$green" ]]; then blue=$BENCH; elif [[ -n "$blue" ]]; then green=$BENCH; else
		info "$BENCH is not part of a blue/green upgrade."; return 0
	fi
	local live=none
	[[ -e "/etc/nginx/conf.d/$(basename "$green").conf" ]] && live=$green
	[[ -e "/etc/nginx/conf.d/$(basename "$blue").conf" ]] && live=$blue
	ui_details "$(printf '   %-10s %s (Frappe %s)\n   %-10s %s (Frappe %s)\n   %-10s %s\n   %-10s %s' \
		Old "$blue" "$(frappe_major_of_bench "$blue" 2>/dev/null || echo '?')" \
		New "$green" "$(frappe_major_of_bench "$green" 2>/dev/null || echo '?')" \
		State "$(bg_get "$green" STATE)" Live "$live")"
}

# resolve_pair: BLUE and GREEN from the bench given (either one of the pair).
resolve_pair() {
	select_bench BENCH
	if [[ -n "$(bg_get "$BENCH" BLUE)" ]]; then GREEN=$BENCH; BLUE=$(bg_get "$BENCH" BLUE)
	elif [[ -n "$(bg_get "$BENCH" GREEN)" ]]; then BLUE=$BENCH; GREEN=$(bg_get "$BENCH" GREEN)
	else die "$BENCH is not part of a blue/green upgrade (no $BG_FILE)."
	fi
	is_bench_dir "$BLUE" || die "The old bench $BLUE is gone."
	is_bench_dir "$GREEN" || die "The new bench $GREEN is gone."
	ops_load_conf "$BLUE"
}

cmd_switch() {
	resolve_pair
	[[ "$(bg_get "$GREEN" MODE)" == production ]] || die "$BLUE is a development bench; there is nothing to switch. Start the new bench with: cd $GREEN && bench start"
	[[ "$(bg_get "$GREEN" STATE)" == switched ]] && die "$(basename "$GREEN") is already live."
	info "This puts $(basename "$BLUE") in maintenance mode, copies every site into $(basename "$GREEN") again (so the copy is current), migrates them and switches nginx."
	ask_yes_no "Switch now?" y || die "Cancelled."
	ensure_sudo
	do_switch
}

do_switch() {
	bench_maintenance "$BLUE" on
	if ! copy_all_sites "$BLUE" "$GREEN"; then
		bench_maintenance "$BLUE" off
		die "Copying the sites failed; $(basename "$BLUE") is back out of maintenance mode and still live."
	fi
	if ! switch_to "$BLUE" "$GREEN"; then
		bench_maintenance "$BLUE" off
		die "The switch failed; $(basename "$BLUE") is live again. $(basename "$GREEN") is kept for a look: $GREEN"
	fi
	bg_save "$GREEN" STATE=switched "SWITCHED_AT=$(date '+%F %T')"
	success "$(basename "$GREEN") (Frappe $(frappe_major_of_bench "$GREEN")) is live."
	ui_box "Upgrade switched" \
		"$(kv Live "$GREEN")" \
		"$(kv Old "$BLUE (stopped, in maintenance mode)")" \
		"" \
		"Go back within seconds (changes made since are lost):" \
		"  ${C_BOLD}$SCRIPT_DIR/bluegreen-upgrade.sh back --bench $GREEN${C_RESET}" \
		"When you are happy, remove the old bench:" \
		"  ${C_BOLD}$SCRIPT_DIR/remove-bench.sh --bench $BLUE${C_RESET}"
}

cmd_back() {
	resolve_pair
	[[ "$(bg_get "$GREEN" STATE)" == switched ]] || die "$(basename "$GREEN") is not live; nothing to switch back."
	warn "Everything changed on $(basename "$GREEN") since the switch ($(bg_get "$GREEN" SWITCHED_AT)) is not carried back: a newer Frappe version's database cannot be loaded into the old one."
	ask_yes_no "Switch back to $(basename "$BLUE")?" y || die "Cancelled."
	ensure_sudo
	local s
	ops_backup_dir=$BACKUP_DIR
	ops_load_conf "$GREEN"
	for s in $(bench_sites "$GREEN"); do
		ops_backup_site "$GREEN" "$s" "$BACKUP_DIR/$s" 1 || warn "Could not back up $s on $(basename "$GREEN") first."
	done
	BACKUP_DIR=$ops_backup_dir
	bench_maintenance "$BLUE" off
	switch_to "$GREEN" "$BLUE" || die "Switching back failed; $(basename "$GREEN") is still live."
	bg_save "$GREEN" STATE=back
	success "$(basename "$BLUE") is live again. $(basename "$GREEN") is stopped; switch to it again with: $SCRIPT_DIR/bluegreen-upgrade.sh switch --bench $GREEN"
}

cmd_build() {
	select_bench BLUE
	ops_load_conf "$BLUE"
	local prod=0 current major py node pybin name
	bench_is_production "$BLUE" && prod=1
	[[ -n "$(bg_get "$BLUE" BLUE)" ]] && die "$BLUE is itself the new bench of an earlier blue/green upgrade; remove the old one first."
	current=$(frappe_major_of_bench "$BLUE")
	info "Old bench: ${C_BOLD}$BLUE${C_RESET} (Frappe $current, $( ((prod)) && echo production || echo development))"
	mapfile -t SITES < <(bench_sites "$BLUE")
	mapfile -t APPS < <(bench_apps "$BLUE" | grep -vx frappe || true)

	if [[ -z "$TARGET" ]]; then
		if [[ "$current" =~ ^[0-9]+$ ]] && remote_ref_exists https://github.com/frappe/frappe "version-$((current + 1))"; then
			TARGET=version-$((current + 1))
		fi
		local -a opts=()
		while read -r br; do [[ -n "$br" ]] && opts+=("$br|Frappe v${br#version-}"); done < <(frappe_release_branches 4)
		opts+=("develop|Unreleased development branch")
		if [[ "${ASSUME_DEFAULTS:-0}" == 1 ]]; then
			[[ -n "$TARGET" ]] || die "No newer release branch than version-$current; pass --to BRANCH."
		else
			local i def=1
			for i in "${!opts[@]}"; do [[ "${opts[$i]%%|*}" == "$TARGET" ]] && def=$((i + 1)); done
			choose TARGET "Upgrade to which version?" "$def" "${opts[@]}"
		fi
	else
		remote_ref_exists https://github.com/frappe/frappe "$TARGET" || die "Branch '$TARGET' was not found in frappe/frappe."
	fi
	major=$(frappe_major_from_ref "$TARGET")
	if [[ "$major" =~ ^[0-9]+$ && "$current" =~ ^[0-9]+$ ]]; then
		((major >= current)) || die "Downgrading ($current -> $major) is not supported by Frappe."
		if ((major > current + 1)); then
			warn "Frappe supports upgrading one major version at a time ($current -> $((current + 1)) -> ...)."
			ask_yes_no "Continue anyway?" n || die "Cancelled."
		fi
	fi
	py=$(python_for_major "$major"); node=$(node_for_major "$major")

	name=${NEW_NAME:-$(basename "$BLUE")-v$major}
	GREEN="$HOME/$name"
	if [[ -e "$GREEN" ]]; then
		# Running the same command again continues a build that stopped half-way.
		[[ "$(bg_get "$GREEN" BLUE)" == "$BLUE" ]] || die "$GREEN already exists. Pick another name with --name."
		case "$(bg_get "$GREEN" STATE)" in
			switched) die "$(basename "$GREEN") is already live. See: $0 status --bench $GREEN" ;;
			copied|back) die "$(basename "$GREEN") is already built. Switch to it with: $0 switch --bench $GREEN" ;;
		esac
		info "Continuing the build of $GREEN."
	else
		valid_bench_name "$name" >/dev/null || die "$(valid_bench_name "$name")"
	fi

	# Branches of the apps on the new bench, and where to get them.
	declare -gA APP_URL=() APP_BR=()
	local a url table
	table=$(printf '   %-24s %-16s %s' APP NOW NEW)
	for a in "${APPS[@]}"; do
		url=$(git -C "$BLUE/apps/$a" remote get-url upstream 2>/dev/null || git -C "$BLUE/apps/$a" remote get-url origin 2>/dev/null || true)
		if [[ -n "$url" ]]; then
			APP_BR[$a]=$(pick_app_branch "$url" "$TARGET") || die "Cannot read the branches of $a from $url."
			APP_URL[$a]=$url
		else
			# No reachable remote (a local app): clone it from the old bench, on its current branch.
			APP_URL[$a]=$BLUE/apps/$a; APP_BR[$a]=$(app_branch "$BLUE" "$a")
		fi
		table+=$'\n'$(printf '   %-24s %-16s %s' "$a" "$(app_branch "$BLUE" "$a")" "${APP_BR[$a]}$([[ "${APP_URL[$a]}" == "$BLUE"/* ]] && echo ' (copied from the old bench)')")
	done

	# Room for a second bench and a copy of every database.
	local need_mb free_mb
	need_mb=$(( $(du -sm "$BLUE" 2>/dev/null | cut -f1) + 1024 ))
	free_mb=$(df -Pm "$HOME" | awk 'NR == 2 { print $4 }')
	ui_details "$(printf '   %-14s %s\n   %-14s %s\n   %-14s %s\n   %-14s %s\n   %-14s %s\n' \
		"Old bench" "$BLUE (Frappe $current)" "New bench" "$GREEN" "Frappe" "$TARGET (Python $py, Node $node)" \
		"Sites" "${SITES[*]:-(none)}" "Disk" "needs about $((need_mb / 1024)) GB, $((free_mb / 1024)) GB free")"$'\n'"$table"
	if ((free_mb < need_mb)); then
		warn "There may not be enough free disk space for a second bench."
		ask_yes_no "Continue anyway?" n || die "Cancelled."
	fi
	if ((prod)); then
		if ((NO_SWITCH)); then info "The new bench is built and the sites copied; the old bench stays live. Switch later with: $0 switch --bench $GREEN"
		else info "After the copy, the old bench goes into maintenance mode, every site is copied again and nginx switches to the new bench."
		fi
	else
		info "Development bench: the sites are copied into the new bench; the old bench is not changed."
	fi
	ask_yes_no "Build $(basename "$GREEN") now?" y || die "Cancelled."
	((prod)) && ensure_sudo
	get_db_root_pw
	resource_guard_start "$HOME"

	# Build the new bench (re-running skips the parts that are done).
	header "Python $py and Node $node"
	install_uv
	pybin=$(install_python "$py")
	install_node "$node"
	if ! is_bench_dir "$GREEN"; then
		header "bench init $name ($TARGET)"
		local -a init=(init --frappe-branch "$TARGET" --python "$pybin" --skip-assets)
		if ((!prod)) && bench init --help 2>/dev/null | grep -q -- '--dev'; then init+=(--dev); fi
		( cd "$HOME" && run bench "${init[@]}" "$name" ) || true
		is_bench_dir "$GREEN" && [[ -x "$GREEN/env/bin/python" ]] || die "bench init failed (see above)."
	fi
	bg_save "$GREEN" "BLUE=$BLUE" STATE=building "MODE=$( ((prod)) && echo production || echo development)"
	bg_save "$BLUE" "GREEN=$GREEN"
	echo "$node" >"$GREEN/.nvmrc"
	ensure_free_bench_ports "$GREEN"
	copy_config "$BLUE/sites/common_site_config.json" "$GREEN/sites/common_site_config.json" "$BENCH_SKIP_KEYS"
	use_node_for_bench "$GREEN"
	for a in "${APPS[@]}"; do
		bench_has_app "$GREEN" "$a" && continue
		header "Getting $a (${APP_BR[$a]})"
		b_in "$GREEN" get-app --skip-assets --branch "${APP_BR[$a]}" "${APP_URL[$a]}" || die "Getting $a failed; fix it and run the same command again."
		bench_has_app "$GREEN" "$a" || die "bench get-app did not add $a."
	done
	header "Building assets"
	( ((prod)) && export NODE_ENV=production; b_in "$GREEN" build ) || die "bench build failed; fix it and run the same command again."
	cat >"$GREEN/.frappe-setup.env" <<ENV
# Written by Frappe-Setup-Scripts
MODE=$( ((prod)) && echo production || echo development)
FRAPPE_BRANCH=$TARGET
PYTHON_VERSION=$py
NODE_VERSION=$node
ENV

	if ((prod && !NO_SWITCH)); then
		do_switch
		return 0
	fi
	copy_all_sites "$BLUE" "$GREEN" || die "Copying the sites failed (see above); fix it and run: $0 switch --bench $GREEN"
	bg_save "$GREEN" STATE=copied
	if ((prod)); then
		success "$(basename "$GREEN") is ready; $(basename "$BLUE") is still live."
		info "Switch (copies the sites again so nothing is lost): $SCRIPT_DIR/bluegreen-upgrade.sh switch --bench $GREEN"
	else
		success "$(basename "$GREEN") is ready, with copies of ${#SITES[@]} site(s)."
		info "Start it with: cd $GREEN && bench start   (web port $(web_port "$GREEN"))"
	fi
}

case "$CMD" in
	build) cmd_build ;;
	switch) cmd_switch ;;
	back) cmd_back ;;
	status) cmd_status ;;
esac
