#!/usr/bin/env bash
# shellcheck shell=bash
# Helpers for notebook.sh: a throwaway development bench on Google Colab or Kaggle (or any other
# root shell without systemd). Platform detection, persistent storage, git tokens, the background
# `bench start`, the public tunnel and snapshots.
# Requires lib/common.sh to be sourced first.

[[ -n "${_FSS_NOTEBOOK_LOADED:-}" ]] && return 0
_FSS_NOTEBOOK_LOADED=1

CLOUDFLARED_VERSION="${CLOUDFLARED_VERSION:-latest}"

# --------------------------------------------------------------------------
# Platform
# --------------------------------------------------------------------------
# nb_platform: colab | kaggle | generic. FSS_NB_PLATFORM overrides the detection.
nb_platform() {
	if [[ -n "${FSS_NB_PLATFORM:-}" ]]; then echo "$FSS_NB_PLATFORM"; return 0; fi
	if [[ -n "${COLAB_RELEASE_TAG:-}${COLAB_JUPYTER_IP:-}${COLAB_BACKEND_VERSION:-}" ]]; then echo colab
	elif [[ -n "${KAGGLE_KERNEL_RUN_TYPE:-}${KAGGLE_URL_BASE:-}" || -d /kaggle/working ]]; then echo kaggle
	else echo generic
	fi
}

nb_platform_title() {
	case "$1" in
		colab) echo "Google Colab" ;;
		kaggle) echo "Kaggle" ;;
		*) echo "a generic Linux shell" ;;
	esac
}

# nb_default_store <platform>: where snapshots go when --store / FSS_NB_STORE is not given.
#   colab:  Google Drive (mounted by the notebook at /content/drive)
#   kaggle: /kaggle/working, which Kaggle keeps when you save a version (or with "Persistence: Files")
#   other:  ~/frappe-notebook
nb_default_store() {
	case "$1" in
		colab) echo "${FSS_NB_DRIVE:-/content/drive/MyDrive}/frappe-notebook" ;;
		kaggle) echo "${FSS_NB_KAGGLE_WORKING:-/kaggle/working}/frappe-notebook" ;;
		*) echo "$HOME/frappe-notebook" ;;
	esac
}

