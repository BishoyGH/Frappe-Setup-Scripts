#!/usr/bin/env bash
# Linux side of the Windows portable environment. The .bat files call this through wsl.exe:
#
#   wsl -d <distro> -u root -- bash <this file> <command> [arguments]
#
# <repo> is the Windows path of the repository. <ver> is one of VERSIONS in windows/config/settings.env
# (v15, v16, ...). Secrets come on stdin as KEY=value lines (GITHUB_TOKEN, or the three passwords),
# never as arguments and never in a log.
#
#   enable-systemd  <repo>                         systemd on in /etc/wsl.conf
#   build           <repo> <ver>                   install.sh unattended for one version, then sync its apps
#   configure       <repo>                         sudo rule for the services, default user, systemd
#   rotate          <repo>                         new MariaDB root, Administrator and Linux user passwords
#   sync            <repo> <ver>                   get missing apps, switch branches, install, migrate
#   sync-all        <repo>                         sync every version
#   list            <repo> <ver>                   numbered app list with clone, install and git state
#   add-app         <repo> <ver> <source> [branch] add a line to windows/apps/<ver>.txt
#   remove-app      <repo> <ver> <number>          remove a line from the list (the app stays installed)
#   app-git         <repo> <ver> <app> <op> [msg]  op: status | pull | push | commit (token on stdin for pull, push)
#   git-identity    <repo> <name> <email>          git user.name and user.email of the Linux user
#   git-warn        <repo> [ver]                   warn about uncommitted or unpushed app changes
#   services        start | stop | status
#   bench-info      <repo> <ver>                   state=, path=, url= lines
#   bench-stop      <repo> <ver>                   stop the bench's "bench start"
#   bench-idle      <repo>                         "idle" when no bench runs in the distro, else "busy"
#   migrate         <repo>                         bench migrate for every version
#   backup          <repo> <ver> <windows-folder>  site backup (database and files) copied to a Windows folder
#   cleanup         <repo>                         stop everything, remove download caches and the build copy
#
# Idempotent: every command checks what is already done before it changes anything, so running it twice is safe.
# shellcheck disable=SC2016  # single quotes are deliberate: the inner bash expands its own arguments
set -euo pipefail

BUILD_COPY=/root/Frappe-Setup-Scripts
ANSWERS_FILE=/root/fss-answers.conf

die() { echo "ERROR: $*" >&2; exit 1; }
info() { echo "==> $*"; }
warn() { echo "WARN: $*" >&2; }

# Globals filled by load and load_version.
REPO=""
SETTINGS_FILE=""
LINUX_USER=""
VER=""
BENCH_NAME=""
BENCH_DIR=""
SITE_NAME=""
FRAPPE_BRANCH=""
APPS_CSV=""
APPS_LIST=""
SRC=""
BR=""
NAME=""
FSS_GIT_ENV=()

