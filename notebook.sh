#!/usr/bin/env bash
# A Frappe DEVELOPMENT bench inside a Google Colab or Kaggle notebook (or any root shell without
# systemd, such as a plain container). Not for production: the machine is temporary, and the site
# is reachable by anyone who has the tunnel address.
#
# Usage: ./notebook.sh <command> [options]      (notebooks/frappe-dev.ipynb runs these for you)
#
#   up         everything in one go: restore the newest snapshot (or install a new bench), install
#              the custom app, start the bench in the background and open a tunnel
#   install    install a development bench with install.sh (MariaDB, Redis, Python, Node, bench, site)
#   restore    put a snapshot back on a fresh machine (packages are installed again, then the bench,
#              its tools and the database are unpacked); much faster than a new install
#   save       snapshot the bench, its tools and the database to persistent storage
#   autosave   save every N minutes in the background (--every N, --stop)
#   app        get a custom app from git (private repositories: GIT_TOKEN) and install it on the site
#   start | stop | restart   the background `bench start` (logs: ./notebook.sh logs)
#   tunnel     a public https address for the site (Cloudflare quick tunnel); --stop closes it
#   status     what runs, the addresses, the snapshots
#   bench ...  run any bench command as the bench user, in the bench, e.g. ./notebook.sh bench migrate
#   logs [bench|tunnel|autosave]   the last lines of a log
#   port       print the bench's web port (for Colab's built-in proxy)
#   credentials   print the generated passwords (do not share a notebook with this output)
#
# Run ./notebook.sh <command> --help for the options of a command.

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/prereqs.sh
. "$SCRIPT_DIR/lib/prereqs.sh"
# shellcheck source=lib/apps.sh
. "$SCRIPT_DIR/lib/apps.sh"
# shellcheck source=lib/unattended.sh
. "$SCRIPT_DIR/lib/unattended.sh"
# shellcheck source=lib/notebook.sh
. "$SCRIPT_DIR/lib/notebook.sh"
strict_mode
FSS_ARGS="$*"

usage() { sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; }

options_help() {
	cat <<'EOF'
Options (commands use the ones that apply to them; the choices of the last run are remembered):
  --user NAME            Linux user that owns the bench (default: frappe; created when missing)
  --bench NAME           bench directory in that user's home (default: frappe-bench)
  --site NAME            site (default: dev.localhost)
  --frappe-branch REF    install: version-16, version-15, develop, a tag, or latest (default)
  --apps LIST            install: official apps, comma separated (e.g. erpnext,hrms)
  --app-url URL          up/install/app: a custom app's git URL (repeatable with app)
  --app-branch BRANCH    up/install/app: its branch or tag (default: matched to Frappe, else main)
  --app NAME             app: an official app, or one already in the bench
  --store DIR            save/restore/autosave: snapshot folder (default: Google Drive on Colab,
                         /kaggle/working on Kaggle, ~/frappe-notebook elsewhere)
  --from FILE            restore: this snapshot instead of the newest one in --store
  --keep N               save: snapshots to keep (default 2)
  --fresh                up: install a new bench even when a snapshot exists
  --force                restore: replace a bench that already exists here
  --no-watch | --watch   start: leave out (or include) `bench watch`, the asset rebuilder (default: include)
  --no-start             up: do not start the bench
  --no-tunnel            up: do not open a tunnel
  --no-sql               save: skip the per-site SQL dumps (the database files are saved anyway)
  --every MINUTES        autosave: interval (default 30)
  --stop                 tunnel/autosave: stop it

Environment (set them from the notebook's secrets, never as arguments):
  GIT_TOKEN              access token for private app repositories (https URLs); GIT_TOKEN_USER
                         overrides the user name that goes with it (x-access-token on GitHub,
                         oauth2 on GitLab, x-token-auth on Bitbucket)
  ADMIN_PASSWORD         Administrator password of the new site (generated when not set)
  DB_ROOT_PASSWORD       MariaDB root password (generated when not set)
  FSS_NB_STORE           same as --store
EOF
}

# --------------------------------------------------------------------------
# Command line
# --------------------------------------------------------------------------
CMD=${1:-}
[[ -n "$CMD" ]] || { usage; exit 0; }
shift
case "$CMD" in -h|--help|help) usage; echo; options_help; exit 0 ;; esac

