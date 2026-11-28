#!/usr/bin/env bash
# Interactive site manager for a Frappe bench:
# list, create, migrate, back up, restore and remove sites; change a site's Administrator password;
# install/uninstall apps; fetch new apps into the bench; set the default site; HTTPS for production benches.
#
# Usage: ./manage-sites.sh [--plain] [--quiet] [bench-path]       (menu)
#        ./manage-sites.sh install-app [options]                   (add apps to an existing site)
# Run ./manage-sites.sh install-app --help for its options.

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/prereqs.sh
. "$SCRIPT_DIR/lib/prereqs.sh"
# shellcheck source=lib/apps.sh
. "$SCRIPT_DIR/lib/apps.sh"
strict_mode
FSS_ARGS="$*"
ui_parse_flags "$@"; set -- "${FSS_REST_ARGS[@]}"

install_app_usage() {
	cat <<'EOF'
Usage: ./manage-sites.sh install-app [options]

Fetch an app into a bench (bench get-app) when it is not there yet, install it on an existing site
(bench install-app), migrate the site and, on a production bench, restart it. Anything not given
on the command line is asked; with --yes nothing is asked.

      --bench PATH         the bench (asked when there are several; required with --yes then)
      --site NAME          the site (asked when there are several; required with --yes then)
      --app LIST           official apps, comma separated (e.g. hrms or erpnext,crm); apps they need
                           (hrms needs erpnext) are fetched and installed too. An app that is already
                           in the bench can be named here even when it is not an official one.
      --app-url URL        an app from any git URL (your own or a third-party app)
      --branch BRANCH      branch or tag for --app-url, or for the apps named in --app
                           (default: the branch that matches the bench's Frappe version)
      --no-migrate         skip bench migrate after installing
      --no-restart         do not restart a production bench afterwards
  -y, --yes, --non-interactive   do not ask anything

Examples:
  ./manage-sites.sh install-app --bench ~/frappe-bench --site erp.example.com --app hrms --yes
  ./manage-sites.sh install-app --site dev.localhost --app-url https://github.com/me/my_app --branch main
EOF
	echo; ui_flags_help
}

CMD='' SITE_ARG='' APPS_ARG='' URL_ARG='' BRANCH_ARG='' DO_MIGRATE=1 DO_RESTART=1
_need_value() { [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || die "$1 needs a value (see --help)."; }
case "${1:-}" in
	-h|--help)
		sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'
		echo; ui_flags_help
		exit 0 ;;
	install-app|add-app)
		CMD=install-app; shift
		while (($#)); do
			case "$1" in
				--bench) _need_value "$@"; BENCH_PATH=$2; shift ;;
				--site) _need_value "$@"; SITE_ARG=$2; shift ;;
				--app|--apps) _need_value "$@"; APPS_ARG=$2; shift ;;
				--app-url|--url) _need_value "$@"; URL_ARG=$2; shift ;;
				--branch) _need_value "$@"; BRANCH_ARG=$2; shift ;;
				--no-migrate) DO_MIGRATE=0 ;;
				--no-restart) DO_RESTART=0 ;;
				-y|--yes|--non-interactive) export ASSUME_DEFAULTS=1 ;;
				-h|--help) install_app_usage; exit 0 ;;
				*) die "Unknown option for install-app: $1 (see --help)" ;;
			esac
			shift
		done
		if [[ -n "$URL_ARG" ]] && ! _msg=$(valid_git_url "$URL_ARG"); then die "$_msg"; fi
		if [[ -n "$BRANCH_ARG" && -n "$APPS_ARG" && -n "$URL_ARG" ]]; then
			die "--branch is ambiguous with both --app and --app-url; run the command once for each."
		fi
		if [[ "${ASSUME_DEFAULTS:-0}" == 1 ]]; then
			[[ -n "$APPS_ARG$URL_ARG" ]] || die "Say which app to install: --app NAME or --app-url URL."
			if [[ -z "${BENCH_PATH:-}" ]] && (( $(find_benches | grep -c . || true) > 1 )); then
				die "There are several benches on this machine; pick one with --bench PATH."
			fi
		fi
		;;
	-*) die "Unknown option: $1 (see --help)" ;;
	'') ;;
	*) BENCH_PATH=$1 ;;
