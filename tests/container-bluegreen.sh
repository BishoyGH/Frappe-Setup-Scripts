#!/usr/bin/env bash
# End-to-end blue/green upgrade test, run as root inside a fresh distro container (see ci.yml).
#
#   1. install Frappe v15 with tests/container-install.sh, and add a marker record to the site
#   2. bluegreen-upgrade.sh --to v16: a second bench (ci-bench-v16) is built, the site is copied
#      and migrated there; in production nginx then serves the new bench and the old one is stopped
#   3. production: switch back to the old bench (v15 answers again), then switch to v16 again
#   4. remove the old bench with remove-bench.sh; the new one keeps working
#
# Usage: tests/container-bluegreen.sh <development|production> [from-branch] [to-branch]
# Expects the repository at /src. Logs go to $FSS_LOG_DIR (default /logs).

set -Eeuo pipefail
MODE=${1:-production}
FROM=${2:-version-15}
TO=${3:-version-16}
SRC=${SRC:-/src}
export FSS_LOG_DIR=${FSS_LOG_DIR:-/logs}
export DB_ROOT_PASSWORD=ci-db-root-pw NO_COLOR=1
BLUE=/home/frappe/ci-bench
GREEN=/home/frappe/ci-bench-v${TO#version-}
if [[ "$MODE" == production ]]; then SITE=ci.example.com; else SITE=ci.localhost; fi

trap 'echo "FAIL: line $LINENO: \"$BASH_COMMAND\" exited with $?" >&2' ERR
step() { printf '\n\033[1;32m======== %s\033[0m\n' "$*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

step "Install $FROM ($MODE)"
CI_KEEP_BENCH=1 FRAPPE_BRANCH=$FROM bash "$SRC/tests/container-install.sh" "$MODE"

# A person running the script types their sudo password; the CI user has none.
echo 'frappe ALL=(ALL:ALL) NOPASSWD: ALL' >/etc/sudoers.d/zz-ci-bluegreen && chmod 440 /etc/sudoers.d/zz-ci-bluegreen

as_frappe() { sudo -u frappe -H env NO_COLOR=1 FSS_LOG_DIR="$FSS_LOG_DIR" DB_ROOT_PASSWORD="$DB_ROOT_PASSWORD" bash -lc "export PATH=\$HOME/.local/bin:\$PATH; $1"; }
bg() { as_frappe "bash ~/Frappe-Setup-Scripts/bluegreen-upgrade.sh --yes --plain $*"; }
db_name() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["db_name"])' "$1/sites/$SITE/site_config.json"; }
sql() { mariadb -N -B "$(db_name "$1")" -e "$2"; }  # root over the socket
frappe_db_major() { sql "$1" "SELECT app_version FROM \`tabInstalled Application\` WHERE app_name = 'frappe'" | cut -d. -f1; }
marker_count() { sql "$1" "SELECT COUNT(*) FROM tabToDo WHERE description LIKE '%ci-bluegreen-marker%'"; }

# live_bench: which bench nginx serves the site from (blue or green), by a file only that bench has.
# (Copying the site brings blue's files along, never green's.)
mark_benches() {
	as_frappe "echo blue >$BLUE/sites/$SITE/public/files/ci-blue-only.txt; echo green >$GREEN/sites/$SITE/public/files/ci-green-only.txt"
}
live_bench() {
	local _
	for _ in $(seq 1 30); do
		if curl -fsS -m 10 -H "Host: $SITE" http://127.0.0.1/files/ci-green-only.txt 2>/dev/null | grep -qx green; then echo green; return 0; fi
		if curl -fsS -m 10 -H "Host: $SITE" http://127.0.0.1/files/ci-blue-only.txt 2>/dev/null | grep -qx blue \
			&& curl -fsS -m 10 -H "Host: $SITE" http://127.0.0.1/api/method/ping 2>/dev/null | grep -q pong; then echo blue; return 0; fi
		sleep 2
	done
	echo none
}
pings_through_nginx() {
	local _
	for _ in $(seq 1 30); do
		curl -fsS -m 10 -H "Host: $SITE" http://127.0.0.1/api/method/ping 2>/dev/null | grep -q pong && return 0
		sleep 2
	done
	return 1
}

step "Before: a marker record on $SITE"
as_frappe "cd $BLUE && bench --site $SITE execute frappe.client.insert --kwargs '{\"doc\": {\"doctype\": \"ToDo\", \"description\": \"ci-bluegreen-marker\"}}'"
[[ "$(marker_count "$BLUE")" == 1 ]] || fail "marker not written"

# Give the old site an encryption key, as any site that has stored a password has, so the copy must carry it.
python3 - "$BLUE/sites/$SITE/site_config.json" <<'PY'
import json, secrets, sys, base64
p = sys.argv[1]; c = json.load(open(p))
c.setdefault("encryption_key", base64.urlsafe_b64encode(secrets.token_bytes(32)).decode())
json.dump(c, open(p, "w"), indent=1)
PY

step "Blue/green upgrade to $TO"
bg "--to $TO $BLUE" 2>&1 | tee /tmp/bg1.log
is_bench_dir() { [[ -d "$1/apps/frappe" && -d "$1/sites" ]]; }
is_bench_dir "$GREEN" || fail "the new bench $GREEN was not built"
[[ "$(frappe_db_major "$GREEN")" == "${TO#version-}" ]] || fail "the copied site's database is not on ${TO#version-}"
[[ "$(frappe_db_major "$BLUE")" == "${FROM#version-}" ]] || fail "the old site's database changed"
[[ "$(marker_count "$GREEN")" == 1 ]] || fail "the marker record was not copied"
[[ "$(db_name "$GREEN")" != "$(db_name "$BLUE")" ]] || fail "the copy uses the old site's database"
python3 - "$BLUE/sites/$SITE/site_config.json" "$GREEN/sites/$SITE/site_config.json" <<'PY' || fail "the encryption key was not copied"
import json, sys
a, b = (json.load(open(p)) for p in sys.argv[1:])
# Frappe writes the key only when something is first encrypted; a site without one has nothing to decrypt.
print("encryption_key:", "copied" if a.get("encryption_key") else "none on the old site yet")
sys.exit(0 if a.get("encryption_key") == b.get("encryption_key") else 1)
PY

if [[ "$MODE" != production ]]; then
	as_frappe "cd $GREEN && bench --site $SITE execute frappe.ping" | grep -q pong || fail "the new bench's site does not answer"
	as_frappe "cd $BLUE && bench --site $SITE execute frappe.ping" | grep -q pong || fail "the old bench's site does not answer any more"
	rm -f /etc/sudoers.d/zz-ci-bluegreen
	echo "All blue/green checks passed ($MODE, $FROM -> $TO)."
	exit 0
fi

grep -q 'is live' /tmp/bg1.log || fail "the switch did not finish"
mark_benches
[[ -e /etc/nginx/conf.d/ci-bench-v${TO#version-}.conf && ! -e /etc/nginx/conf.d/ci-bench.conf ]] || fail "nginx was not switched"
[[ "$(live_bench)" == green ]] || fail "nginx does not serve the new bench"
pings_through_nginx || fail "the site does not answer through nginx on the new bench"
supervisorctl status | grep -q '^ci-bench-web\|^ci-bench-workers\|^ci-bench-redis' && fail "the old bench is still running"

step "Switch back to the old bench"
bg "back --bench $GREEN" 2>&1 | tee /tmp/bg2.log
[[ "$(live_bench)" == blue ]] || fail "nginx does not serve the old bench after switching back"
python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); sys.exit(1 if c.get("maintenance_mode") else 0)' \
	"$BLUE/sites/common_site_config.json" || fail "the old bench is still in maintenance mode"

step "Switch to $TO again"
bg "switch --bench $GREEN" 2>&1 | tee /tmp/bg3.log
[[ "$(live_bench)" == green ]] || fail "nginx does not serve the new bench after switching again"
[[ "$(frappe_db_major "$GREEN")" == "${TO#version-}" ]] || fail "the site copied again is not on ${TO#version-}"

step "Remove the old bench"
as_frappe "bash ~/Frappe-Setup-Scripts/remove-bench.sh --bench $BLUE --yes --confirm ci-bench" </dev/null
[[ -e "$BLUE" ]] && fail "the old bench is still there"
pings_through_nginx || fail "the new bench stopped answering after the old one was removed"
[[ "$(marker_count "$GREEN")" == 1 ]] || fail "the marker record is gone"

rm -f /etc/sudoers.d/zz-ci-bluegreen
echo "All blue/green checks passed ($MODE, $FROM -> $TO, switched back and forth)."