OPT_USER='' OPT_BENCH='' OPT_SITE='' FRAPPE_BRANCH_ARG=latest APPS_ARG='' APP_ARG='' APP_BRANCH_ARG=''
OPT_STORE='' FROM_ARG='' KEEP=2 FRESH=0 FORCE=0 WATCH_ARG='' NO_START=0 NO_TUNNEL=0 NO_SQL=0 EVERY=30 STOP=0
APP_URLS=() BENCH_ARGS=()
need_value() { [[ $# -ge 2 && -n "$2" ]] || die "$1 needs a value (see ./notebook.sh --help)."; }
if [[ "$CMD" == bench ]]; then
	BENCH_ARGS=("$@"); set --
elif [[ "$CMD" == logs && $# -gt 0 && "$1" != -* ]]; then
	BENCH_ARGS=("$1"); shift
fi
while (($#)); do
	case "$1" in
		--user) need_value "$@"; OPT_USER=$2; shift ;;
		--bench) need_value "$@"; OPT_BENCH=$2; shift ;;
		--site) need_value "$@"; OPT_SITE=$2; shift ;;
		--frappe-branch) need_value "$@"; FRAPPE_BRANCH_ARG=$2; shift ;;
		--apps) need_value "$@"; APPS_ARG=$2; shift ;;
		--app-url|--url) need_value "$@"; APP_URLS+=("$2"); shift ;;
		--app-branch|--branch) need_value "$@"; APP_BRANCH_ARG=$2; shift ;;
		--app) need_value "$@"; APP_ARG=$2; shift ;;
		--store) need_value "$@"; OPT_STORE=$2; shift ;;
		--from) need_value "$@"; FROM_ARG=$2; shift ;;
		--keep) need_value "$@"; KEEP=$2; shift ;;
		--fresh) FRESH=1 ;;
		--force) FORCE=1 ;;
		--watch) WATCH_ARG=1 ;;
		--no-watch) WATCH_ARG=0 ;;
		--no-start) NO_START=1 ;;
		--no-tunnel) NO_TUNNEL=1 ;;
		--no-sql) NO_SQL=1 ;;
		--every) need_value "$@"; EVERY=$2; shift ;;
		--stop) STOP=1 ;;
		-y|--yes) ;;  # notebook.sh never asks
		-h|--help) usage; echo; options_help; exit 0 ;;
		*) die "Unknown option for $CMD: $1 (see ./notebook.sh --help)" ;;
	esac
	shift
done
case "$CMD" in
	up|install|restore|save|autosave|app|start|stop|restart|tunnel|status|bench|logs|credentials|port) ;;
	*) die "Unknown command: $CMD (see ./notebook.sh --help)" ;;