esac

setup_logging manage-sites
ui_set_title "Frappe Setup Scripts · Site manager"
header "Frappe site manager"
is_root && die "Run this script as the user that owns the bench, not as root."
detect_os
wsl_strip_windows_path
load_runtime_env
command -v bench >/dev/null 2>&1 || die "bench is not installed for $(id -un). Run ./install.sh first."
select_bench BENCH
resource_guard_start "$BENCH"
use_node_for_bench "$BENCH"
PROD=0; bench_is_production "$BENCH" && PROD=1
DB_ROOT_PW=${DB_ROOT_PASSWORD:-}
mask_secret "$DB_ROOT_PW"
ensure_bench_redis "$BENCH"

# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------
b() { with_bench "$BENCH" "$@"; }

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

# pick_site <varname> [prompt]
pick_site() {
	local __var=$1 __prompt=${2:-Which site?}
	local -a sites=()
	mapfile -t sites < <(bench_sites "$BENCH")
	((${#sites[@]})) || { warn "This bench has no sites yet."; return 1; }
	local __s
	if ((${#sites[@]} == 1)); then __s=${sites[0]}; info "Site: ${C_BOLD}$__s${C_RESET}"
	else choose __s "$__prompt" 1 "${sites[@]}"
	fi
	printf -v "$__var" '%s' "$__s"
}

site_installed_apps() { site_apps "$BENCH" "$1"; }

after_site_change() {
	((PROD)) || return 0
	info "Reloading nginx and bench processes for the new configuration."
	reload_production "$BENCH"
	show_site_ports
}

# show_site_ports: on a bench that serves sites by port (no DNS multitenancy), say which port each
# site is on, since a new site does not get port 80.
show_site_ports() {
	grep -qs '"dns_multitenant"[[:space:]]*:[[:space:]]*\(1\|true\)' "$BENCH/sites/common_site_config.json" && return 0
	local port site out='' ip
	ip=$(hostname -I 2>/dev/null | awk '{print $1}')
	while read -r port site; do
		out+="   $site  http://${ip:-this-server}:$port"$'\n'
	done < <(mb_nginx_site_ports "$BENCH/config/nginx.conf")
	[[ -n "$out" ]] && ui_details "Sites are served by port:"$'\n'"${out%$'\n'}"
	return 0
}

# --------------------------------------------------------------------------
# Actions
# --------------------------------------------------------------------------
list_sites() {
	header "Sites in $BENCH"
	local s def='' apps
	[[ -f "$BENCH/sites/currentsite.txt" ]] && def=$(cat "$BENCH/sites/currentsite.txt")
	def=${def:-$(grep -oE '"default_site"\s*:\s*"[^"]+"' "$BENCH/sites/common_site_config.json" 2>/dev/null | grep -oE '"[^"]+"$' | tr -d '"' || true)}
	local any=0 out=''
	while read -r s; do
		[[ -z "$s" ]] && continue
		any=1
		apps=$(site_installed_apps "$s" | tr '\n' ' ')
		out+=$(printf '   %s%-32s%s %s%s' "${C_BOLD}" "$s" "${C_RESET}" "${apps:-frappe only}" "$([[ "$s" == "$def" ]] && printf '  %s(default)%s' "$C_GREEN" "$C_RESET")")$'\n'
	done < <(bench_sites "$BENCH")
	((any)) || out="   (no sites)"
	ui_details "${out%$'\n'}"
}

create_site() {
	header "Create a site"
	local site admin_pw def_name apps_opts=() apps=() a
	if ((PROD)); then def_name=$(hostname -f 2>/dev/null || cat /etc/hostname 2>/dev/null || echo site1.local); else def_name="site$(( $(bench_sites "$BENCH" | wc -l) + 1 )).localhost"; fi
	if ((PROD)); then
		ask_valid site "Site name" "$def_name" valid_site_name_on_server "$BENCH"
	else
		ask_valid site "Site name" "$def_name" valid_site_name "$BENCH"
	fi
	ask_new_password admin_pw "Administrator password for $site" "" "$( ((PROD)) && echo 8 || echo 4)" "$site" "${site%%.*}"
	get_db_root_pw
	mapfile -t apps_opts < <(bench_apps "$BENCH" | grep -vx frappe || true)
	if ((${#apps_opts[@]})); then
		choose_multi apps "Install which apps on $site?" "a" "${apps_opts[@]}"
		mapfile -t apps < <(resolve_app_deps "${apps[@]}")
	fi
	local args=(new-site "$site" --admin-password "$admin_pw" --db-root-password "$DB_ROOT_PW")
	for a in "${apps[@]}"; do args+=(--install-app "$a"); done
	b "${args[@]}"
	check_site_apps "$BENCH" "$site" "${apps[@]}" || true
	local gen
	if gen=$(generated_secret "Administrator password for $site"); then show_secret_once "Administrator password for $site" "$gen"; fi
	if ((!PROD)); then
		grep -q '"developer_mode"\s*:\s*1' "$BENCH/sites/common_site_config.json" 2>/dev/null && b --site "$site" set-config developer_mode 1
		[[ "$site" == *.localhost ]] || { ask_yes_no "Add $site to /etc/hosts?" y && b --site "$site" add-to-hosts; }
	fi
	ask_yes_no "Make $site the default site?" "$([[ -s "$BENCH/sites/currentsite.txt" ]] && echo n || echo y)" && b use "$site"
	after_site_change
	success "Site $site created."
}

# --------------------------------------------------------------------------
# Apps: fetch into the bench, install on a site
# --------------------------------------------------------------------------
FRAPPE_BRANCH=$(app_branch "$BENCH" frappe)

# fetch_catalog_app <app> [branch]: bench get-app for an official app, unless it is already in the bench.
fetch_catalog_app() {
	local app=$1 branch=${2:-} url
	if bench_has_app "$BENCH" "$app"; then
		info "$app is already in the bench (branch $(app_branch "$BENCH" "$app"))."
		return 0
	fi
	url=$(app_repo "$app")
	if [[ -z "$branch" ]]; then
		branch=$(pick_app_branch "$url" "$FRAPPE_BRANCH") || { warn "Cannot read the branches of $url."; return 1; }
		ask branch "Branch for $app (frappe is on $FRAPPE_BRANCH)" "$branch"
	fi
	b get-app --branch "$branch" "$url"
	bench_has_app "$BENCH" "$app" || { warn "bench get-app did not add $app to the bench."; return 1; }
}

# fetch_url_app <url> [branch]: bench get-app for an app from any git URL, unless the bench already
# has it. Sets FETCHED_APP to the app's name (which can differ from the repository name).
FETCHED_APP=''
fetch_url_app() {
	local url=$1 branch=${2:-} a
	if FETCHED_APP=$(bench_app_for_url "$BENCH" "$url"); then
		info "$url is already in the bench as $FETCHED_APP (branch $(app_branch "$BENCH" "$FETCHED_APP"))."
		return 0
	fi
	local guess
	guess=$(basename "${url%.git}")
	if bench_has_app "$BENCH" "$guess"; then
		warn "The bench already has an app named $guess, fetched from somewhere else."
		warn "Remove it first (bench remove-app $guess) or name it with --app $guess to install that one."
		return 1
	fi
	if [[ -z "$branch" ]]; then
		branch=$(pick_app_branch "$url" "$FRAPPE_BRANCH" || echo main)
		ask branch "Branch or tag of $guess (frappe is on $FRAPPE_BRANCH)" "$branch"
	fi
	local -a before=()
	mapfile -t before < <(find "$BENCH/apps" -mindepth 1 -maxdepth 1 -type d -printf '%f\n')
	b get-app --branch "$branch" "$url"
	if FETCHED_APP=$(bench_app_for_url "$BENCH" "$url"); then return 0; fi
	# Fall back to the folder get-app created (apps whose remote is not the URL we passed).
	while IFS= read -r a; do
		[[ " ${before[*]} " == *" $a "* ]] || FETCHED_APP=$a
	done < <(find "$BENCH/apps" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort)
	[[ -n "$FETCHED_APP" ]] || { warn "bench get-app did not add $url to the bench."; return 1; }
}

# fetch_apps <branch> <app...>: fetch official (or already present) apps and the apps they need.
# Prints nothing; sets FETCHED_APPS to the apps in install order. <branch> applies to the named apps.
FETCHED_APPS=()
fetch_apps() {
	local branch=$1 app; shift
	local -a named=("$@") chain=()
	FETCHED_APPS=()
	for app in "${named[@]}"; do
		app_in_catalog "$app" || bench_has_app "$BENCH" "$app" \
			|| die "$app is not an official app and is not in this bench. Use --app-url with its git URL."
	done
	mapfile -t chain < <(resolve_app_deps "${named[@]}")
	for app in "${chain[@]}"; do
		if [[ " ${named[*]} " == *" $app "* ]]; then fetch_catalog_app "$app" "$branch"
		else info "$app is needed by ${named[*]}."; fetch_catalog_app "$app"
		fi
		FETCHED_APPS+=("$app")
	done
}

# restart_after_app_change: production benches serve the new app only after a restart.
restart_after_app_change() {
	if ((PROD)); then
		((DO_RESTART)) || { warn "Not restarting (--no-restart). Run: cd $BENCH && bench restart"; return 0; }
		info "Restarting the bench so the web and background workers load the new apps."
		b restart || reload_production "$BENCH"
	else
		info "If 'bench start' is running, restart it so the development server loads the new apps."
	fi
}

# install_on_site <site> <app...>: install-app for the apps not yet on the site, migrate, restart.
install_on_site() {
	local site=$1 a; shift
	local -a installed=() todo=()
	mapfile -t installed < <(site_installed_apps "$site")
	for a in "$@"; do
		if [[ " ${installed[*]} " == *" $a "* ]]; then info "$a is already installed on $site."
		elif [[ " ${todo[*]} " != *" $a "* ]]; then todo+=("$a")
		fi
	done
	if ((${#todo[@]} == 0)); then success "Nothing to install: $* already on $site."; return 0; fi
	b --site "$site" install-app "${todo[@]}"
	check_site_apps "$BENCH" "$site" "${todo[@]}" || return 1
	if ((DO_MIGRATE)); then b --site "$site" migrate; fi
	restart_after_app_change
	success "Installed ${todo[*]} on $site."
}

# choose_new_app: menu of official apps not yet in the bench, plus "from a git URL".
# Sets APPS_ARG or URL_ARG.
choose_new_app() {
	local src a
	local -a opts=()
	while IFS= read -r a; do
		bench_has_app "$BENCH" "${a%%|*}" || opts+=("$a")
	done < <(catalog_menu_options)
	opts+=("custom|Another app from a git URL")
	choose src "Which app?" 1 "${opts[@]}"
	if [[ "$src" == custom ]]; then ask_valid URL_ARG "Git URL of the app" "" valid_git_url
	else APPS_ARG=$src
	fi
}

# get_and_install <site-or-empty>: fetch APPS_ARG / URL_ARG into the bench, then install on a site.
get_and_install() {
	local site=$1 a
	local -a apps=()
	if [[ -n "$URL_ARG" ]]; then
		fetch_url_app "$URL_ARG" "$BRANCH_ARG"
		apps+=("$FETCHED_APP")
	fi
	if [[ -n "$APPS_ARG" ]]; then
		local -a named=()
		mapfile -t named < <(tr -s ', ' '\n' <<<"$APPS_ARG" | sed '/^$/d')
		fetch_apps "$BRANCH_ARG" "${named[@]}"
		apps=("${FETCHED_APPS[@]}" "${apps[@]}")
	fi
	((${#apps[@]})) || die "No app to install."
	if [[ -z "$site" ]]; then
		if ! ask_yes_no "Install ${apps[*]} on a site now?" y; then
			((PROD)) && restart_after_app_change
			success "${apps[*]} added to the bench."
			return 0
		fi
		pick_site site "Install ${apps[*]} on which site?" || return 0
	fi
	install_on_site "$site" "${apps[@]}"
}

# Non-interactive entry point: ./manage-sites.sh install-app [--site ...] [--app ... | --app-url ...]
cmd_install_app() {
	header "Install apps on a site"
	local site=$SITE_ARG
	local -a sites=()
	mapfile -t sites < <(bench_sites "$BENCH")
	((${#sites[@]})) || die "$BENCH has no sites yet. Create one first (./manage-sites.sh, then 'Create a new site')."
	if [[ -n "$site" ]]; then
		[[ " ${sites[*]} " == *" $site "* ]] || die "No site named $site in $BENCH. Sites: ${sites[*]}"
	elif [[ "${ASSUME_DEFAULTS:-0}" == 1 && ${#sites[@]} -gt 1 ]]; then
		die "$BENCH has several sites (${sites[*]}); pick one with --site NAME."
	else
		pick_site site "Install apps on which site?"
	fi
	if [[ -z "$APPS_ARG$URL_ARG" ]]; then
		local -a available=() pick=() installed=()
		local a
		mapfile -t installed < <(site_installed_apps "$site")
		while read -r a; do
			[[ "$a" == frappe || " ${installed[*]} " == *" $a "* ]] || available+=("$a")
		done < <(bench_apps "$BENCH")
		local how=new
		if ((${#available[@]})); then
			choose how "Install an app that is already in the bench, or get a new one?" 1 \
				"bench|already in the bench: ${available[*]}" "new|get a new app (official or from a git URL)"
		fi
		if [[ "$how" == bench ]]; then
			choose_multi pick "Install which apps on $site?" "" "${available[@]}"
			((${#pick[@]})) || return 0
			APPS_ARG=$(IFS=,; echo "${pick[*]}")
		else
			choose_new_app
		fi
	fi
	get_and_install "$site"
}

install_app_on_site() {
	header "Install apps on a site"
	local site a
	pick_site site || return 0
	local -a installed=() available=() pick=()
	mapfile -t installed < <(site_installed_apps "$site")
	while read -r a; do
		[[ "$a" == frappe || " ${installed[*]} " == *" $a "* ]] && continue
		available+=("$a")
	done < <(bench_apps "$BENCH")
	((${#available[@]})) || { warn "Every app in this bench is already installed on $site. Use 'Get a new app' first."; return 0; }
	choose_multi pick "Install which apps on $site?" "" "${available[@]}"
	((${#pick[@]})) || return 0
	mapfile -t pick < <(resolve_app_deps "${pick[@]}")
	install_on_site "$site" "${pick[@]}"
}

uninstall_app_from_site() {
	header "Uninstall an app from a site"
	local site app
	pick_site site || return 0
	local -a installed=()
	mapfile -t installed < <(site_installed_apps "$site")
	((${#installed[@]})) || { warn "Only frappe is installed on $site."; return 0; }
	choose app "Uninstall which app from $site?" 1 "${installed[@]}"
	warn "This deletes all of $app's DocTypes and data from $site."
	ask_yes_no "Take a backup first?" y && b --site "$site" backup --with-files
	ask_yes_no "Really uninstall $app from $site?" n || return 0
	b --site "$site" uninstall-app "$app" --yes --no-backup
	success "$app uninstalled from $site."
}

get_new_app() {
	header "Get a new app into the bench"
	APPS_ARG='' URL_ARG='' BRANCH_ARG=''
	choose_new_app
	get_and_install ''
}

migrate_site() {
	header "Migrate sites"
	local site
	local -a sites=()
	mapfile -t sites < <(bench_sites "$BENCH")
	((${#sites[@]})) || { warn "No sites."; return 0; }
	choose site "Migrate which site?" 1 "all|every site in the bench" "${sites[@]}"
	if [[ "$site" == all ]]; then
		for site in "${sites[@]}"; do header "Migrating $site"; b --site "$site" migrate; done
	else
		b --site "$site" migrate
	fi
	success "Migration finished."
}

backup_site() {
	header "Back up sites"
	local site s
	local -a sites=() flags=()
	mapfile -t sites < <(bench_sites "$BENCH")
	((${#sites[@]})) || { warn "No sites."; return 0; }
	choose site "Back up which site?" 1 "all|every site in the bench" "${sites[@]}"
	ask_yes_no "Include uploaded (public and private) files?" y && flags+=(--with-files)
	ask_yes_no "Compress file backups (.tgz)?" y && [[ " ${flags[*]} " == *" --with-files "* ]] && flags+=(--compress)
	[[ "$site" == all ]] || sites=("$site")
	for s in "${sites[@]}"; do
		header "Backing up $s"
		b --site "$s" backup "${flags[@]}"
		info "Saved in $BENCH/sites/$s/private/backups:"
		# shellcheck disable=SC2012
		ls -1t "$BENCH/sites/$s/private/backups" 2>/dev/null | head -4 | sed 's/^/     /' >&2 || true
	done
	success "Backup finished."
}

restore_site() {
	header "Restore a site from backup"
	local site db file pub priv
	pick_site site "Restore into which site? (create it first if needed)" || return 0
	local dir="$BENCH/sites/$site/private/backups"
	local -a dbs=()
	mapfile -t dbs < <(ls -1t "$dir"/*.sql.gz "$dir"/*.sql 2>/dev/null || true)
	if ((${#dbs[@]})); then
		dbs+=("other|enter a path")
		choose db "Which database backup?" 1 "${dbs[@]}"
	else
		db=other
	fi
	[[ "$db" == other ]] && ask db "Path to the database backup (.sql or .sql.gz)"
	[[ -f "$db" ]] || { warn "File not found: $db"; return 1; }
	local stem=${db%-database.sql.gz}; stem=${stem%-database.sql}
	local -a args=(--site "$site" restore "$db")
	for file in "$stem"-files.tar "$stem"-files.tgz; do [[ -f "$file" ]] && pub=$file; done
	for file in "$stem"-private-files.tar "$stem"-private-files.tgz; do [[ -f "$file" ]] && priv=$file; done
	if [[ -n "${pub:-}" ]] && ask_yes_no "Restore public files from $(basename "$pub")?" y; then args+=(--with-public-files "$pub"); fi
	if [[ -n "${priv:-}" ]] && ask_yes_no "Restore private files from $(basename "$priv")?" y; then args+=(--with-private-files "$priv"); fi
	warn "Restoring replaces ALL current data of $site."
	ask_yes_no "Continue?" n || return 0
	get_db_root_pw
	args+=(--db-root-password "$DB_ROOT_PW" --force)
	b "${args[@]}"
	b --site "$site" migrate
	success "$site restored."
}

remove_site() {
	header "Remove a site"
	local site confirm
	pick_site site "Remove which site?" || return 0
	warn "This drops the database of $site and moves its folder to $BENCH/archived/sites."
	local -a flags=()
	ask_yes_no "Take a final backup first?" y || flags+=(--no-backup)
	ask confirm "Type the site name to confirm"
	[[ "$confirm" == "$site" ]] || { warn "Name did not match; nothing removed."; return 0; }
	get_db_root_pw
	b drop-site "$site" --db-root-password "$DB_ROOT_PW" "${flags[@]}" --force
	[[ -f "$BENCH/sites/currentsite.txt" && "$(cat "$BENCH/sites/currentsite.txt")" == "$site" ]] && rm -f "$BENCH/sites/currentsite.txt"
	after_site_change
	success "$site removed."
}

change_admin_password() {
	header "Change the Administrator password"
	local site pw gen label
	pick_site site "Change the Administrator password of which site?" || return 0
	label="New Administrator password for $site"
	ask_new_password pw "$label" "" "$( ((PROD)) && echo 8 || echo 4)" "$site" "${site%%.*}"
	local -a args=(--site "$site" set-admin-password)
	ask_yes_no "Also log out everyone who is logged in to $site?" n && args+=(--logout-all-sessions)
	b "${args[@]}" "$pw"
	if gen=$(generated_secret "$label"); then show_secret_once "$label" "$gen"; fi
	success "The Administrator password of $site was changed."
}

set_default_site() {
	local site
	pick_site site "Make which site the default?" || return 0
	b use "$site"
	success "$site is now the default site."
}

toggle_developer_mode() {
	local site cur
	pick_site site || return 0
	# shellcheck disable=SC2015
	cur=$(cd "$BENCH" && bench --site "$site" show-config -f json 2>/dev/null | grep -oE '"developer_mode"\s*:\s*[01]' | grep -oE '[01]$' || true)
	if [[ "$cur" == 1 ]]; then
		ask_yes_no "Developer mode is ON for $site. Turn it off?" y && b --site "$site" set-config developer_mode 0
	else
		ask_yes_no "Developer mode is OFF for $site. Turn it on?" y && b --site "$site" set-config developer_mode 1
	fi
	b --site "$site" clear-cache
}

setup_https() {
	header "HTTPS with Let's Encrypt"
	local site
	pick_site site || return 0
	if ! grep -q '"dns_multitenant"\s*:\s*true' "$BENCH/sites/common_site_config.json" 2>/dev/null; then
		warn "Let's Encrypt needs DNS multitenancy (sites served by their domain name)."
		ask_yes_no "Turn on DNS multitenancy and regenerate nginx config?" y || return 0
		b config dns_multitenant on
		reload_production "$BENCH"
	fi
	command -v certbot >/dev/null 2>&1 || case "$OS_FAMILY" in
		debian) apt_install certbot ;;
		arch) pacman_install certbot ;;
	esac
	ensure_sudo
	( cd "$BENCH" && run as_root env "PATH=$PATH" "$(command -v bench)" setup lets-encrypt "$site" )
	success "HTTPS configured for $site."
}

if [[ "$CMD" == install-app ]]; then
	cmd_install_app
	exit 0
fi

# --------------------------------------------------------------------------
# Menu
# --------------------------------------------------------------------------
menu_opts=(
	"list|List sites and their apps"
	"create|Create a new site"
	"install-app|Install apps on a site"
	"uninstall-app|Uninstall an app from a site"
	"get-app|Get a new app and install it on a site"
	"migrate|Migrate (update) a site or all sites"
	"backup|Back up a site or all sites"
	"restore|Restore a site from a backup"
	"remove|Remove (drop) a site"
	"admin-password|Change a site's Administrator password"
	"default|Set the default site"
	"config|Bench settings (workers, ports, developer mode, ...)"
)
if ((PROD)); then
	menu_opts+=("https|Set up HTTPS (Let's Encrypt) for a site")
else
	menu_opts+=("devmode|Toggle developer mode for a site")
fi
menu_opts+=("quit|Exit")

list_sites
while true; do
	echo >&2
	choose ACTION "What do you want to do? (bench: $BENCH)" 1 "${menu_opts[@]}"
	# Ask for the MariaDB password here (not in the subshell) so it is remembered between actions.
	case "$ACTION" in create|restore|remove) get_db_root_pw ;; esac
	# Each action runs in a subshell so a failed bench command returns to the menu.
	case "$ACTION" in
		quit) break ;;
		list) list_sites ;;
		create) ( create_site ) || warn "Site creation did not finish." ;;
		install-app) ( install_app_on_site ) || warn "App install did not finish." ;;
		uninstall-app) ( uninstall_app_from_site ) || warn "Uninstall did not finish." ;;
		get-app) ( get_new_app ) || warn "Getting the app did not finish." ;;
		migrate) ( migrate_site ) || warn "Migration did not finish." ;;
		backup) ( backup_site ) || warn "Backup did not finish." ;;
		restore) ( restore_site ) || warn "Restore did not finish." ;;
		remove) ( remove_site ) || warn "Removal did not finish." ;;
		admin-password) ( change_admin_password ) || warn "The password was not changed." ;;
		default) ( set_default_site ) || true ;;
		config) bash "$SCRIPT_DIR/bench-config.sh" "$BENCH" || warn "Bench settings closed with an error." ;;
		devmode) ( toggle_developer_mode ) || true ;;
		https) ( setup_https ) || warn "HTTPS setup did not finish." ;;
	esac
	[[ "${ASSUME_DEFAULTS:-0}" == 1 ]] && break
	# Dialog boxes would hide the action's output; let the user read it first.
	if tui_active && [[ "$ACTION" != list ]]; then pause; fi
	# In dialog mode the menu shows the current sites at the top.
	if tui_active && [[ "$ACTION" != list ]]; then list_sites 2>/dev/null; fi
done
success "Bye."
