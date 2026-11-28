#!/usr/bin/env bash
# End-to-end update test, run as root inside a fresh distro container (see .github/workflows/ci.yml).
#
#   1. install Frappe v15 with tests/container-install.sh (resume and ops checks included)
#   2. update-bench.sh --action upgrade --to v16, with a migration that really fails half-way:
#      the automatic rollback must bring back v15 code, Python, Node and the database, and the
#      site must answer again with its data intact
#   3. the same upgrade again, without the failure: the bench must end on v16 and answer
#
# Usage: tests/container-update.sh <development|production> [from-branch] [to-branch]
# Expects the repository at /src. Logs go to $FSS_LOG_DIR (default /logs).

set -Eeuo pipefail
MODE=${1:-production}
FROM=${2:-version-15}
TO=${3:-version-16}
SRC=${SRC:-/src}
export FSS_LOG_DIR=${FSS_LOG_DIR:-/logs}
export DB_ROOT_PASSWORD=ci-db-root-pw NO_COLOR=1
BENCH=/home/frappe/ci-bench
if [[ "$MODE" == production ]]; then SITE=ci.example.com; else SITE=ci.localhost; fi

# set -e stops silently; say which command stopped the test.
trap 'echo "FAIL: line $LINENO: \"$BASH_COMMAND\" exited with $?" >&2' ERR
step() { printf '\n\033[1;36m======== %s\033[0m\n' "$*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

step "Install $FROM ($MODE)"
CI_KEEP_BENCH=1 FRAPPE_BRANCH=$FROM bash "$SRC/tests/container-install.sh" "$MODE"

# A person running update-bench.sh types their sudo password; the CI user has none.
echo 'frappe ALL=(ALL:ALL) NOPASSWD: ALL' >/etc/sudoers.d/zz-ci-update && chmod 440 /etc/sudoers.d/zz-ci-update

as_frappe() { sudo -u frappe -H env NO_COLOR=1 FSS_LOG_DIR="$FSS_LOG_DIR" bash -lc "export PATH=\$HOME/.local/bin:\$PATH; cd $BENCH; $1"; }
fbench() { as_frappe "bench $*"; }
db_name() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["db_name"])' "$BENCH/sites/$SITE/site_config.json"; }
sql() { mariadb -uroot -p"$DB_ROOT_PASSWORD" -N -B "$(db_name)" -e "$1" 2>/dev/null || mysql -uroot -p"$DB_ROOT_PASSWORD" -N -B "$(db_name)" -e "$1"; }
frappe_db_version() { sql "SELECT app_version FROM \`tabInstalled Application\` WHERE app_name = 'frappe'"; }
env_python() { "$BENCH/env/bin/python" -c 'import sys; print(f"{sys.version_info[0]}.{sys.version_info[1]}")'; }
upgrade() {
	sudo -u frappe -H env ASSUME_DEFAULTS=1 NO_COLOR=1 FSS_LOG_DIR="$FSS_LOG_DIR" \
		bash /home/frappe/Frappe-Setup-Scripts/update-bench.sh --yes --plain --action upgrade --to "$TO" "$BENCH"
}

# site_answers: /api/method/ping through nginx (production) or bench execute (development)
site_answers() {
	local _
	if [[ "$MODE" == production ]]; then
		for _ in $(seq 1 45); do
			curl -fsS -m 10 -H "Host: $SITE" http://127.0.0.1/api/method/ping 2>/dev/null | grep -q pong && return 0
			sleep 2
		done
		sudo supervisorctl status || true
		return 1
	fi
	fbench --site "$SITE" execute frappe.ping | grep -q pong
}

# check_bench <major> <python>: code, Python env, database and site all match <major>
check_bench() {
	local major=$1 py=$2 branch ver dbver
	branch=$(as_frappe "git -C apps/frappe rev-parse --abbrev-ref HEAD")  # as root, git refuses the repo (owned by frappe)
	ver=$(grep -oE '__version__\s*=\s*"[^"]+"' "$BENCH/apps/frappe/frappe/__init__.py" | grep -oE '[0-9][^"]*')
	dbver=$(frappe_db_version)
	echo "frappe branch=$branch code=$ver database=$dbver python=$(env_python) node=$(as_frappe 'node --version' || true)"
	[[ "$branch" == "version-$major" ]] || fail "frappe is on branch $branch, expected version-$major"
	[[ "$ver" == "$major".* ]] || fail "frappe code is $ver, expected $major.x"
	[[ "$dbver" == "$major".* ]] || fail "the database says frappe $dbver, expected $major.x"
	[[ "$(env_python)" == "$py" ]] || fail "the bench env runs Python $(env_python), expected $py"
	python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); sys.exit(1 if c.get("maintenance_mode") or c.get("pause_scheduler") else 0)' \
		"$BENCH/sites/common_site_config.json" || fail "maintenance mode or the paused scheduler is still on"
	site_answers || fail "$SITE does not answer"
	[[ "$(sql "SELECT COUNT(*) FROM tabToDo WHERE description LIKE '%ci-update-marker%'")" == 1 ]] || fail "the marker ToDo is missing"
	echo "OK: bench is healthy on v$major"
}

step "Before the upgrade"
fbench --site "$SITE" execute frappe.client.insert --kwargs "'{\"doc\": {\"doctype\": \"ToDo\", \"description\": \"ci-update-marker\"}}'"
check_bench "${FROM#version-}" 3.11

step "Upgrade to $TO with a migration that fails half-way"
# Every patch Frappe runs is written to the Patch Log; refusing that insert makes the first
# new patch of the upgrade fail, after the code, Python env and Node have already been switched.
sql "CREATE TRIGGER ci_fail_migrate BEFORE INSERT ON \`tabPatch Log\` FOR EACH ROW
	SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'CI: simulated failure during migrate'"
rc=0; upgrade 2>&1 | tee /tmp/upgrade1.log || rc=$?
echo "update-bench.sh exited with $rc"
((rc != 0)) || fail "the upgrade should have failed"
grep -q 'CI: simulated failure during migrate' /tmp/upgrade1.log || fail "the upgrade failed, but not in the migration"
grep -q 'Rolled back to' /tmp/upgrade1.log || fail "the automatic rollback did not finish cleanly"
grep -q 'was rolled back' /tmp/upgrade1.log || fail "update-bench.sh did not report the rollback"
sql 'DROP TRIGGER IF EXISTS ci_fail_migrate'

step "After the rollback: back on ${FROM}"
check_bench "${FROM#version-}" 3.11
[[ "$(tr -d '[:space:]' <"$BENCH/.nvmrc")" == 18 ]] || fail ".nvmrc is $(cat "$BENCH/.nvmrc"), expected 18 after the rollback"

step "Upgrade to $TO again, without the failure"
rc=0; upgrade 2>&1 | tee /tmp/upgrade2.log || rc=$?
((rc == 0)) || fail "the upgrade failed (exit $rc): $(grep -E 'did not finish|Not answering' /tmp/upgrade2.log | head -3)"
check_bench "${TO#version-}" 3.14
[[ "$(tr -d '[:space:]' <"$BENCH/.nvmrc")" == 24 ]] || fail ".nvmrc is $(cat "$BENCH/.nvmrc"), expected 24"
grep -q "FRAPPE_BRANCH=$TO" "$BENCH/.frappe-setup.env" || fail ".frappe-setup.env still names the old branch"

rm -f /etc/sudoers.d/zz-ci-update
echo "All update checks passed ($MODE, $FROM -> $TO, with a failed upgrade rolled back)."
