#!/usr/bin/env bash
# End-to-end test of notebook.sh in a fresh ubuntu:22.04 container, the base system of Google Colab
# and Kaggle: root, no systemd, a machine that is thrown away. Run twice, in two containers that
# share the snapshot folder (see .github/workflows/ci.yml):
#
#   install   notebook.sh up (new bench), check the site, add a custom app from git, write a value
#             to the database, save a snapshot
#   restore   a brand-new container: notebook.sh up must restore the snapshot instead of installing,
#             and the app, its code and the value must be back; then try a real Cloudflare tunnel
#             (reported, not required: it depends on an outside service)
#
# Not covered here (only on Colab/Kaggle themselves): Google Drive, Colab/Kaggle secrets, Colab's proxy.
#
# Usage: tests/container-notebook.sh <install|restore>
# Expects the repository at /src and the snapshot folder at /store. Logs go to $FSS_LOG_DIR (default /logs).

set -euo pipefail
PHASE=${1:?install or restore}
SRC=${SRC:-/src}
STORE=${STORE:-/store}
SITE=dev.localhost
export FSS_LOG_DIR=${FSS_LOG_DIR:-/logs} NO_COLOR=1
# No DB_ROOT_PASSWORD / ADMIN_PASSWORD: like a notebook without secrets, notebook.sh generates them.
unset DB_ROOT_PASSWORD ADMIN_PASSWORD
# Look like Colab (platform detection), but keep snapshots in /store instead of Google Drive.
export COLAB_RELEASE_TAG=ci-fake-colab
mkdir -p "$FSS_LOG_DIR" && chmod 777 "$FSS_LOG_DIR"

step() { printf '\n\033[1;35m######## %s\033[0m\n' "$*"; }
fail() { echo "FAILED: $*" >&2; exit 1; }
nbsh() { bash "$SRC/notebook.sh" "$@"; }

# Colab and Kaggle come with git, curl and Python; a bare ubuntu image does not.
step "prepare a Colab-like machine"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get install -y -qq git curl ca-certificates python3 >/dev/null

port() { nbsh port; }
get() { curl -fsS -m 20 "$@"; }
check_site() {
	local p
	p=$(port)
	get "http://127.0.0.1:$p/api/method/ping" | grep -q pong || fail "the site does not answer on port $p"
	# The web server is pinned to the site, so any host name works (tunnel, Colab proxy).
	get -H "Host: some-name.trycloudflare.com" "http://127.0.0.1:$p/api/method/ping" | grep -q pong \
		|| fail "the site does not answer for another host name"
}

if [[ "$PHASE" == install ]]; then
	step "1/4 up: a new development bench"
	nbsh up --frappe-branch "${FRAPPE_BRANCH:-latest}" --site "$SITE" --no-tunnel --no-watch --store "$STORE"
	check_site
	nbsh status
	admin_pw=$(nbsh credentials 2>/dev/null | sed -n 's/^ADMIN_PASSWORD=//p')
	[[ -n "$admin_pw" ]] || fail "notebook.sh credentials shows no generated Administrator password"
	curl -fsS -m 20 -X POST "http://127.0.0.1:$(port)/api/method/login" --data-urlencode usr=Administrator \
		--data-urlencode "pwd=$admin_pw" | grep -q 'Logged In' || fail "cannot log in with the generated Administrator password"

	step "2/4 app: a custom app from a git repository"
	# A minimal Frappe app with a whitelisted method, committed to a local repository.
	sudo -u frappe -H bash -euc '
		d=~/ci-src/ci_app; mkdir -p "$d/ci_app/ci_app"; cd "$d"
		cat >pyproject.toml <<EOF
[project]
name = "ci_app"
authors = [{ name = "CI", email = "ci@example.com" }]
description = "notebook.sh CI app"
requires-python = ">=3.10"
readme = "README.md"
dynamic = ["version"]
dependencies = []