esac
[[ "$KEEP" =~ ^[1-9][0-9]*$ ]] || die "--keep needs a number of 1 or more."
[[ "$EVERY" =~ ^[1-9][0-9]*$ ]] || die "--every needs a number of minutes."
if [[ -n "$OPT_SITE" ]] && ! _msg=$(valid_hostname_like "$OPT_SITE"); then die "--site: $_msg"; fi
if [[ -n "$OPT_USER" ]] && ! _msg=$(valid_username "$OPT_USER"); then die "--user: $_msg"; fi
if [[ -n "$OPT_BENCH" && ! "$OPT_BENCH" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
	die "--bench takes a directory name in the user's home, such as frappe-bench."
fi
for _u in "${APP_URLS[@]}"; do
	[[ "$_u" =~ ^(https?://|ssh://|git@[^:]+:|file://|/) ]] || die "--app-url: use a git URL like https://github.com/owner/my_app."
done
if ((${#APP_URLS[@]} > 1)) && [[ -n "$APP_BRANCH_ARG" ]]; then
	die "--app-branch is ambiguous with several --app-url; run './notebook.sh app' once for each app."
fi
if [[ "$CMD" == app && -z "$APP_ARG" ]] && ((${#APP_URLS[@]} == 0)); then
	die "Say which app: --app-url URL (custom app) or --app NAME (official app)."
fi
# Tokens never reach the log or the screen, not even the copy of the command line in the log.
mask_secret "${GIT_TOKEN:-}"
for _u in "${APP_URLS[@]}"; do
	if _t=$(nb_url_token "$_u"); then mask_secret "$_t"; fi
done

# --------------------------------------------------------------------------
# Settings: options > environment > the last run's choices > defaults
# --------------------------------------------------------------------------
PLATFORM=$(nb_platform)
NB_CONF=${FSS_NB_CONF:-${XDG_STATE_HOME:-$HOME/.local/state}/frappe-setup-scripts/notebook.conf}
NB_USER=${OPT_USER:-${NB_USER:-}}
NB_SITE=${OPT_SITE:-${NB_SITE:-}}
NB_STORE=${OPT_STORE:-${FSS_NB_STORE:-${NB_STORE:-}}}
NB_WATCH=${WATCH_ARG:-${NB_WATCH:-}}
[[ -n "$OPT_BENCH" ]] && NB_BENCH=''
nb_load_conf "$NB_CONF"
if [[ -z "$NB_USER" ]]; then
	if is_root; then NB_USER=frappe; else NB_USER=$(id -un); fi
fi
NB_HOME=${FSS_NB_HOME:-$(getent passwd "$NB_USER" 2>/dev/null | cut -d: -f6 || true)}
[[ -n "$NB_HOME" ]] || NB_HOME="/home/$NB_USER"
if [[ -n "$OPT_BENCH" ]]; then NB_BENCH="$NB_HOME/$OPT_BENCH"; fi
NB_BENCH=${NB_BENCH:-$NB_HOME/frappe-bench}
NB_SITE=${NB_SITE:-dev.localhost}
NB_STORE=${NB_STORE:-$(nb_default_store "$PLATFORM")}
NB_WATCH=${NB_WATCH:-1}
BENCH_NAME=$(basename "$NB_BENCH")
RUN_DIR="$NB_BENCH/.notebook"
NB_STATE_DIR=$(dirname "$NB_CONF")
DATADIR=${FSS_NB_DATADIR:-/var/lib/mysql}

# Commands that only print something do not need a log of their own.
case "$CMD" in
	bench|logs|credentials|status|port) ;;
	*)
		setup_logging notebook
		ui_set_title "Frappe Setup Scripts · Notebook"
		header "Frappe development bench in a notebook ($(nb_platform_title "$PLATFORM"))"
		warn "Development only: this machine is temporary, and anyone with the tunnel address reaches the site."
		;;
esac

remember() { NB_USER=$NB_USER NB_BENCH=$NB_BENCH NB_SITE=$NB_SITE NB_STORE=$NB_STORE NB_WATCH=$NB_WATCH nb_save_conf "$NB_CONF"; }

# --------------------------------------------------------------------------
# Running things as the bench user
# --------------------------------------------------------------------------
# The bench user's PATH: uv tools (bench) and the Node version the bench is pinned to.
# shellcheck disable=SC2016  # expanded by the inner shell
NB_USER_SH='export PATH="$HOME/.local/bin:$PATH" NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
if [ -s "$NVM_DIR/nvm.sh" ]; then
	. "$NVM_DIR/nvm.sh" --no-use
	nvm use --silent "$(cat "$NB_BENCH/.nvmrc" 2>/dev/null || echo default)" >/dev/null 2>&1 || nvm use --silent default >/dev/null 2>&1 || true
fi
cd "$NB_BENCH" 2>/dev/null || cd "$HOME" 2>/dev/null || true
exec "$@"'

# as_bench_user <cmd...>: run a command as the bench user, inside the bench directory.
as_bench_user() {
	local -a envs=("NB_BENCH=$NB_BENCH" "NO_COLOR=${NO_COLOR:-}" "FSS_UI=plain" "GIT_TERMINAL_PROMPT=0"
		"FSS_GUARD=${FSS_GUARD:-1}" "FSS_LOG_DIR=$NB_HOME/frappe-setup-logs")
	[[ -n "${DB_ROOT_PASSWORD:-}" ]] && envs+=("DB_ROOT_PASSWORD=$DB_ROOT_PASSWORD")
	if [[ "$(id -un)" == "$NB_USER" ]]; then
		env "${envs[@]}" bash -c "$NB_USER_SH" notebook "$@"
	else
		sudo -u "$NB_USER" -H env "${envs[@]}" bash -c "$NB_USER_SH" notebook "$@"
	fi
}
b() { as_bench_user bench "$@"; }

need_bench() {
	is_bench_dir "$NB_BENCH" || die "There is no bench at $NB_BENCH yet. Run: ./notebook.sh up (or install / restore)."
}
need_root() { is_root || die "'$CMD' needs root (notebooks run as root; elsewhere use sudo)."; }

# The scripts must be readable by the bench user (a notebook keeps them in /root or /content).
user_scripts_dir() {
	if [[ "$(id -un)" == "$NB_USER" ]]; then echo "$SCRIPT_DIR"; return 0; fi
	local dest="$NB_HOME/Frappe-Setup-Scripts"
	if [[ "$SCRIPT_DIR" != "$dest" ]]; then
		rm -rf "$dest" && cp -a "$SCRIPT_DIR" "$dest" && chown -R "$NB_USER:" "$dest"
	fi
	echo "$dest"
}

ensure_user() {
	id "$NB_USER" >/dev/null 2>&1 && return 0
	need_root
	run useradd -m -s /bin/bash "$NB_USER"
	NB_HOME=$(getent passwd "$NB_USER" | cut -d: -f6)
}

# setup_git_token <url...>: let git (as the bench user) read private https repositories with
# GIT_TOKEN, or a token written into the URL. Prints the URLs with any token taken out.
setup_git_token() {
	local url token t clean cred="$NB_HOME/.git-credentials" used=0
	for url in "$@"; do
		token=${GIT_TOKEN:-}
		if t=$(nb_url_token "$url"); then token=$t; fi
		clean=$(nb_strip_url_credentials "$url")
		if [[ -n "$token" && "$clean" == http*://* ]]; then
			nb_store_credential "$cred" "$clean" "$token" || continue
			used=1
		fi
		printf '%s\n' "$clean"
	done
	if ((used)); then
		[[ "$(id -un)" == "$NB_USER" ]] || chown "$NB_USER:" "$cred"
		as_bench_user git config --global credential.helper store
		info "Saved the access token for git in $cred (only $NB_USER can read it; snapshots leave it out)."
	fi
}

# --------------------------------------------------------------------------
# Database and Redis
# --------------------------------------------------------------------------
db_ping() { mariadb-admin ping >/dev/null 2>&1 || mysqladmin ping >/dev/null 2>&1; }

db_start() {
	db_ping && return 0
	if ! is_root; then warn "MariaDB is not running, and only root can start it."; return 1; fi
	detect_os >/dev/null 2>&1 || true
	start_mariadb
}

db_stop() {
	db_ping || return 0
	mariadb-admin shutdown >/dev/null 2>&1 || mysqladmin shutdown >/dev/null 2>&1 \
		|| service mariadb stop >/dev/null 2>&1 || true
	local _
	for _ in $(seq 1 30); do db_ping || return 0; sleep 1; done
	die "MariaDB did not stop."
}

mariabackup_bin() { command -v mariadb-backup || command -v mariabackup; }

# install_notebook_extras: packages notebook.sh itself uses (hot database copies, faster gzip).
install_notebook_extras() {
	is_root || return 0
	detect_os >/dev/null 2>&1 || true
	[[ "$OS_FAMILY" == debian ]] || return 0
	apt_install mariadb-backup pigz || warn "Could not install mariadb-backup/pigz; snapshots stop MariaDB briefly instead."
}

redis_confs() { find "$NB_BENCH/config" -maxdepth 1 -name 'redis_*.conf' 2>/dev/null | sort || true; }

redis_start() {
	local conf port
	while IFS= read -r conf; do
		port=$(awk '$1 == "port" { print $2; exit }' "$conf")
		[[ -n "$port" ]] || continue
		redis_port_up "$port" && continue
		as_bench_user redis-server "$conf" --daemonize yes >/dev/null
	done < <(redis_confs)
}

redis_stop() {
	local conf port
	while IFS= read -r conf; do
		port=$(awk '$1 == "port" { print $2; exit }' "$conf")
		[[ -n "$port" ]] && redis-cli -p "$port" shutdown nosave >/dev/null 2>&1 || true
	done < <(redis_confs)
}

# --------------------------------------------------------------------------
# bench start in the background
# --------------------------------------------------------------------------
web_port() { bc_get "$(bc_common_file "$NB_BENCH")" webserver_port 2>/dev/null || echo 8000; }
local_url() { printf 'http://127.0.0.1:%s\n' "$(web_port)"; }
bench_running() { nb_pid_alive "$RUN_DIR/bench.pid"; }

cmd_start() {
	need_bench
	if bench_running; then info "The bench is already running: $(local_url)"; return 0; fi
	db_start || true
	as_bench_user mkdir -p "$RUN_DIR"
	redis_start
	[[ -f "$NB_BENCH/Procfile" ]] || b setup procfile <<<y
	nb_procfile "$NB_BENCH/Procfile" "$NB_SITE" "$NB_WATCH" >"$RUN_DIR/Procfile.tmp"
	[[ "$(id -un)" == "$NB_USER" ]] || chown "$NB_USER:" "$RUN_DIR/Procfile.tmp"
	mv -f "$RUN_DIR/Procfile.tmp" "$RUN_DIR/Procfile"
	((NB_WATCH)) || info "Not running 'bench watch' (--no-watch): after changing JS/CSS, run ./notebook.sh bench build --app <app>."
	info "Starting 'bench start' in the background (log: $RUN_DIR/bench.log)."
	# shellcheck disable=SC2016  # expanded by the inner shell
	as_bench_user bash -c 'nohup setsid bench start --procfile "$1" >>"$2" 2>&1 </dev/null & echo $! >"$3"' \
		notebook "$RUN_DIR/Procfile" "$RUN_DIR/bench.log" "$RUN_DIR/bench.pid"
	local url
	url="$(local_url)/api/method/ping"
	if nb_wait_http "$url" "${FSS_NB_START_TIMEOUT:-180}"; then
		success "The site answers at $(local_url) (serving $NB_SITE)."
	else
		tail -n 30 "$RUN_DIR/bench.log" >&2 || true
		bench_running || die "bench start stopped (see the log above)."
		die "The site did not answer within ${FSS_NB_START_TIMEOUT:-180} seconds. See ./notebook.sh logs bench."
	fi
}

cmd_stop() {
	nb_stop_pidfile "$RUN_DIR/bench.pid" "bench (bench start)"
	redis_stop
}

# --------------------------------------------------------------------------
# Tunnel
# --------------------------------------------------------------------------
cmd_tunnel() {
	local pidfile="$RUN_DIR/tunnel.pid" log="$RUN_DIR/tunnel.log" bin url _
	if ((STOP)); then nb_stop_pidfile "$pidfile" tunnel; return 0; fi
	need_bench
	if nb_pid_alive "$pidfile" && url=$(nb_tunnel_url "$log"); then
		print_url "$url"; return 0
	fi
	nb_stop_pidfile "$pidfile" "old tunnel"
	bin=$(nb_install_cloudflared "${FSS_NB_TOOLS:-$NB_STATE_DIR/bin}") || die "No tunnel: cloudflared is not available."
	as_bench_user mkdir -p "$RUN_DIR"
	: >"$log"
	info "Opening a Cloudflare quick tunnel to $(local_url). Quick tunnels are for testing and development; see https://www.cloudflare.com/website-terms/"
	nohup setsid "$bin" tunnel --no-autoupdate --url "$(local_url)" >>"$log" 2>&1 </dev/null &
	echo $! >"$pidfile"
	for _ in $(seq 1 60); do
		url=$(nb_tunnel_url "$log") && break
		nb_pid_alive "$pidfile" || break
		sleep 1
	done
	if [[ -z "${url:-}" ]]; then
		tail -n 20 "$log" >&2 || true
		die "The tunnel did not start (see above). The site still works inside the machine at $(local_url)."
	fi
	# Links in emails, redirects and the print view use the site's host_name.
	b --site "$NB_SITE" set-config host_name "$url" >/dev/null || warn "Could not set host_name of $NB_SITE."
	print_url "$url"
}

print_url() {
	printf '\n%s%s  %s  %s\n\n' "${C_GREEN}${C_BOLD}" "Open:" "$1" "${C_RESET}" >&2
	info "Log in as Administrator. Live updates (socket.io) do not pass through the tunnel; reload the page to see them."
}

# --------------------------------------------------------------------------
# Install, custom apps
# --------------------------------------------------------------------------
cmd_install() {
	if is_bench_dir "$NB_BENCH"; then info "$NB_BENCH already exists; not installing again."; return 0; fi
	if ! is_root && [[ "$(id -un)" != "$NB_USER" ]]; then die "Run install as root, or as $NB_USER."; fi
	is_root && ensure_user
	local -a urls=()
	((${#APP_URLS[@]})) && mapfile -t urls < <(setup_git_token "${APP_URLS[@]}")
	ensure_install_passwords
	local conf branches=''
	conf=$(mktemp "${TMPDIR:-/tmp}/fss-notebook-XXXXXX.conf")
	on_exit "rm -f '$conf'"
	if [[ -n "$APP_BRANCH_ARG" && ${#urls[@]} -eq 1 ]]; then branches="$(basename "${urls[0]%.git}")=$APP_BRANCH_ARG"; fi
	save_answers "$conf" MODE=development "FRAPPE_BRANCH=$FRAPPE_BRANCH_ARG" "APPS=$APPS_ARG" \
		"CUSTOM_APPS=${urls[*]}" "APP_BRANCHES=$branches" "BENCH_NAME=$BENCH_NAME" "SITE_NAME=$NB_SITE" \
		SITE_APPS=all "FRAPPE_USER=$NB_USER"
	chmod 644 "$conf"
	remember
	info "Installing a development bench with install.sh (usually 15 to 30 minutes)."
	FSS_UI=plain ASSUME_DEFAULTS=1 bash "$SCRIPT_DIR/install.sh" --yes --config "$conf" \
		|| die "install.sh did not finish. Run the same cell again: finished steps are skipped."
	install_notebook_extras
	success "Installed $NB_BENCH with the site $NB_SITE."
}

cmd_app() {
	need_bench
	local -a urls=() args=(install-app --bench "$NB_BENCH" --site "$NB_SITE" --yes)
	((${#APP_URLS[@]})) && mapfile -t urls < <(setup_git_token "${APP_URLS[@]}")
	local scripts u
	scripts=$(user_scripts_dir)
	db_start || true
	# Remember this now: the development server can exit while the app is installed (its reloader
	# sees new files, and honcho then stops every process), and it still has to come back.
	local was_running=0
	bench_running && was_running=1
	[[ -n "$APP_BRANCH_ARG" ]] && args+=(--branch "$APP_BRANCH_ARG")
	if [[ -n "$APP_ARG" ]]; then
		as_bench_user bash "$scripts/manage-sites.sh" "${args[@]}" --app "$APP_ARG" </dev/null || die "Installing $APP_ARG failed."
	fi
	for u in "${urls[@]}"; do
		as_bench_user bash "$scripts/manage-sites.sh" "${args[@]}" --app-url "$u" </dev/null || die "Installing the app from $u failed."
	done
	((was_running)) || return 0
	if bench_running; then
		info "Restarting the bench so it loads the new app."
	else
		warn "bench start stopped while the app was installed; starting it again. Last lines of its log:"
		tail -n 15 "$RUN_DIR/bench.log" >&2 || true
	fi
	cmd_stop; cmd_start
}

# --------------------------------------------------------------------------
# Snapshots
# --------------------------------------------------------------------------
# Paths inside a snapshot: the bench user's home (bench, uv Python, Node, bench CLI, passwords) at
# its own path, the database files as nb-mysql/, and frappe-notebook.manifest.
snapshot_excludes() {
	local h=${NB_HOME#/}
	printf '%s\n' "--exclude=$h/.cache" "--exclude=$h/.git-credentials" "--exclude=$h/.npm/_cacache" \
		"--exclude=${NB_BENCH#/}/.notebook" "--exclude=${NB_BENCH#/}/logs/*.log" "--exclude=*/node_modules/.cache"
}

cmd_save() {
	need_bench
	local problem
	problem=$(nb_store_problem "$PLATFORM" "$NB_STORE")
	[[ -z "$problem" ]] || die "$problem"
	mkdir -p "$NB_STORE"
	local with_db=${FSS_NB_DB_SNAPSHOT:-1}
	((with_db)) && ! is_root && die "Saving the database needs root (notebooks run as root)."
	local tmp name restart=0 mode=none rc=0
	tmp=$(mktemp -d "${TMPDIR:-/tmp}/fss-snapshot-XXXXXX")
	on_exit "rm -rf '$tmp'"
	if ((!NO_SQL)) && db_ping; then
		info "SQL dumps of every site (kept inside the bench, a fallback for the database files)."
		b --site all backup || warn "bench backup failed; continuing with the database files."
	fi
	if ((with_db)); then
		local mb
		if mb=$(mariabackup_bin) && db_ping \
			&& run "$mb" --backup --target-dir="$tmp/nb-mysql" --user=root >/dev/null 2>&1 \
			&& run "$mb" --prepare --target-dir="$tmp/nb-mysql" >/dev/null 2>&1; then
			mode=hot
			info "Copied the database while it runs (mariadb-backup)."
		else
			rm -rf "$tmp/nb-mysql"
			info "Stopping the bench and MariaDB for a moment to copy the database files."
			bench_running && restart=1 && cmd_stop
			db_stop
			on_exit "db_start >/dev/null 2>&1 || true"
			cp -a "$DATADIR" "$tmp/nb-mysql"
			db_start
			mode=cold
		fi
	fi
	{
		echo "format=1"
		echo "created=$(date '+%F %T %z')"
		echo "platform=$PLATFORM"
		echo "user=$NB_USER"
		echo "home=$NB_HOME"
		echo "bench=$NB_BENCH"
		echo "site=$NB_SITE"
		echo "db=$mode"
		echo "mariadb=$(mariadb_version)"
		echo "os=$(. /etc/os-release 2>/dev/null && echo "${ID:-}-${VERSION_ID:-}")"
		echo "frappe=$(app_branch "$NB_BENCH" frappe)"
		echo "apps=$(bench_apps "$NB_BENCH" | tr '\n' ' ')"
	} >"$tmp/frappe-notebook.manifest"
	name=$(nb_snapshot_name "$BENCH_NAME")
	local -a members=("${NB_HOME#/}") excl=() zip=(-z)
	# A bench outside the user's home (tests, unusual setups) is saved too.
	[[ "$NB_BENCH/" == "$NB_HOME/"* ]] || members+=("${NB_BENCH#/}")
	mapfile -t excl < <(snapshot_excludes)
	command -v pigz >/dev/null 2>&1 && zip=(--use-compress-program=pigz)
	info "Writing $NB_STORE/$name ..."
	local -a extra=(frappe-notebook.manifest)
	[[ -d "$tmp/nb-mysql" ]] && extra+=(nb-mysql)
	tar -C / "${zip[@]}" -cf "$NB_STORE/$name.partial" --warning=no-file-changed --warning=no-file-removed \
		"${excl[@]}" "${members[@]}" -C "$tmp" "${extra[@]}" || rc=$?
	# Exit status 1 only means a file changed while it was read (a log, the running bench).
	((rc <= 1)) || { rm -f "$NB_STORE/$name.partial"; die "Writing the snapshot failed (tar exit $rc)."; }
	mv -f "$NB_STORE/$name.partial" "$NB_STORE/$name"
	((restart)) && cmd_start
	nb_prune_snapshots "$NB_STORE" "$BENCH_NAME" "$KEEP"
	remember
	success "Saved $NB_STORE/$name ($(du -h "$NB_STORE/$name" | cut -f1))."
	if [[ "$PLATFORM" == kaggle ]]; then
		info "Kaggle keeps /kaggle/working only when you save a version, or with Settings > Persistence > Files."
	fi
}

pick_snapshot() {
	if [[ -n "$FROM_ARG" ]]; then
		[[ -f "$FROM_ARG" ]] || die "Snapshot not found: $FROM_ARG"
		echo "$FROM_ARG"; return 0
	fi
	nb_snapshot_candidates "$PLATFORM" "$NB_STORE" "$BENCH_NAME" | head -1 | grep .
}

cmd_restore() {
	local snap manifest
	snap=$(pick_snapshot) || { warn "No snapshot of $BENCH_NAME in $NB_STORE."; return 1; }
	if is_bench_dir "$NB_BENCH" && ((!FORCE)); then
		die "$NB_BENCH already exists. Restoring would replace it: add --force."
	fi
	need_root
	info "Restoring $snap"
	manifest=$(tar -xzf "$snap" -O frappe-notebook.manifest 2>/dev/null) || die "$snap is not a notebook snapshot (no manifest)."
	local m_user m_home m_bench m_site m_db m_os
	m_user=$(nb_manifest_value "$manifest" user) m_home=$(nb_manifest_value "$manifest" home)
	m_bench=$(nb_manifest_value "$manifest" bench) m_site=$(nb_manifest_value "$manifest" site)
	m_db=$(nb_manifest_value "$manifest" db) m_os=$(nb_manifest_value "$manifest" os)
	[[ -n "$m_user" && -n "$m_home" && -n "$m_bench" ]] || die "The snapshot's manifest is incomplete."
	info "Snapshot of $m_bench (site $m_site) from $(nb_manifest_value "$manifest" created), made on $(nb_manifest_value "$manifest" platform)."
	local here
	here=$(. /etc/os-release 2>/dev/null && echo "${ID:-}-${VERSION_ID:-}")
	[[ -z "$m_os" || "$m_os" == "$here" ]] || warn "The snapshot was made on $m_os and this machine runs $here; MariaDB may need an upgrade."
	NB_USER=$m_user NB_BENCH=$m_bench NB_SITE=${m_site:-$NB_SITE} BENCH_NAME=$(basename "$m_bench") RUN_DIR="$m_bench/.notebook"

	if [[ "${FSS_NB_SKIP_PACKAGES:-0}" != 1 ]]; then
		require_supported_os
		install_base_packages development
		if [[ "$m_db" != none ]]; then install_mariadb_server; fi
		install_notebook_extras
		install_wkhtmltopdf || warn "wkhtmltopdf did not install; PDFs will not render."
	fi
	if ! id "$NB_USER" >/dev/null 2>&1; then
		run useradd -m -d "$m_home" -s /bin/bash "$NB_USER"
	fi
	NB_HOME=$m_home
	info "Unpacking the bench and its tools into $NB_HOME"
	rm -rf "$NB_BENCH"
	tar -C / -xzpf "$snap" --exclude=frappe-notebook.manifest --exclude='nb-mysql' --exclude='nb-mysql/*' \
		|| die "Unpacking $snap failed."
	if [[ "$m_db" != none ]]; then
		info "Putting the database files back ($DATADIR)"
		local tmp
		tmp=$(mktemp -d "${TMPDIR:-/tmp}/fss-restore-XXXXXX")
		on_exit "rm -rf '$tmp'"
		tar -C "$tmp" -xzpf "$snap" nb-mysql || die "The snapshot has no database files."
		db_stop
		find "$DATADIR" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
		cp -a "$tmp/nb-mysql/." "$DATADIR/"
		chown -R mysql:mysql "$DATADIR" 2>/dev/null || true
		if ! db_start; then
			error "MariaDB does not start with the restored files."
			die "Each site's SQL dump is in $NB_BENCH/sites/<site>/private/backups; restore one with: ./notebook.sh bench --site $NB_SITE restore <file>"
		fi
		mariadb-upgrade >/dev/null 2>&1 || true
	fi
	remember
	success "Restored $NB_BENCH (site $NB_SITE)."
}

cmd_autosave() {
	local pidfile="$NB_STATE_DIR/autosave.pid" log="$NB_STATE_DIR/autosave.log"
	if ((STOP)); then nb_stop_pidfile "$pidfile" autosave; return 0; fi
	need_bench
	local problem
	problem=$(nb_store_problem "$PLATFORM" "$NB_STORE")
	[[ -z "$problem" ]] || die "$problem"
	nb_stop_pidfile "$pidfile" "previous autosave"
	mkdir -p "$NB_STATE_DIR"
	# shellcheck disable=SC2016  # expanded by the loop's shell
	nohup setsid bash -c 'while sleep "$1"; do bash "$2" save --keep "$3" --store "$4" >>"$5" 2>&1; done' \
		autosave "$((EVERY * 60))" "$SCRIPT_DIR/notebook.sh" "$KEEP" "$NB_STORE" "$log" </dev/null >/dev/null 2>&1 &
	echo $! >"$pidfile"
	remember
	success "Saving a snapshot every $EVERY minutes to $NB_STORE (log: $log). Stop with: ./notebook.sh autosave --stop"
}

# --------------------------------------------------------------------------
# Status, logs, credentials
# --------------------------------------------------------------------------
cmd_status() {
	local url='' s
	printf '%-12s %s\n' Platform "$(nb_platform_title "$PLATFORM")"
	printf '%-12s %s\n' Bench "$NB_BENCH$(is_bench_dir "$NB_BENCH" || echo '  (not installed)')"
	printf '%-12s %s\n' Site "$NB_SITE"
	printf '%-12s %s\n' User "$NB_USER"
	if bench_running; then
		printf '%-12s %s\n' Running "yes, $(local_url) $(nb_http_ok "$(local_url)/api/method/ping" && echo '(answers)' || echo '(not answering yet)')"
	else
		printf '%-12s %s\n' Running no
	fi
	if nb_pid_alive "$RUN_DIR/tunnel.pid" && url=$(nb_tunnel_url "$RUN_DIR/tunnel.log"); then
		printf '%-12s %s\n' Tunnel "$url"
	else
		printf '%-12s %s\n' Tunnel none
	fi
	printf '%-12s %s\n' Autosave "$(nb_pid_alive "$NB_STATE_DIR/autosave.pid" && echo on || echo off)"
	printf '%-12s %s\n' Snapshots "$NB_STORE"
	while IFS= read -r s; do
		[[ -n "$s" ]] && printf '%-12s %s  %s\n' '' "$(basename "$s")" "$(du -h "$s" | cut -f1)"
	done < <(nb_snapshot_candidates "$PLATFORM" "$NB_STORE" "$BENCH_NAME")
	return 0
}

cmd_logs() {
	local which=${BENCH_ARGS[0]:-bench} f
	case "$which" in
		bench) f="$RUN_DIR/bench.log" ;;
		tunnel) f="$RUN_DIR/tunnel.log" ;;
		autosave) f="$NB_STATE_DIR/autosave.log" ;;
		*) die "logs: bench, tunnel or autosave." ;;
	esac
	[[ -f "$f" ]] || die "No log yet: $f"
	tail -n "${FSS_NB_LOG_LINES:-60}" "$f"
}

cmd_credentials() {
	local f found=0
	for f in "$(nb_password_file)" "$NB_HOME/.frappe-credentials/$BENCH_NAME.txt"; do
		[[ -r "$f" ]] || continue
		((found)) || echo "Do not share or save a notebook with this output." >&2
		found=1
		cat "$f"
	done
	if ((!found)); then
		echo "No generated passwords for $BENCH_NAME (you set them yourself, e.g. ADMIN_PASSWORD from the notebook's secrets)."
	fi
}

# --------------------------------------------------------------------------
# up: the notebook's main cell
# --------------------------------------------------------------------------
cmd_up() {
	local fresh_install=0
	if ! is_bench_dir "$NB_BENCH"; then
		if ((!FRESH)) && pick_snapshot >/dev/null 2>&1; then
			cmd_restore
		else
			((FRESH)) || info "No snapshot of $BENCH_NAME in $NB_STORE: installing a new bench."
			cmd_install
			fresh_install=1
		fi
	else
		info "Using the bench that is already here: $NB_BENCH"
		db_start || true
	fi
	if ((!fresh_install)) && { ((${#APP_URLS[@]})) || [[ -n "$APP_ARG" ]]; }; then
		cmd_app
	fi
	((NO_START)) || cmd_start
	if ((!NO_START && !NO_TUNNEL)); then
		cmd_tunnel || warn "No tunnel. On Colab you can still open the site with the notebook's 'Colab proxy' cell."
	fi
	remember
	local box=()
	box+=("$(kv Bench "$NB_BENCH")")
	box+=("$(kv Site "$NB_SITE  (Administrator)")")
	box+=("$(kv Apps "$(bench_apps "$NB_BENCH" | tr '\n' ' ')")")
	box+=("$(kv Snapshots "$NB_STORE")")
	box+=("")
	box+=("Save your work before the session ends:  ./notebook.sh save")
	box+=("Passwords:  ./notebook.sh credentials (do not share that output)")
	ui_box "Frappe development bench is ready" "${box[@]}"
}

case "$CMD" in
	up) cmd_up ;;
	install) cmd_install ;;
	restore) cmd_restore ;;
	save) cmd_save ;;
	autosave) cmd_autosave ;;
	app) cmd_app ;;
	start) cmd_start ;;
	stop) cmd_stop ;;
	restart) cmd_stop; cmd_start ;;
	tunnel) cmd_tunnel ;;
	status) cmd_status ;;
	bench) need_bench; b "${BENCH_ARGS[@]}" ;;
	logs) cmd_logs ;;
	credentials) cmd_credentials ;;
	port) web_port ;;
esac
