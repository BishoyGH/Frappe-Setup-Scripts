#!/usr/bin/env bash
# Linux side of the Windows portable environment. The .bat files call this through wsl.exe:
#
#   wsl -d <distro> -u root -- bash <this file> <command> [arguments]
#
# Commands (the Windows path of the repository is always the last-but-one argument where it is needed):
#   enable-systemd  <repo>   systemd on in /etc/wsl.conf
#   build           <repo>   answers file from settings.env, install.sh, custom apps, default user, cleanup
#   configure       <repo>   sudo rule for the services, default user, systemd in /etc/wsl.conf
#   rotate          <repo>   new MariaDB root, Administrator and Linux user passwords (secrets on stdin)
#   link-apps       <repo>   clone custom apps into the distro and link them into the bench
#   migrate         <repo>   bench migrate for the site
#   services start|stop|status
#   bench-stop      <repo>   stop "bench start" of the bench user
#   bench-status             print whether bench is running (run as the bench user)
#   backup          <repo> <windows-folder>   site backup copied to a Windows folder
#   cleanup         <repo>   stop services, remove download caches and the build copy
#
# Idempotent: every command checks what is already done before it changes anything.
# Secrets are never printed, logged or put on a command line (except the Administrator password,
# which bench takes as an argument for a moment inside the distro).
# shellcheck disable=SC2016  # single quotes are deliberate: the inner bash expands its own arguments
set -euo pipefail
# Single quotes are deliberate: the variables are expanded by the inner bash, from its arguments or environment.

BUILD_COPY=/root/Frappe-Setup-Scripts
ANSWERS_FILE=/root/fss-answers.conf

die() { echo "ERROR: $*" >&2; exit 1; }
info() { echo "==> $*"; }
warn() { echo "WARN: $*" >&2; }