[build-system]
requires = ["flit_core >=3.4,<4"]
build-backend = "flit_core.buildapi"
EOF
		echo "# ci_app" >README.md
		echo "__version__ = \"0.0.1\"" >ci_app/__init__.py
		printf "app_name = \"ci_app\"\napp_title = \"CI App\"\napp_publisher = \"CI\"\napp_description = \"CI\"\napp_email = \"ci@example.com\"\napp_license = \"mit\"\n" >ci_app/hooks.py
		echo "CI App" >ci_app/modules.txt
		printf "[pre_model_sync]\n\n[post_model_sync]\n" >ci_app/patches.txt
		: >ci_app/ci_app/__init__.py
		printf "import frappe\n\n\n@frappe.whitelist(allow_guest=True)\ndef hello():\n\treturn \"hello from ci_app\"\n" >ci_app/api.py
		git init -q -b main . && git add -A && git -c user.email=ci@example.com -c user.name=CI commit -q -m "ci_app"
	'
	nbsh app --app-url /home/frappe/ci-src/ci_app --app-branch main
	get "http://127.0.0.1:$(port)/api/method/ci_app.api.hello" | grep -q 'hello from ci_app' \
		|| fail "the app's code is not served after notebook.sh app (was the bench restarted?)"
	nbsh bench --site "$SITE" list-apps | grep -q '^ci_app' || fail "ci_app is not installed on $SITE"

	step "3/4 a value in the database, to find again after the restore"
	nbsh bench --site "$SITE" execute frappe.db.set_single_value --args '["System Settings", "app_name", "CI Notebook Marker"]'
	nbsh bench --site "$SITE" execute frappe.db.get_single_value --args '["System Settings", "app_name"]' | grep -q "CI Notebook Marker" \
		|| fail "could not write the marker"

	step "4/4 save"
	nbsh save --store "$STORE"
	snap=$(find "$STORE" -maxdepth 1 -name 'frappe-frappe-bench-*.tar.gz' | sort | tail -1)
	[[ -n "$snap" ]] || fail "no snapshot in $STORE"
	manifest=$(tar -xzf "$snap" -O frappe-notebook.manifest)
	echo "$manifest"
	grep -qx 'db=hot' <<<"$manifest" || fail "the database was not copied with mariadb-backup"
	tar -tzf "$snap" | grep -q '\.git-credentials$' && fail "the snapshot contains git credentials"
	ls -lh "$STORE"
	nbsh stop
	db_pw=$(nbsh credentials 2>/dev/null | sed -n 's/^DB_ROOT_PASSWORD=//p')
	grep -rlF -e "$admin_pw" -e "$db_pw" "$FSS_LOG_DIR" /root/frappe-setup-logs /home/frappe/frappe-setup-logs && fail "a password leaked into the logs"
	echo "Install phase passed."
	exit 0
fi

[[ "$PHASE" == restore ]] || fail "unknown phase: $PHASE"
step "1/3 up on a new machine: must restore the snapshot"
[[ -e /home/frappe ]] && fail "this container is not fresh"
nbsh up --no-tunnel --no-watch --store "$STORE" 2>&1 | tee /tmp/up.log
grep -q 'Restoring ' /tmp/up.log || fail "up installed a new bench instead of restoring the snapshot"
grep -q 'Installing a development bench' /tmp/up.log && fail "up ran install.sh"
check_site

step "2/3 the app and the data are back"
get "http://127.0.0.1:$(port)/api/method/ci_app.api.hello" | grep -q 'hello from ci_app' || fail "ci_app's code is not back"
nbsh bench --site "$SITE" execute frappe.db.get_single_value --args '["System Settings", "app_name"]' | grep -q "CI Notebook Marker" \
	|| fail "the database value is not back"
sudo -u frappe -H git -C /home/frappe/frappe-bench/apps/ci_app log --oneline | grep -q ci_app || fail "the app's git history is not back"
nbsh status

step "3/3 a real Cloudflare quick tunnel (informational)"
if nbsh tunnel; then
	url=$(grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' /home/frappe/frappe-bench/.notebook/tunnel.log | tail -1)
	ok=0
	for _ in $(seq 1 20); do
		if curl -fsS -m 15 "$url/api/method/ping" 2>/dev/null | grep -q pong; then ok=1; break; fi
		sleep 3
	done
	if ((ok)); then echo "The site answers through $url."
	else echo "::warning::The tunnel started ($url) but did not answer from here (DNS or Cloudflare); not a failure."
	fi
	nbsh tunnel --stop
else
	echo "::warning::cloudflared could not open a tunnel from CI; not a failure."
fi
nbsh stop
echo "Restore phase passed."