# nb_store_problem <platform> <store>: why snapshots cannot be written there (empty = fine).
nb_store_problem() {
	local platform=$1 store=$2 parent
	parent=$(dirname "$store")
	if [[ "$platform" == colab && "$store" == "${FSS_NB_DRIVE:-/content/drive/MyDrive}"/* && ! -d "${FSS_NB_DRIVE:-/content/drive/MyDrive}" ]]; then
		echo "Google Drive is not mounted. Run the notebook's 'Persistent storage' cell (drive.mount) first, or pass --store DIR."
		return 0
	fi
	if [[ ! -d "$store" && ! -d "$parent" ]]; then
		echo "$parent does not exist. Pass --store DIR with a folder that does."
		return 0
	fi
	return 0
}

# nb_snapshot_candidates <platform> <store> <bench-name>: snapshot files, newest first. On Kaggle,
# snapshots attached as a dataset (/kaggle/input/<dataset>/...) count too.
nb_snapshot_candidates() {
	local platform=$1 store=$2 name=$3
	{
		[[ -d "$store" ]] && find "$store" -maxdepth 1 -type f -name "frappe-$name-*.tar.gz" 2>/dev/null
		if [[ "$platform" == kaggle && -d "${FSS_NB_KAGGLE_INPUT:-/kaggle/input}" ]]; then
			find "${FSS_NB_KAGGLE_INPUT:-/kaggle/input}" -maxdepth 3 -type f -name "frappe-$name-*.tar.gz" 2>/dev/null
		fi
	} | awk -F/ '{ print $NF "\t" $0 }' | sort -r | cut -f2-
	return 0
}

nb_snapshot_name() { printf 'frappe-%s-%s.tar.gz\n' "$1" "${2:-$(date +%Y%m%d-%H%M%S)}"; }

# nb_prune_snapshots <store> <bench-name> <keep>: delete all but the newest <keep> snapshots.
nb_prune_snapshots() {
	local store=$1 name=$2 keep=$3 f
	[[ "$keep" =~ ^[0-9]+$ && "$keep" -ge 1 ]] || return 0
	while IFS= read -r f; do
		[[ -n "$f" ]] || continue
		rm -f -- "$f" && info "Removed the old snapshot $(basename "$f")."
	done < <(find "$store" -maxdepth 1 -type f -name "frappe-$name-*.tar.gz" -printf '%f\n' 2>/dev/null \
		| sort -r | tail -n +$((keep + 1)) | sed "s#^#$store/#")
	return 0
}

# --------------------------------------------------------------------------
# Git tokens for private apps
# --------------------------------------------------------------------------
# nb_git_host <https-url>: the host part (github.com), nothing for other URL forms.
nb_git_host() {
	[[ "$1" =~ ^https?://([^/@]+@)?([^/:]+)(:[0-9]+)?/ ]] || return 1
	printf '%s\n' "${BASH_REMATCH[2],,}"
}

# nb_token_user <host>: the user name that goes with an access token on that host.
nb_token_user() {
	if [[ -n "${GIT_TOKEN_USER:-}" ]]; then echo "$GIT_TOKEN_USER"; return 0; fi
	case "$1" in
		github.com|*.github.com|*ghe.com) echo x-access-token ;;
		gitlab.com|gitlab.*) echo oauth2 ;;
		bitbucket.org) echo x-token-auth ;;
		*) echo git ;;
	esac
}

# nb_urlencode <string>
nb_urlencode() {
	python3 -I -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"
}

# nb_credential_line <url> <token>: a line for git's credential store (~/.git-credentials).
nb_credential_line() {
	local host user
	host=$(nb_git_host "$1") || return 1
	user=$(nb_token_user "$host")
	printf 'https://%s:%s@%s\n' "$(nb_urlencode "$user")" "$(nb_urlencode "$2")" "$host"
}

# nb_strip_url_credentials <url>: https://user:token@host/x -> https://host/x (never store a token
# in a remote URL: it would end up in apps/<app>/.git/config and in every snapshot).
nb_strip_url_credentials() {
	if [[ "$1" =~ ^(https?://)[^/@]+@(.*)$ ]]; then printf '%s%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
	else printf '%s\n' "$1"
	fi
}

# nb_url_token <url>: the token embedded in https://[user:]token@host/..., if any.
nb_url_token() {
	[[ "$1" =~ ^https?://([^/@]+)@ ]] || return 1
	local cred=${BASH_REMATCH[1]}
	printf '%s\n' "${cred#*:}"
}

# nb_store_credential <credentials-file> <url> <token>: add or replace the host's line. The file is
# only readable by its owner; snapshots leave it out, so the token comes from the notebook's secrets
# each session.
nb_store_credential() {
	local file=$1 url=$2 token=$3 line host
	line=$(nb_credential_line "$url" "$token") || { warn "Tokens work with https:// URLs only; $url is not one."; return 1; }
	host=$(nb_git_host "$url")
	( umask 077; touch "$file" )
	chmod 600 "$file"
	local tmp
	tmp=$(mktemp "$file.XXXXXX")
	grep -vE "^https://[^@]*@${host//./\\.}/?\$" "$file" >"$tmp" 2>/dev/null || true
	printf '%s\n' "$line" >>"$tmp"
	chmod 600 "$tmp"
	mv -f "$tmp" "$file"
}

# --------------------------------------------------------------------------
# bench start in the background
# --------------------------------------------------------------------------
# nb_procfile <Procfile> <site> <watch 0|1>: the Procfile that notebook.sh starts with
# `bench start --procfile`. Redis is started separately (so a Redis that is already up does not
# make honcho stop everything), the web server is pinned to the site (so it answers on any host
# name: the tunnel's, Colab's proxy, localhost), and `bench watch` is optional.
nb_procfile() {
	local src=$1 site=$2 watch=$3
	awk -v site="$site" -v watch="$watch" '
		/^redis_[a-z_]*:/ { next }
		/^watch:/ && watch != 1 { next }
		/^web:[[:space:]]*bench serve/ && site != "" { sub(/bench serve/, "bench --site " site " serve") }
		{ print }
	' "$src"
}

# nb_pid_alive <pidfile>
nb_pid_alive() {
	local pid
	[[ -s "$1" ]] || return 1
	pid=$(tr -dc '0-9' <"$1")
	[[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null || return 1
	# An exited process that nobody reaped (a zombie) still answers kill -0.
	[[ "$(ps -o stat= -p "$pid" 2>/dev/null)" != Z* ]]
}

# nb_stop_pidfile <pidfile> [what]: stop a process group started by notebook.sh.
nb_stop_pidfile() {
	local file=$1 what=${2:-process} pid _
	nb_pid_alive "$file" || { rm -f "$file"; return 0; }
	pid=$(tr -dc '0-9' <"$file")
	kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
	for _ in $(seq 1 20); do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
	if kill -0 "$pid" 2>/dev/null; then
		kill -KILL -- "-$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null || true
	fi
	rm -f "$file"
	info "Stopped the $what."
}

# nb_http_ok <url>: the site answers (any HTTP status below 500).
nb_http_ok() {
	local code
	code=$(curl -s -o /dev/null -m 10 -w '%{http_code}' "$1" 2>/dev/null) || return 1
	[[ "$code" =~ ^[1-4][0-9][0-9]$ ]]
}

# nb_wait_http <url> <seconds>
nb_wait_http() {
	local url=$1 secs=$2 i
	for ((i = 0; i < secs; i += 2)); do
		nb_http_ok "$url" && return 0
		sleep 2
	done
	return 1
}

# --------------------------------------------------------------------------
# Tunnel (Cloudflare quick tunnel: no account, a random https://*.trycloudflare.com address)
# --------------------------------------------------------------------------
# nb_tunnel_url <logfile>: the public address cloudflared printed.
nb_tunnel_url() {
	[[ -f "$1" ]] || return 1
	grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' "$1" | grep -v '^https://api\.' | tail -1 | grep .
}

nb_cloudflared_asset() {
	case "$(uname -m)" in
		x86_64|amd64) echo cloudflared-linux-amd64 ;;
		aarch64|arm64) echo cloudflared-linux-arm64 ;;
		*) return 1 ;;
	esac
}

# nb_install_cloudflared <dir>: download the cloudflared binary to <dir> (no package needed).
nb_install_cloudflared() {
	local dir=$1 asset url
	if command -v cloudflared >/dev/null 2>&1; then command -v cloudflared; return 0; fi
	[[ -x "$dir/cloudflared" ]] && { echo "$dir/cloudflared"; return 0; }
	asset=$(nb_cloudflared_asset) || { warn "No cloudflared build for $(uname -m)."; return 1; }
	if [[ "$CLOUDFLARED_VERSION" == latest ]]; then
		url="https://github.com/cloudflare/cloudflared/releases/latest/download/$asset"
	else
		url="https://github.com/cloudflare/cloudflared/releases/download/$CLOUDFLARED_VERSION/$asset"
	fi
	mkdir -p "$dir"
	info "Downloading cloudflared ($url)"
	curl -fsSL --retry 3 -o "$dir/cloudflared.part" "$url" >&2 || { rm -f "$dir/cloudflared.part"; warn "Could not download cloudflared."; return 1; }
	chmod 755 "$dir/cloudflared.part" && mv -f "$dir/cloudflared.part" "$dir/cloudflared"
	echo "$dir/cloudflared"
}

# --------------------------------------------------------------------------
# Small key=value settings file (which user, bench and site the notebook uses)
# --------------------------------------------------------------------------
NB_CONF_KEYS=(NB_USER NB_BENCH NB_SITE NB_STORE NB_WATCH)

# nb_load_conf <file>: KEY=value lines; values already set in the environment win.
nb_load_conf() {
	local file=$1 line key val
	[[ -f "$file" ]] || return 0
	while IFS= read -r line || [[ -n "$line" ]]; do
		[[ "$line" =~ ^(NB_[A-Z_]+)=(.*)$ ]] || continue
		key=${BASH_REMATCH[1]} val=${BASH_REMATCH[2]}
		[[ " ${NB_CONF_KEYS[*]} " == *" $key "* ]] || continue
		[[ -n "${!key:-}" ]] || printf -v "$key" '%s' "$val"
	done <"$file"
	return 0
}

nb_save_conf() {
	local file=$1 k
	mkdir -p "$(dirname "$file")"
	(
		umask 077
		{
			echo "# Written by Frappe-Setup-Scripts (notebook.sh)"
			for k in "${NB_CONF_KEYS[@]}"; do printf '%s=%s\n' "$k" "${!k:-}"; done
		} >"$file"
	)
}

# nb_manifest_value <manifest-text> <key>
nb_manifest_value() { sed -n "s/^$2=//p" <<<"$1" | head -1; }

# Passwords for an unattended install: the notebook's secrets, else the ones generated by an earlier
# (unfinished) run, else new ones. Generated ones are kept in a file only the bench user can read
# (it goes into snapshots, like the bench), and `./notebook.sh credentials` prints them.
# Uses NB_HOME, NB_USER, NB_SITE and BENCH_NAME.
nb_password_file() { printf '%s/.frappe-credentials/notebook-%s.txt\n' "$NB_HOME" "$BENCH_NAME"; }
ensure_install_passwords() {
	local file key saved new=0
	file=$(nb_password_file)
	for key in DB_ROOT_PASSWORD ADMIN_PASSWORD; do
		[[ -n "${!key:-}" ]] && continue
		saved=''
		[[ -r "$file" ]] && saved=$(sed -n "s/^$key=//p" "$file" | tail -1)
		if [[ -n "$saved" ]]; then printf -v "$key" '%s' "$saved"
		else printf -v "$key" '%s' "$(gen_password 20)"; new=1
		fi
		export "${key?}"
		mask_secret "${!key}"
	done
	((new)) || return 0
	mkdir -p "$(dirname "$file")"
	( umask 077; { echo "# Generated by notebook.sh for $BENCH_NAME (site $NB_SITE)"; echo "DB_ROOT_PASSWORD=$DB_ROOT_PASSWORD"; echo "ADMIN_PASSWORD=$ADMIN_PASSWORD"; } >"$file" )
	if [[ "$(id -un)" != "$NB_USER" ]]; then chown -R "$NB_USER:" "$(dirname "$file")"; fi
	info "Generated the MariaDB root and Administrator passwords (no secrets set); see them with: ./notebook.sh credentials"
}