# setting KEY: value of KEY in windows/config/settings.env (CR and quotes removed).
setting() {
	local line
	line=$(grep -E "^$1=" "$SETTINGS_FILE" | tail -n 1 || true)
	line=${line#*=}
	line=${line%$'\r'}
	line=${line#\"}
	line=${line%\"}
	printf '%s' "$line"
}

# load <windows-repo-path>: sets REPO, SETTINGS_FILE, LINUX_USER, BENCH_DIR, SITE_NAME.
load() {
	REPO=$(wslpath -a "$1")
	SETTINGS_FILE="$REPO/windows/config/settings.env"
	[[ -f $SETTINGS_FILE ]] || die "Missing $SETTINGS_FILE"
	LINUX_USER=$(setting LINUX_USER)
	[[ -n $LINUX_USER ]] || die "LINUX_USER is empty in settings.env"
	BENCH_DIR="/home/$LINUX_USER/$(setting BENCH_NAME)"
	SITE_NAME=$(setting SITE_NAME)
}

# custom_app_names: the folder names listed in CUSTOM_APPS (comma or space separated).
custom_app_names() {
	setting CUSTOM_APPS | tr ',' ' '
}

# as_user <command...>: run a command as the bench user with a login shell (so ~/.local/bin is on PATH).
as_user() { runuser -u "$LINUX_USER" -- bash -lc 'exec "$@"' bash "$@"; }

# bench_run <args...>: run "bench <args>" as the bench user, inside the bench directory.
bench_run() {
	runuser -u "$LINUX_USER" -- env FSS_BENCH_DIR="$BENCH_DIR" bash -lc 'cd "$FSS_BENCH_DIR" && bench "$@"' bench "$@"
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
			echo "FRAPPE_BRANCH=$(setting FRAPPE_BRANCH)"
			echo "APPS=$(setting APPS)"
			echo "BENCH_NAME=$(setting BENCH_NAME)"
			echo "SITE_NAME=$SITE_NAME"
			echo "SITE_APPS=all"
			echo "FRAPPE_USER=$LINUX_USER"
		} >"$ANSWERS_FILE"
	)
}

# link_apps: every folder in CUSTOM_APPS becomes a git clone in ~/custom-apps and a link in the bench.
link_apps() {
	local name dir url dest link installed
	mkdir -p "$BENCH_DIR/sites"
	[[ -d $BENCH_DIR/apps/frappe ]] || die "No bench at $BENCH_DIR. Run 1-build.bat first."
	as_user mkdir -p "/home/$LINUX_USER/custom-apps"
	for name in $(custom_app_names); do
		dir="$REPO/windows/custom-apps/$name"
		if [[ ! -d $dir ]]; then warn "$dir is missing; skipped"; continue; fi
		url=$(git -c safe.directory='*' -C "$dir" config --get remote.origin.url || true)
		if [[ -z $url ]]; then warn "$dir has no git origin remote; skipped (see windows/custom-apps/README.md)"; continue; fi
		dest="/home/$LINUX_USER/custom-apps/$name"
		if [[ -d $dest/.git ]]; then
			# Pull only when it is a fast-forward; local changes in the distro copy are never overwritten.
			as_user git -C "$dest" pull --ff-only --quiet || warn "Could not update $dest (local changes or no network); kept as it is"
		else
			info "Cloning $name into the distro"
			as_user git clone --quiet "$url" "$dest"
		fi
		link="$BENCH_DIR/apps/$name"
		if [[ -L $link ]]; then
			:
		elif [[ -e $link ]]; then
			warn "$link exists and is not a link; left alone"
			continue
		else
			as_user ln -s "$dest" "$link"
		fi
		as_user bash -c 'touch "$1"; grep -qx "$2" "$1" || echo "$2" >>"$1"' bash "$BENCH_DIR/sites/apps.txt" "$name"
		info "Installing Python dependencies of $name"
		runuser -u "$LINUX_USER" -- bash -lc 'cd "$1" && ./env/bin/pip install --quiet -e "apps/$2"' bash "$BENCH_DIR" "$name"
		installed=$(bench_run --site "$SITE_NAME" list-apps 2>/dev/null || true)
		if ! grep -qx "$name" <<<"$installed"; then
			info "Installing $name on $SITE_NAME"
			bench_run --site "$SITE_NAME" install-app "$name"
		fi
	done
}

# migrate: bench migrate for the site, if the site exists.
migrate() {
	if [[ -f $BENCH_DIR/sites/$SITE_NAME/site_config.json ]]; then
		info "Migrating $SITE_NAME"
		bench_run --site "$SITE_NAME" migrate
	else
		warn "Site $SITE_NAME does not exist yet; nothing to migrate"
	fi
}

# set_default_user: the distro starts as the bench user (takes effect after a restart).
set_default_user() { set_wsl_conf user default "$LINUX_USER"; }

# bench_stop: stop "bench start" and its child processes (honcho stops them when it gets SIGINT).
bench_stop() {
	pkill -INT -u "$LINUX_USER" -f 'honcho|bench start' 2>/dev/null || true
	for _ in $(seq 1 30); do
		pgrep -u "$LINUX_USER" -f 'honcho|bench start' >/dev/null 2>&1 || return 0
		sleep 1
	done
	warn "bench did not stop within 30 seconds; stop it from its window with Ctrl+C"
	return 1
}

cmd_build() {
	load "$1"
	info "Writing the answers file for install.sh"
	write_answers
	info "Copying the scripts into the distro (without custom apps, .git or the Windows output folders)"
	rm -rf "$BUILD_COPY" && mkdir -p "$BUILD_COPY"
	tar -C "$REPO" --exclude=./.git --exclude=./windows/custom-apps --exclude=./windows/distro \
		--exclude=./windows/logs --exclude=./windows/backups -cf - . | tar -C "$BUILD_COPY" -xf -
	chmod +x "$BUILD_COPY"/*.sh "$BUILD_COPY"/lib/*.sh
	info "Running install.sh unattended. Generated passwords are printed once, on this console; they are not logged."
	(cd "$BUILD_COPY" && bash ./install.sh --yes --config "$ANSWERS_FILE")
	rm -f "$ANSWERS_FILE"
	install_service_rule "$LINUX_USER"
	set_default_user
	link_apps
	migrate
	info "Build finished inside the distro"
}

cmd_configure() {
	load "$1"
	install_service_rule "$LINUX_USER"
	set_default_user
	set_wsl_conf boot systemd true
}

cmd_rotate() {
	load "$1"
	local -A new=()
	local key val pw cred
	# Values the Windows prompt sends as KEY=value lines; keys left out fall back to settings.env.
	while IFS='=' read -r key val; do
		val=${val%$'\r'}
		[[ -n $key ]] && new[$key]=$val
	done
	for key in DB_ROOT_PASSWORD ADMIN_PASSWORD LINUX_USER_PASSWORD; do
		pw=${new[$key]:-$(setting "$key")}
		[[ -n $pw ]] || die "No value for $key (type it at the prompt or set it in settings.env)"
		new[$key]=$pw
	done

	info "Rotating the MariaDB root password"
	local db_pw=${new[DB_ROOT_PASSWORD]}
	db_pw=${db_pw//\\/\\\\}
	db_pw=${db_pw//\'/\'\'}
	printf "ALTER USER 'root'@'localhost' IDENTIFIED VIA mysql_native_password USING PASSWORD('%s') OR unix_socket;\nFLUSH PRIVILEGES;\n" "$db_pw" | mariadb -u root

	if [[ -f $BENCH_DIR/sites/$SITE_NAME/site_config.json ]]; then
		info "Setting the Administrator password of $SITE_NAME"
		runuser -u "$LINUX_USER" -- env FSS_BENCH_DIR="$BENCH_DIR" FSS_SITE="$SITE_NAME" FSS_ADMIN_PW="${new[ADMIN_PASSWORD]}" \
			bash -lc 'cd "$FSS_BENCH_DIR" && bench --site "$FSS_SITE" set-admin-password "$FSS_ADMIN_PW" >/dev/null'
	else
		warn "No site $SITE_NAME: Administrator password not changed"
	fi

	info "Rotating the password of the Linux user $LINUX_USER"
	printf '%s:%s\n' "$LINUX_USER" "${new[LINUX_USER_PASSWORD]}" | chpasswd

	# The generated file from the build holds the old passwords; it is removed so they are not kept on disk.
	cred="/home/$LINUX_USER/.frappe-credentials/$(setting BENCH_NAME).txt"
	if [[ -f $cred ]]; then rm -f -- "$cred"; info "Removed the build's generated password file"; fi
	info "Passwords rotated. Nothing was written to disk; keep the new ones in a password manager."
}

cmd_services() {
	case ${1:-} in
	start)
		sudo -n systemctl start mariadb
		sudo -n systemctl start redis-server
		;;
	stop)
		sudo -n systemctl stop redis-server
		sudo -n systemctl stop mariadb
		;;
	status)
		systemctl is-active mariadb redis-server || true
		;;
	*) die "services needs start, stop or status" ;;
	esac
}

cmd_backup() {
	load "$1"
	local dest bdir marker
	dest=$(wslpath -a "$2")
	mkdir -p "$dest"
	bdir="$BENCH_DIR/sites/$SITE_NAME/private/backups"
	marker=$(mktemp)
	info "Backing up $SITE_NAME (database and files)"
	bench_run --site "$SITE_NAME" backup --with-files
	[[ -d $bdir ]] || die "No backup folder at $bdir"
	find "$bdir" -maxdepth 1 -type f -newer "$marker" -exec cp -- {} "$dest/" \;
	rm -f "$marker"
	info "Backup copied to $2"
}

cmd_cleanup() {
	load "$1"
	info "Stopping the services and bench"
	bench_stop || true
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
	link-apps) load "$1"; link_apps ;;
	migrate) load "$1"; migrate ;;
	services) cmd_services "$@" ;;
	bench-stop) load "$1"; bench_stop ;;
	bench-status)
		if pgrep -u "$(id -un)" -f 'honcho|bench start' >/dev/null 2>&1; then echo running; else echo stopped; fi ;;
	backup) cmd_backup "$@" ;;
	cleanup) cmd_cleanup "$@" ;;
	*) die "Unknown command '$cmd' (see the top of windows/lib/inside.sh)" ;;
	esac
}

main "$@"
