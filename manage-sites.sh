#!/usr/bin/env bash
# Interactive site manager for a Frappe bench:
# list, create, migrate, back up, restore and remove sites; change a site's Administrator password;
# install/uninstall apps; fetch new apps into the bench; clone a site to a safe staging copy;
# create a custom app on a development bench; set the default site; HTTPS for production benches.
#
# Usage: ./manage-sites.sh [--plain] [--quiet] [bench-path]       (menu)
#        ./manage-sites.sh install-app [options]                   (add apps to an existing site)
#        ./manage-sites.sh clone-site [options]                    (copy a site to a staging site)
#        ./manage-sites.sh new-app [options]                       (new custom app, development only)
# Run ./manage-sites.sh <command> --help for its options.

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/prereqs.sh
. "$SCRIPT_DIR/lib/prereqs.sh"
# shellcheck source=lib/apps.sh
. "$SCRIPT_DIR/lib/apps.sh"
# shellcheck source=lib/sites.sh
. "$SCRIPT_DIR/lib/sites.sh"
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

clone_site_usage() {
	cat <<'EOF'
Usage: ./manage-sites.sh clone-site [options]

Copy a site (database and, by default, uploaded files) into a staging site on the same bench, made
safe to use: outgoing email is muted, the scheduler is paused and turned off, and host_name points at
the copy, so it never emails real customers, runs scheduled jobs or links back to the live site.
The source site is only read (a backup is taken from it). Anything not given is asked; with --yes
nothing is asked. The MariaDB root password comes from DB_ROOT_PASSWORD when set.

      --bench PATH         the bench (asked when there are several; required with --yes then)
      --from SITE          the site to copy (asked when there are several; required with --yes then)
      --to NAME            the new site's name (default: staging.<source>)
      --host-name URL      host_name of the copy (default: https://<new> in production,
                           http://<new>:<port> in development)
      --no-files           copy the database only, not public and private files
      --replace            the target site exists already: replace all its data (refresh a staging copy)
  -y, --yes, --non-interactive   do not ask anything

Examples:
  ./manage-sites.sh clone-site                                     # asks for everything
  DB_ROOT_PASSWORD=... ./manage-sites.sh clone-site --from erp.example.com --to staging.example.com --yes
  ./manage-sites.sh clone-site --from erp.example.com --to staging.example.com --replace --yes
EOF
	echo; ui_flags_help
}

new_app_usage() {
	cat <<'EOF'
Usage: ./manage-sites.sh new-app [options]

Start a custom app on a development bench: bench new-app, install it on a development site and,
optionally, point it at your git repository and push the first commit. Only for development benches
with developer mode on (that is what lets you create DocTypes inside the app). Anything not given is
asked; with --yes nothing is asked (then --app is required).

      --bench PATH         the bench (asked when there are several; required with --yes then)
      --app NAME           app name: lowercase letters, digits and _ (e.g. my_app)
      --title TEXT         app title (default: from the name, My App)
      --description TEXT   one line about the app (default: the title)
      --publisher TEXT     your name or company (default: git user.name)
      --email EMAIL        contact email (default: git user.email)
      --license ID         mit, agpl-3.0, gpl-3.0, ... or custom (default: mit)
      --github-workflow    add a GitHub Actions workflow that runs the app's tests
      --branch NAME        git branch of the app (default: the bench's Frappe branch)
      --site NAME          install the app on this site (asked when there are several)
      --no-install         only create the app; do not install it on a site
      --remote URL         set this git URL as the app's origin remote
      --push               push the first commit to --remote (asked when not given)
  -y, --yes, --non-interactive   do not ask anything

Examples:
  ./manage-sites.sh new-app                                        # asks for everything
  ./manage-sites.sh new-app --app my_app --site dev.localhost --remote git@github.com:me/my_app.git --push --yes
EOF
	echo; ui_flags_help
}

CMD='' SITE_ARG='' APPS_ARG='' URL_ARG='' BRANCH_ARG='' DO_MIGRATE=1 DO_RESTART=1
FROM_ARG='' TO_ARG='' HOST_ARG='' CLONE_FILES=1 CLONE_REPLACE=0
APP_ARG='' TITLE_ARG='' DESC_ARG='' PUBLISHER_ARG='' EMAIL_ARG='' LICENSE_ARG='' WORKFLOW_ARG=''
REMOTE_ARG='' PUSH_ARG='' NO_INSTALL=0
_need_value() { [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || die "$1 needs a value (see --help)."; }
_several_benches() { [[ -z "${BENCH_PATH:-}" ]] && (( $(find_benches | grep -c . || true) > 1 )); }
case "${1:-}" in
	-h|--help)
		sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'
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
			if _several_benches; then
				die "There are several benches on this machine; pick one with --bench PATH."
			fi
		fi
		;;
	clone-site|clone)
		CMD=clone-site; shift
		while (($#)); do
			case "$1" in
				--bench) _need_value "$@"; BENCH_PATH=$2; shift ;;
				--from|--site) _need_value "$@"; FROM_ARG=$2; shift ;;
				--to) _need_value "$@"; TO_ARG=$2; shift ;;
				--host-name|--host) _need_value "$@"; HOST_ARG=$2; shift ;;
				--no-files) CLONE_FILES=0 ;;
				--replace) CLONE_REPLACE=1 ;;
				-y|--yes|--non-interactive) export ASSUME_DEFAULTS=1 ;;
				-h|--help) clone_site_usage; exit 0 ;;
				*) die "Unknown option for clone-site: $1 (see --help)" ;;
			esac
			shift
		done
		if [[ -n "$TO_ARG" ]] && ! _msg=$(valid_clone_target "$TO_ARG" "$FROM_ARG"); then die "--to: $_msg"; fi
		if [[ -n "$HOST_ARG" ]] && ! _msg=$(valid_host_url "$HOST_ARG"); then die "--host-name: $_msg"; fi
		if [[ "${ASSUME_DEFAULTS:-0}" == 1 ]] && _several_benches; then
			die "There are several benches on this machine; pick one with --bench PATH."
		fi
		;;
	new-app|create-app)
		CMD='new-app'; shift
		while (($#)); do
			case "$1" in
				--bench) _need_value "$@"; BENCH_PATH=$2; shift ;;
				--app|--name) _need_value "$@"; APP_ARG=$2; shift ;;
				--title) _need_value "$@"; TITLE_ARG=$2; shift ;;
				--description) _need_value "$@"; DESC_ARG=$2; shift ;;
				--publisher) _need_value "$@"; PUBLISHER_ARG=$2; shift ;;
				--email) _need_value "$@"; EMAIL_ARG=$2; shift ;;
				--license) _need_value "$@"; LICENSE_ARG=$2; shift ;;
				--github-workflow) WORKFLOW_ARG=y ;;
				--branch) _need_value "$@"; BRANCH_ARG=$2; shift ;;
				--site) _need_value "$@"; SITE_ARG=$2; shift ;;
				--no-install) NO_INSTALL=1 ;;
				--remote) _need_value "$@"; REMOTE_ARG=$2; shift ;;
				--push) PUSH_ARG=y ;;
				-y|--yes|--non-interactive) export ASSUME_DEFAULTS=1 ;;
				-h|--help) new_app_usage; exit 0 ;;
				*) die "Unknown option for new-app: $1 (see --help)" ;;
			esac
			shift
		done
		if [[ -n "$APP_ARG" ]] && ! _msg=$(valid_app_name "$APP_ARG"); then die "--app: $_msg"; fi
		if [[ -n "$TITLE_ARG" ]] && ! _msg=$(valid_app_title "$TITLE_ARG"); then die "--title: $_msg"; fi
		if [[ -n "$EMAIL_ARG" ]] && ! _msg=$(valid_email "$EMAIL_ARG"); then die "--email: $_msg"; fi
		if [[ -n "$LICENSE_ARG" && ! "$LICENSE_ARG" =~ ^[a-z0-9][a-z0-9.+-]*$ ]]; then die "--license: use an id like mit, agpl-3.0 or custom."; fi
		if [[ -n "$BRANCH_ARG" ]] && ! git check-ref-format --branch "$BRANCH_ARG" >/dev/null 2>&1; then
			die "--branch: '$BRANCH_ARG' is not a valid branch name."
		fi
		if [[ -n "$REMOTE_ARG" && ! "$REMOTE_ARG" =~ ^(https?://|ssh://|git@[^:]+:|file://|/) ]]; then
			die "--remote: use a git URL like git@github.com:me/my_app.git."
		fi
		[[ -n "$PUSH_ARG" && -z "$REMOTE_ARG" ]] && die "--push needs --remote URL."
		[[ -n "$SITE_ARG" && "$NO_INSTALL" == 1 ]] && die "--site and --no-install contradict each other."
		if [[ "${ASSUME_DEFAULTS:-0}" == 1 ]]; then
			[[ -n "$APP_ARG" ]] || die "Name the app: --app NAME."
			_several_benches && die "There are several benches on this machine; pick one with --bench PATH."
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

# --------------------------------------------------------------------------
# Staging copy of a site
# --------------------------------------------------------------------------
# clone_site: copy FROM_ARG into TO_ARG on the same bench (asked when empty) and make the copy safe:
# outgoing email muted, scheduler paused and off, host_name pointing at the copy.
clone_site() {
	header "Copy a site to a staging site"
	local src=$FROM_ARG dst=$TO_ARG host=$HOST_ARG exists=0 key='' _m
	local -a sites=()
	mapfile -t sites < <(bench_sites "$BENCH")
	((${#sites[@]})) || die "$BENCH has no sites to copy."
	if [[ -n "$src" ]]; then
		[[ " ${sites[*]} " == *" $src "* ]] || die "No site named $src in $BENCH. Sites: ${sites[*]}"
	elif [[ "${ASSUME_DEFAULTS:-0}" == 1 && ${#sites[@]} -gt 1 ]]; then
		die "$BENCH has several sites (${sites[*]}); pick the one to copy with --from SITE."
	else
		pick_site src "Copy which site?" || return 0
	fi
	if [[ -z "$dst" ]]; then ask_valid dst "Name of the staging site" "staging.$src" valid_clone_target "$src"
	elif ! _m=$(valid_clone_target "$dst" "$src"); then die "$_m"
	fi
	[[ -d "$BENCH/sites/$dst" ]] && exists=1
	if ((PROD && !exists)) && _m=$(mb_name_owner "$BENCH" "$dst"); then
		die "$dst is already served by the bench in $_m; nginx can send a name to one bench only."
	fi
	if ((exists && !CLONE_REPLACE)); then
		[[ "${ASSUME_DEFAULTS:-0}" == 1 ]] && die "$dst already exists. Add --replace to overwrite its data with a fresh copy of $src."
		warn "A site named $dst already exists."
		ask_yes_no "Replace ALL data of $dst with a fresh copy of $src?" n || return 0
	fi
	[[ -n "$host" ]] || ask_valid host "host_name of the copy (used in links and emails)" \
		"$(staging_host_url "$dst" "$PROD" "$BENCH")" valid_host_url
	if ((CLONE_FILES)) && ! ask_yes_no "Copy uploaded files (public and private) too?" y; then CLONE_FILES=0; fi

	ui_box "Staging copy" \
		"$(kv From "$src (only read; a backup is taken)")" \
		"$(kv To "$dst$( ((exists)) && echo ' (its current data is replaced)')")" \
		"$(kv Copies "$( ((CLONE_FILES)) && echo 'database, public and private files' || echo 'database only')")" \
		"$(kv Emails 'muted (mute_emails = 1)')" \
		"$(kv Scheduler 'paused and turned off')" \
		"$(kv host_name "$host")"
	ask_yes_no "Make the copy now?" y || return 0
	get_db_root_pw

	# Back up the source into a folder of its own so the files of this copy are easy to find.
	local tmp
	tmp="$BENCH/sites/$src/private/backups/clone-to-$dst-$(date +%Y%m%d-%H%M%S)"
	mkdir -p "$tmp"
	local -a bflags=(--backup-path "$tmp")
	((CLONE_FILES)) && bflags+=(--with-files)
	b --site "$src" backup "${bflags[@]}" || { warn "The backup of $src failed; nothing was copied."; return 1; }
	local db pub priv
	db=$(find "$tmp" -maxdepth 1 -name '*-database.sql*' | head -1)
	pub=$(find "$tmp" -maxdepth 1 -name '*-files.tar*' ! -name '*-private-files.tar*' | head -1)
	priv=$(find "$tmp" -maxdepth 1 -name '*-private-files.tar*' | head -1)
	[[ -n "$db" ]] || { warn "No database backup in $tmp."; return 1; }

	if ((!exists)); then
		local pw
		pw=$(gen_password 24); mask_secret "$pw"   # replaced by the source's users on restore
		b new-site "$dst" --admin-password "$pw" --db-root-password "$DB_ROOT_PW" || return 1
	fi
	# Safety first: these live in the copy's site_config.json, so they hold before any data arrives.
	b --site "$dst" set-config mute_emails 1 || return 1
	b --site "$dst" set-config pause_scheduler 1 || return 1
	# The same encryption key, or saved passwords (email accounts, integrations) cannot be read.
	if key=$(json_value "$BENCH/sites/$src/site_config.json" encryption_key); then
		mask_secret "$key"
		b --site "$dst" set-config encryption_key "$key" || return 1
	fi
	local -a rargs=(--site "$dst" restore "$db" --db-root-password "$DB_ROOT_PW" --force)
	[[ -n "$pub" ]] && rargs+=(--with-public-files "$pub")
	[[ -n "$priv" ]] && rargs+=(--with-private-files "$priv")
	b "${rargs[@]}" || { warn "Restoring into $dst failed. The backup is kept in $tmp."; return 1; }
	# The restored database still says "scheduler enabled"; turn it off there too.
	b --site "$dst" disable-scheduler || return 1
	b --site "$dst" set-config host_name "$host" || return 1
	b --site "$dst" clear-cache || true
	rm -rf "$tmp"

	if ((!PROD)); then
		if site_dev_mode "$BENCH" "$src"; then b --site "$dst" set-config developer_mode 1 || true; fi
		[[ "$dst" == *.localhost ]] || { ask_yes_no "Add $dst to /etc/hosts?" y && b --site "$dst" add-to-hosts; } || true
	fi
	after_site_change
	success "$dst is a copy of $src. Log in with the same users and passwords as on $src."
	info "Emails stay muted and the scheduler stays off on $dst until you change mute_emails / pause_scheduler (./bench-config.sh)."
	if ((PROD)); then info "Point $dst's DNS at this server, then use 'Set up HTTPS' for it."; fi
	return 0
}

# --------------------------------------------------------------------------
# Custom app scaffolding (development benches)
# --------------------------------------------------------------------------
# bench_with_answers <answers-file> <bench-args...>: bench reading its prompts from a file.
bench_with_answers() { local f=$1; shift; bench "$@" <"$f"; }

# create_new_app: bench new-app, install on a development site, set up the git remote.
create_new_app() {
	header "Create a custom app"
	((PROD)) && die "new-app is for development benches; this is a production bench. Create apps on a development bench, push them to git, then install them here with install-app."
	if ! bench_dev_mode "$BENCH"; then
		warn "Developer mode is off on this bench. It is what lets you create DocTypes inside your app."
		[[ "${ASSUME_DEFAULTS:-0}" == 1 ]] && die "Turn developer mode on first (./bench-config.sh, General > developer_mode), or run without --yes."
		ask_yes_no "Turn developer mode on for the whole bench?" y || return 0
		b set-config -g developer_mode 1
	fi
	local name=$APP_ARG title=$TITLE_ARG desc=$DESC_ARG publisher=$PUBLISHER_ARG email=$EMAIL_ARG
	local license=$LICENSE_ARG workflow=$WORKFLOW_ARG branch=$BRANCH_ARG remote=$REMOTE_ARG push=$PUSH_ARG
	local site=$SITE_ARG _m
	if [[ -z "$name" ]]; then ask_valid name "App name (lowercase letters, digits and _, like my_app)" "" valid_app_name "$BENCH"
	elif ! _m=$(valid_app_name "$name" "$BENCH"); then die "$_m"
	fi

	# The site comes first, so an unattended run stops before it creates anything.
	local -a sites=()
	mapfile -t sites < <(bench_sites "$BENCH")
	if ((NO_INSTALL)); then site=''
	elif [[ -n "$site" ]]; then
		[[ " ${sites[*]} " == *" $site "* ]] || die "No site named $site in $BENCH. Sites: ${sites[*]}"
	elif ((${#sites[@]} == 0)); then
		warn "This bench has no sites yet; the app is only created. Install it later with: ./manage-sites.sh install-app --app $name"
	elif ((${#sites[@]} == 1)); then site=${sites[0]}
	elif [[ "${ASSUME_DEFAULTS:-0}" == 1 ]]; then
		die "$BENCH has several sites (${sites[*]}); pick one with --site NAME, or --no-install."
	else
		choose site "Install $name on which site?" 1 "${sites[@]}" "none|do not install it yet"
		[[ "$site" == none ]] && site=''
	fi

	local def_pub def_mail
	def_pub=$(git config --get user.name 2>/dev/null || id -un)
	def_mail=$(git config --get user.email 2>/dev/null || echo "$(id -un)@example.com")
	[[ -n "$title" ]] || ask_valid title "App title" "$(app_title_from_name "$name")" valid_app_title
	[[ -n "$desc" ]] || ask desc "One line about the app" "$title"
	[[ -n "$publisher" ]] || ask publisher "Publisher (you or your company)" "$def_pub"
	[[ -n "$email" ]] || ask_valid email "Publisher email" "$def_mail" valid_email
	[[ -n "$license" ]] || choose license "License" 1 "mit|MIT, permissive" "agpl-3.0|GNU AGPL v3, like Frappe and ERPNext" "gpl-3.0|GNU GPL v3"
	if [[ -z "$workflow" ]]; then
		if ask_yes_no "Add a GitHub Actions workflow that runs the app's tests?" n; then workflow=y; else workflow=n; fi
	fi
	local def_branch
	def_branch=$(git -C "$BENCH/apps/frappe" symbolic-ref --short HEAD 2>/dev/null || echo develop)
	[[ -n "$branch" ]] || ask branch "Git branch of the app" "$def_branch"
	git check-ref-format --branch "$branch" >/dev/null 2>&1 || die "'$branch' is not a valid branch name."

	local answers
	answers=$(mktemp)
	new_app_answers "$title" "$desc" "$publisher" "$email" "$license" "$workflow" "$branch" >"$answers"
	info "Creating $name: '$title' by $publisher <$email>, $license license, branch $branch."
	local rc=0
	( cd "$BENCH" && run bench_with_answers "$answers" new-app "$name" ) || rc=$?
	rm -f "$answers"
	((rc == 0)) || { warn "bench new-app failed (exit $rc)."; return 1; }
	local dir="$BENCH/apps/$name"
	[[ -d "$dir" ]] || { warn "bench new-app did not create $dir."; return 1; }
	# Frappe 15 does not ask for a branch; rename git's default branch to the one chosen.
	if git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then
		local cur
		cur=$(git -C "$dir" symbolic-ref --short HEAD 2>/dev/null || true)
		[[ -n "$cur" && "$cur" != "$branch" ]] && run git -C "$dir" branch -m "$cur" "$branch"
	fi

	if [[ -z "$remote" && "${ASSUME_DEFAULTS:-0}" != 1 ]]; then
		ask_optional remote "Git URL of the app's repository (empty: set it up later)" ""
		if [[ -n "$remote" && ! "$remote" =~ ^(https?://|ssh://|git@[^:]+:|file://|/) ]]; then
			warn "$remote does not look like a git URL; skipping the remote."; remote=''
		fi
	fi
	if [[ -n "$remote" ]]; then
		if git -C "$dir" remote get-url origin >/dev/null 2>&1; then run git -C "$dir" remote set-url origin "$remote"
		else run git -C "$dir" remote add origin "$remote"
		fi
		if [[ -z "$push" && "${ASSUME_DEFAULTS:-0}" != 1 ]] && ask_yes_no "Push the first commit to $remote now? (the repository should be empty)" y; then push=y; fi
		if [[ "$push" == y ]]; then
			run git -C "$dir" push -u origin "$branch" \
				|| warn "The push failed. Check the repository and your git credentials, then run: cd $dir && git push -u origin $branch"
		fi
	fi

	if [[ -n "$site" ]]; then
		if ! site_dev_mode "$BENCH" "$site"; then
			info "Turning developer mode on for $site, so you can create DocTypes in $name there."
			b --site "$site" set-config developer_mode 1
		fi
		install_on_site "$site" "$name" || return 1
	fi
	success "$name is ready in $dir."
	info "Next: start the bench (bench start), open ${site:-your site} and create DocTypes in the module '$title'. They are saved as files in $dir, so commit them with git."
	return 0
}

case "$CMD" in
	install-app) cmd_install_app; exit 0 ;;
	clone-site) clone_site; exit 0 ;;
	new-app) create_new_app; exit 0 ;;
esac

# --------------------------------------------------------------------------
# Menu
# --------------------------------------------------------------------------
# The menu is built before each choice: "new-app" appears once developer mode is on.
build_menu() {
	menu_opts=(
		"list|List sites and their apps"
		"create|Create a new site"
		"clone|Copy a site to a staging site (emails muted, scheduler off)"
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
		bench_dev_mode "$BENCH" && menu_opts+=("new-app|Create a custom app (bench new-app) and install it")
		menu_opts+=("devmode|Toggle developer mode for a site")
	fi
	menu_opts+=("quit|Exit")
}

list_sites
while true; do
	echo >&2
	build_menu
	choose ACTION "What do you want to do? (bench: $BENCH)" 1 "${menu_opts[@]}"
	# Ask for the MariaDB password here (not in the subshell) so it is remembered between actions.
	case "$ACTION" in create|clone|restore|remove) get_db_root_pw ;; esac
	# Each action runs in a subshell so a failed bench command returns to the menu.
	case "$ACTION" in
		quit) break ;;
		list) list_sites ;;
		create) ( create_site ) || warn "Site creation did not finish." ;;
		clone) ( clone_site ) || warn "The staging copy did not finish." ;;
		new-app) ( create_new_app ) || warn "Creating the app did not finish." ;;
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