# setting KEY: the value of KEY in settings.env (CR and quotes removed). Empty when missing.
setting() {
	local line
	line=$(grep -E "^$1=" "$SETTINGS_FILE" | tail -n 1 || true)
	line=${line#*=}
	line=${line%$'\r'}
	line=${line#\"}
	line=${line%\"}
	printf '%s' "$line"
}

all_versions() { setting VERSIONS | tr ',' ' '; }

# load <repo> [version]: sets REPO, SETTINGS_FILE, LINUX_USER and, with a version, the bench of that version.
load() {
	REPO=$(wslpath -a "$1")
	SETTINGS_FILE="$REPO/windows/config/settings.env"
	[[ -f $SETTINGS_FILE ]] || die "Missing $SETTINGS_FILE"
	LINUX_USER=$(setting LINUX_USER)
	[[ -n $LINUX_USER ]] || die "LINUX_USER is empty in settings.env"
	if [[ -n ${2:-} ]]; then load_version "$2"; fi
}

# load_version <ver>: sets VER, BENCH_NAME, BENCH_DIR, SITE_NAME, FRAPPE_BRANCH, APPS_CSV, APPS_LIST.
load_version() {
	VER=$1
	[[ $VER =~ ^v[0-9]+$ ]] || die "Bad version '$VER' (expected something like v16)"
	case ",$(setting VERSIONS)," in
	*",$VER,"*) ;;
	*) die "$VER is not in VERSIONS in settings.env" ;;
	esac
	local s=${VER^^}
	BENCH_NAME=$(setting "BENCH_NAME_$s")
	SITE_NAME=$(setting "SITE_NAME_$s")
	FRAPPE_BRANCH=$(setting "FRAPPE_BRANCH_$s")
	APPS_CSV=$(setting "APPS_$s")
	[[ -n $BENCH_NAME && -n $SITE_NAME ]] || die "BENCH_NAME_$s or SITE_NAME_$s is empty in settings.env"
	BENCH_DIR="/home/$LINUX_USER/$BENCH_NAME"
	APPS_LIST="$REPO/windows/apps/$VER.txt"
}

# set_git_token <token>: makes git use the token for https GitHub remotes, for the commands run next.
# The token reaches git through the environment of one command; it is never stored in a git config or a file.
set_git_token() {
	FSS_GIT_ENV=()
	[[ -n $1 ]] || return 0
	FSS_GIT_ENV=(
		"FSS_GH_TOKEN=$1"
		'GIT_CONFIG_COUNT=1'
		'GIT_CONFIG_KEY_0=credential.helper'
		'GIT_CONFIG_VALUE_0=!f() { echo username=x-access-token; echo "password=$FSS_GH_TOKEN"; }; f'
		'GIT_TERMINAL_PROMPT=0'
	)
}

# read_stdin_token: reads KEY=value lines from stdin and prints GITHUB_TOKEN ("" when none was sent).
read_stdin_token() {
	local key val tok=""
	[[ -t 0 ]] && return 0
	while IFS='=' read -r key val || [[ -n $key ]]; do
		val=${val%$'\r'}
		if [[ $key == GITHUB_TOKEN ]]; then tok=$val; fi
	done
	printf '%s' "$tok"
}

# as_user <command...>: run a command as the bench user with a login shell (so ~/.local/bin is on PATH).
as_user() {
	runuser -u "$LINUX_USER" -- env ${FSS_GIT_ENV[@]+"${FSS_GIT_ENV[@]}"} bash -lc 'exec "$@"' bash "$@" </dev/null
}

# bench_run <args...>: run "bench <args>" as the bench user, inside the bench directory.
bench_run() {
	runuser -u "$LINUX_USER" -- env FSS_BENCH_DIR="$BENCH_DIR" ${FSS_GIT_ENV[@]+"${FSS_GIT_ENV[@]}"} \
		bash -lc 'cd "$FSS_BENCH_DIR" && bench "$@"' bench "$@" </dev/null
}

# set_wsl_conf <section> <key> <value>: change one setting in /etc/wsl.conf, keep everything else.
set_wsl_conf() {
	local section=$1 key=$2 value=$3 file=/etc/wsl.conf tmp
	touch "$file"
	tmp=$(mktemp)
	awk -v sec="$section" -v key="$key" -v val="$value" '
		BEGIN { insec = 0; done = 0; seen = 0 }
		/^\[/ {
			if (insec && !done) { print key "=" val; done = 1 }
			insec = ($0 == "[" sec "]")
			if (insec) seen = 1
			print; next
		}
		insec && $0 ~ "^[ \t]*" key "[ \t]*=" { if (!done) { print key "=" val; done = 1 }; next }
		{ print }
		END {
			if (!done) { if (!seen) print "[" sec "]"; print key "=" val }
		}
	' "$file" >"$tmp"
	if ! cmp -s "$tmp" "$file"; then cat "$tmp" >"$file"; info "Updated /etc/wsl.conf: [$section] $key=$value"; fi
	rm -f "$tmp"
}

# install_service_rule <user>: passwordless start/stop of the two services, and nothing else.
install_service_rule() {
	local user=$1 file=/etc/sudoers.d/frappe-services tmp
	tmp=$(mktemp)
	cat >"$tmp" <<RULE
# Written by Frappe-Setup-Scripts (windows/lib/inside.sh): start and stop the Frappe services.
$user ALL=(root) NOPASSWD: /usr/bin/systemctl start mariadb, /usr/bin/systemctl stop mariadb, /usr/bin/systemctl start redis-server, /usr/bin/systemctl stop redis-server
RULE
	visudo -cf "$tmp" >/dev/null || { rm -f "$tmp"; die "Generated sudo rule is invalid"; }
	if ! cmp -s "$tmp" "$file" 2>/dev/null; then
		install -m 0440 -o root -g root "$tmp" "$file"
		info "Installed the service sudo rule for $user"
	fi
	rm -f "$tmp"
}

# write_answers: answers file for install.sh, from settings.env (no passwords: install.sh generates them).
write_answers() {
	(
		umask 077
		{
			echo "MODE=development"
			echo "FRAPPE_BRANCH=$FRAPPE_BRANCH"
			echo "APPS=$APPS_CSV"
			echo "BENCH_NAME=$BENCH_NAME"
			echo "SITE_NAME=$SITE_NAME"
			echo "SITE_APPS=all"
			echo "FRAPPE_USER=$LINUX_USER"
		} >"$ANSWERS_FILE"
	)
}

# site_exists: true when the site of the loaded version has been created.
site_exists() { [[ -f $BENCH_DIR/sites/$SITE_NAME/site_config.json ]]; }

# parse_app_line <line>: sets SRC (git URL or app name), BR (branch, may be empty) and NAME (app folder).
# Returns 1 for blank lines and comments, and for lines it refuses (with a warning).
parse_app_line() {
	local line=$1 after base
	line=${line%$'\r'}
	line=${line%%[[:space:]]#*}
	line=${line#"${line%%[![:space:]]*}"}
	line=${line%"${line##*[![:space:]]}"}
	[[ -n $line && ${line:0:1} != '#' ]] || return 1
	SRC=$line
	BR=""
	if [[ $line == *@* ]]; then
		after=${line##*@}
		base=${line%@*}
		if [[ $after =~ ^[A-Za-z0-9._/+-]+$ && $base == *[/:]* ]]; then
			SRC=$base
			BR=$after
		fi
	fi
	if [[ ! $SRC =~ ^[A-Za-z0-9._:/~+@-]+$ ]]; then
		warn "Skipped a line with characters that are not allowed: $line"
		return 1
	fi
	if [[ $SRC == */* || $SRC == *:* ]]; then
		NAME=${SRC##*[/:]}
		NAME=${NAME%.git}
	else
		NAME=$SRC
	fi
	if [[ ! $NAME =~ ^[A-Za-z_][A-Za-z0-9._-]*$ ]]; then
		warn "Cannot get an app folder name from: $line"
		return 1
	fi
	return 0
}

# ensure_branch <dir> <branch>: switch an existing app clone to the branch of its line.
# Never switches when the clone has uncommitted changes.
ensure_branch() {
	local dir=$1 want=$2 cur
	[[ -n $want ]] || return 0
	cur=$(as_user git -C "$dir" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')
	if [[ $cur == "$want" ]]; then return 0; fi
	if [[ -n $(as_user git -C "$dir" status --porcelain 2>/dev/null) ]]; then
		warn "$(basename "$dir") has uncommitted changes, so it stays on branch $cur (wanted $want)"
		return 0
	fi
	info "Switching $(basename "$dir") from $cur to $want"
	as_user git -C "$dir" fetch --quiet origin "$want" || warn "Could not fetch $want for $(basename "$dir")"
	if ! as_user git -C "$dir" checkout --quiet "$want" 2>/dev/null; then
		as_user git -C "$dir" checkout --quiet -B "$want" "origin/$want" ||
			warn "Could not switch $(basename "$dir") to $want"
	fi
	return 0
}

# sync_version: makes the loaded version match its app list. Returns 1 when an app could not be fixed.
sync_version() {
	if [[ ! -d $BENCH_DIR/apps/frappe ]]; then
		warn "No $VER bench at $BENCH_DIR (build it with 1-build.bat). Nothing synced."
		return 0
	fi
	if [[ ! -f $APPS_LIST ]]; then
		info "No app list for $VER. Nothing to sync."
		return 0
	fi
	local line site_apps="" failed=0 have_site=0
	if site_exists; then
		have_site=1
		site_apps=$(bench_run --site "$SITE_NAME" list-apps 2>/dev/null || true)
	fi
	while IFS= read -r line || [[ -n $line ]]; do
		parse_app_line "$line" || continue
		if [[ -d $BENCH_DIR/apps/$NAME ]]; then
			ensure_branch "$BENCH_DIR/apps/$NAME" "$BR"
		else
			info "Getting $NAME${BR:+ (branch $BR)} from $SRC"
			if [[ -n $BR ]]; then
				bench_run get-app --branch "$BR" "$SRC" || { warn "Could not get $NAME"; failed=1; continue; }
			else
				bench_run get-app "$SRC" || { warn "Could not get $NAME"; failed=1; continue; }
			fi
		fi
		if ((have_site)) && ! grep -qx -- "$NAME" <<<"$site_apps"; then
			info "Installing $NAME on $SITE_NAME"
			if bench_run --site "$SITE_NAME" install-app "$NAME"; then
				site_apps="$site_apps"$'\n'"$NAME"
			else
				warn "Could not install $NAME on $SITE_NAME"
				failed=1
			fi
		fi
	done <"$APPS_LIST"
	if ((have_site)); then
		info "Migrating $SITE_NAME"
		bench_run --site "$SITE_NAME" migrate || { warn "migrate failed for $SITE_NAME"; failed=1; }
	else
		warn "Site $SITE_NAME does not exist yet: apps were fetched but not installed"
	fi
	return $failed
}

# migrate_site: bench migrate for the loaded version, if its site exists.
migrate_site() {
	if site_exists; then
		info "Migrating $SITE_NAME ($VER)"
		bench_run --site "$SITE_NAME" migrate
	else
		warn "Site $SITE_NAME ($VER) does not exist yet; nothing to migrate"
	fi
}

# bench_pids: process ids of "bench start" (honcho) running inside the loaded bench.
bench_pids() {
	local pid
	for pid in $(pgrep -u "$LINUX_USER" -f 'honcho|bench start' 2>/dev/null || true); do
		if [[ $(readlink "/proc/$pid/cwd" 2>/dev/null || true) == "$BENCH_DIR" ]]; then echo "$pid"; fi
	done
	return 0
}

# bench_stop: stop the "bench start" of the loaded bench; honcho stops its children on SIGINT.
bench_stop() {
	local pid
	for pid in $(bench_pids); do kill -INT "$pid" 2>/dev/null || true; done
	for _ in $(seq 1 30); do
		if [[ -z $(bench_pids) ]]; then return 0; fi
		sleep 1
	done
	warn "bench $VER did not stop within 30 seconds; stop it from its window with Ctrl+C"
	return 1
}

# bench_port: the web port from the bench's Procfile (8000 when it cannot be read).
bench_port() {
	local port
	port=$(grep -oE -- '--port [0-9]+' "$BENCH_DIR/Procfile" 2>/dev/null | head -n 1 | awk '{print $2}' || true)
	printf '%s' "${port:-8000}"
}

# git_state <dir>: one line about branch, uncommitted files and unpushed commits.
git_state() {
	local dir=$1 br changed unpushed
	if [[ ! -d $dir/.git ]]; then echo "not cloned"; return 0; fi
	br=$(as_user git -C "$dir" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')
	changed=$(as_user git -C "$dir" status --porcelain 2>/dev/null | wc -l | tr -d ' ')
	if as_user git -C "$dir" rev-parse --abbrev-ref --symbolic-full-name '@{u}' >/dev/null 2>&1; then
		unpushed=$(as_user git -C "$dir" rev-list --count '@{u}..HEAD' 2>/dev/null || echo 0)
	else
		unpushed="no upstream"
	fi
	echo "branch $br, $changed uncommitted file(s), unpushed commits: $unpushed"
}

# warn_git: warns about every git app of the loaded bench with uncommitted or unpushed changes.
warn_git() {
	local dir name changed unpushed
	[[ -d $BENCH_DIR/apps ]] || return 0
	for dir in "$BENCH_DIR"/apps/*; do
		[[ -d $dir/.git ]] || continue
		name=$(basename "$dir")
		changed=$(as_user git -C "$dir" status --porcelain 2>/dev/null | wc -l | tr -d ' ')
		unpushed=0
		if as_user git -C "$dir" rev-parse --abbrev-ref --symbolic-full-name '@{u}' >/dev/null 2>&1; then
			unpushed=$(as_user git -C "$dir" rev-list --count '@{u}..HEAD' 2>/dev/null || echo 0)
		fi
		if ((changed > 0)); then warn "$name ($VER) has $changed uncommitted file(s). Commit them from the menu before exporting or backing up."; fi
		if ((unpushed > 0)); then warn "$name ($VER) has $unpushed commit(s) not pushed to its remote."; fi
	done
	return 0
}

cmd_build() {
	load "$1" "$2"
	if [[ -d $BENCH_DIR/apps/frappe ]]; then
		info "The $VER bench already exists at $BENCH_DIR: install.sh is not run again"
	else
		info "Writing the answers file for install.sh ($VER)"
		write_answers
		info "Copying the scripts into the distro (without the Windows folder)"
		rm -rf "$BUILD_COPY" && mkdir -p "$BUILD_COPY"
		tar -C "$REPO" --exclude=./.git --exclude=./windows -cf - . | tar -C "$BUILD_COPY" -xf -
		chmod +x "$BUILD_COPY"/*.sh "$BUILD_COPY"/lib/*.sh
		info "Running install.sh unattended for $FRAPPE_BRANCH. Generated passwords are printed once, on this console; they are not logged."
		(cd "$BUILD_COPY" && bash ./install.sh --yes --config "$ANSWERS_FILE")
		rm -f "$ANSWERS_FILE"
	fi
	install_service_rule "$LINUX_USER"
	set_wsl_conf user default "$LINUX_USER"
	sync_version
	info "Build of $VER finished"
}

cmd_configure() {
	load "$1"
	install_service_rule "$LINUX_USER"
	set_wsl_conf user default "$LINUX_USER"
	set_wsl_conf boot systemd true
}

cmd_rotate() {
	load "$1"
	local -A new=()
	local key val v
	# Values the Windows prompt sends as KEY=value lines; keys left out fall back to settings.env.
	while IFS='=' read -r key val || [[ -n $key ]]; do
		val=${val%$'\r'}
		[[ -n $key ]] && new[$key]=$val
	done
	for key in DB_ROOT_PASSWORD ADMIN_PASSWORD LINUX_USER_PASSWORD; do
		new[$key]=${new[$key]:-$(setting "$key")}
		[[ -n ${new[$key]} ]] || die "No value for $key (type it at the prompt or set it in settings.env)"
	done

	info "Rotating the MariaDB root password"
	local db_pw=${new[DB_ROOT_PASSWORD]}
	db_pw=${db_pw//\\/\\\\}
	db_pw=${db_pw//\'/\'\'}
	printf "ALTER USER 'root'@'localhost' IDENTIFIED VIA mysql_native_password USING PASSWORD('%s') OR unix_socket;\nFLUSH PRIVILEGES;\n" "$db_pw" | mariadb -u root

	for v in $(all_versions); do
		load_version "$v"
		if site_exists; then
			info "Setting the Administrator password of $SITE_NAME ($v)"
			runuser -u "$LINUX_USER" -- env FSS_BENCH_DIR="$BENCH_DIR" FSS_SITE="$SITE_NAME" FSS_ADMIN_PW="${new[ADMIN_PASSWORD]}" \
				bash -lc 'cd "$FSS_BENCH_DIR" && bench --site "$FSS_SITE" set-admin-password "$FSS_ADMIN_PW" >/dev/null' </dev/null
		else
			warn "No site $SITE_NAME ($v): Administrator password not changed"
		fi
	done

	info "Rotating the password of the Linux user $LINUX_USER"
	printf '%s:%s\n' "$LINUX_USER" "${new[LINUX_USER_PASSWORD]}" | chpasswd

	# The generated file from the build holds the old passwords; it is removed so they are not kept on disk.
	for v in $(all_versions); do
		load_version "$v"
		local cred="/home/$LINUX_USER/.frappe-credentials/$BENCH_NAME.txt"
		if [[ -f $cred ]]; then rm -f -- "$cred"; info "Removed the build's generated password file for $BENCH_NAME"; fi
	done
	info "Passwords rotated. Nothing was written to disk; keep the new ones in a password manager."
}

cmd_sync() {
	load "$1" "$2"
	set_git_token "$(read_stdin_token)"
	sync_version
}

cmd_sync_all() {
	local v failed=0
	load "$1"
	set_git_token "$(read_stdin_token)"
	for v in $(all_versions); do
		load_version "$v"
		info "Syncing the apps of $v ($BENCH_NAME)"
		sync_version || failed=1
	done
	return $failed
}

cmd_list() {
	load "$1" "$2"
	local n=0 line installed="" dir state
	[[ -f $APPS_LIST ]] || { info "No app list for $VER yet. Add an app from the menu."; return 0; }
	if site_exists; then installed=$(bench_run --site "$SITE_NAME" list-apps 2>/dev/null || true); fi
	while IFS= read -r line || [[ -n $line ]]; do
		parse_app_line "$line" 2>/dev/null || continue
		n=$((n + 1))
		dir="$BENCH_DIR/apps/$NAME"
		if grep -qx -- "$NAME" <<<"$installed"; then state="installed"; else state="not installed"; fi
		printf '%2d) %-22s %s%s\n' "$n" "$NAME" "$SRC" "${BR:+ @ $BR}"
		printf '      site: %-14s git: %s\n' "$state" "$( [[ -d $dir ]] && git_state "$dir" || echo 'not cloned yet')"
	done <"$APPS_LIST"
	if ((n == 0)); then info "The $VER list has no apps yet."; fi
	return 0
}

cmd_add_app() {
	load "$1" "$2"
	local line=$3 out
	if [[ -n ${4:-} ]]; then line="$3@$4"; fi
	if ! parse_app_line "$line"; then die "Not a valid app source: $line"; fi
	out=$SRC
	if [[ -n $BR ]]; then out="$SRC@$BR"; fi
	if [[ ! -f $APPS_LIST ]]; then
		printf '# Apps for the Frappe %s bench. One app per line; see README.md.\n' "$VER" >"$APPS_LIST"
	fi
	if grep -qxF -- "$out" "$APPS_LIST"; then
		info "$out is already in the $VER list"
		return 0
	fi
	printf '%s\n' "$out" >>"$APPS_LIST"
	info "Added $out to the $VER list. Run Sync apps to install it."
}

cmd_remove_app() {
	load "$1" "$2"
	local want=$3 i=0 line target=""
	[[ $want =~ ^[0-9]+$ ]] || die "The number must be a whole number from the list"
	while IFS= read -r line || [[ -n $line ]]; do
		parse_app_line "$line" 2>/dev/null || continue
		i=$((i + 1))
		if ((i == want)); then target=${line%$'\r'}; fi
	done <"$APPS_LIST"
	[[ -n $target ]] || die "No app number $want in the $VER list"
	local tmp
	tmp=$(mktemp)
	grep -vxF -- "$target" "$APPS_LIST" >"$tmp" || true
	cat "$tmp" >"$APPS_LIST"
	rm -f "$tmp"
	info "Removed '$target' from the $VER list. The app itself stays installed."
}

cmd_app_git() {
	load "$1" "$2"
	local app=$3 op=$4 msg=${5:-} dir
	[[ $app =~ ^[A-Za-z_][A-Za-z0-9._-]*$ ]] || die "Bad app name: $app"
	dir="$BENCH_DIR/apps/$app"
	[[ -d $dir/.git ]] || die "$app is not a git app in the $VER bench"
	case $op in
	status)
		as_user git -C "$dir" status --short --branch
		info "$(git_state "$dir")"
		;;
	pull)
		set_git_token "$(read_stdin_token)"
		as_user git -C "$dir" pull --ff-only
		;;
	push)
		set_git_token "$(read_stdin_token)"
		as_user git -C "$dir" push -u origin HEAD
		;;
	commit)
		[[ -n $msg ]] || die "A commit message is needed"
		if [[ -z $(as_user git -C "$dir" status --porcelain) ]]; then
			info "Nothing to commit in $app"
			return 0
		fi
		as_user git -C "$dir" add -A
		as_user git -C "$dir" commit -q -m "$msg" ||
			die "Commit failed. If git asks for an identity, run 'Git identity' from the menu first."
		info "Committed the changes of $app"
		;;
	*) die "Unknown git operation: $op" ;;
	esac
}

cmd_git_identity() {
	load "$1"
	[[ -n ${2:-} && -n ${3:-} ]] || die "A name and an email are needed"
	as_user git config --global user.name "$2"
	as_user git config --global user.email "$3"
	info "Git identity set for $LINUX_USER"
}

cmd_git_warn() {
	local v
	load "$1"
	if [[ -n ${2:-} ]]; then
		load_version "$2"
		warn_git
	else
		for v in $(all_versions); do
			load_version "$v"
			warn_git
		done
	fi
	return 0
}

cmd_bench_info() {
	load "$1" "$2"
	local state=stopped
	if [[ ! -d $BENCH_DIR/apps/frappe ]]; then
		state=missing
	elif [[ -n $(bench_pids) ]]; then
		state=running
	fi
	echo "state=$state"
	echo "path=$BENCH_DIR"
	echo "url=http://$SITE_NAME:$(bench_port)"
}

cmd_bench_idle() {
	local v
	load "$1"
	for v in $(all_versions); do
		load_version "$v"
		if [[ -n $(bench_pids) ]]; then echo busy; return 0; fi
	done
	echo idle
}

cmd_services() {
	case ${1:-} in
	start)
		systemctl start mariadb
		systemctl start redis-server
		;;
	stop)
		systemctl stop redis-server
		systemctl stop mariadb
		;;
	status)
		systemctl is-active mariadb redis-server || true
		;;
	*) die "services needs start, stop or status" ;;
	esac
}

cmd_migrate() {
	local v
	load "$1"
	for v in $(all_versions); do
		load_version "$v"
		migrate_site
	done
}

cmd_backup() {
	load "$1" "$2"
	local dest bdir marker
	dest=$(wslpath -a "$3")
	mkdir -p "$dest"
	warn_git
	bdir="$BENCH_DIR/sites/$SITE_NAME/private/backups"
	marker=$(mktemp)
	info "Backing up $SITE_NAME ($VER): database and files"
	bench_run --site "$SITE_NAME" backup --with-files
	[[ -d $bdir ]] || die "No backup folder at $bdir"
	find "$bdir" -maxdepth 1 -type f -newer "$marker" -exec cp -- {} "$dest/" \;
	rm -f "$marker"
	info "Backup copied to $3"
}

cmd_cleanup() {
	local v
	load "$1"
	info "Stopping the benches and services"
	for v in $(all_versions); do
		load_version "$v"
		bench_stop || true
	done
	systemctl stop redis-server mariadb 2>/dev/null || true
	info "Removing download caches"
	apt-get clean || true
	rm -rf /root/.cache/pip /root/.cache/uv /root/.cache/yarn /root/.npm /root/.yarn \
		"/home/$LINUX_USER/.cache/pip" "/home/$LINUX_USER/.cache/uv" "/home/$LINUX_USER/.cache/yarn" \
		"/home/$LINUX_USER/.npm" "/home/$LINUX_USER/.yarn"
	rm -rf "$BUILD_COPY" "$ANSWERS_FILE"
	sync
}

main() {
	local cmd=${1:-}
	shift || true
	case $cmd in
	enable-systemd) set_wsl_conf boot systemd true ;;
	build) cmd_build "$@" ;;
	configure) cmd_configure "$@" ;;
	rotate) cmd_rotate "$@" ;;
	sync) cmd_sync "$@" ;;
	sync-all) cmd_sync_all "$@" ;;
	list) cmd_list "$@" ;;
	add-app) cmd_add_app "$@" ;;
	remove-app) cmd_remove_app "$@" ;;
	app-git) cmd_app_git "$@" ;;
	git-identity) cmd_git_identity "$@" ;;
	git-warn) cmd_git_warn "$@" ;;
	services) cmd_services "$@" ;;
	bench-info) cmd_bench_info "$@" ;;
	bench-stop) load "$1" "$2"; bench_stop ;;
	bench-idle) cmd_bench_idle "$@" ;;
	migrate) cmd_migrate "$@" ;;
	backup) cmd_backup "$@" ;;
	cleanup) cmd_cleanup "$@" ;;
	*) die "Unknown command '$cmd' (see the top of windows/lib/inside.sh)" ;;
	esac
}

main "$@"
