#!/usr/bin/env bash
# Checks for the Windows portable environment. Runs on Linux and in Git Bash on Windows:
#   bash windows/tests/test-windows.sh
#
#   1. the batch, PowerShell and shell files exist
#   2. .bat and .ps1 files use CRLF on every line; .sh files use LF only
#   3. config/settings.env has every key the scripts read
#   4. the shell glue parses and passes shellcheck (when shellcheck is installed)
#
# It does not run the build: that needs Administrator rights, WSL 2 and the Ubuntu 26.04 image.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$ROOT" || exit 1
failures=0
checks=0

pass() { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }

# 1. existence
for f in 1-build.bat 2-restore.bat 3-start.bat lib/common.bat lib/prompt-secret.ps1 lib/inside.sh \
	config/settings.env custom-apps/README.md; do
	if [[ -f windows/$f ]]; then pass "exists windows/$f"; else fail "missing windows/$f"; fi
done

# 2. line endings
crlf_ok() { # file: every line ends with CR LF, and no bare LF
	local f=$1 lines crs
	lines=$(wc -l <"$f")
	crs=$(grep -c $'\r$' "$f" || true)
	[[ $lines -gt 0 && $lines -eq $crs ]]
}
lf_ok() { # file: no CR anywhere
	! grep -q $'\r' "$1"
}
for f in windows/*.bat windows/lib/*.bat windows/lib/*.ps1 windows/config/settings.env; do
	[[ -f $f ]] || continue
	if crlf_ok "$f"; then pass "CRLF $f"; else fail "not CRLF on every line: $f"; fi
done
for f in windows/lib/*.sh windows/tests/*.sh; do
	if lf_ok "$f"; then pass "LF $f"; else fail "contains CR characters: $f"; fi
done

# batch files: setlocal in each script (common.bat is a library: it must NOT use setlocal, so its
# variables reach the caller), and an Administrator check in the two scripts that change the system
for f in windows/1-build.bat windows/2-restore.bat windows/3-start.bat; do
	if grep -qi '^setlocal' "$f" || grep -qi 'setlocal ' "$f"; then pass "setlocal in $f"; else fail "no setlocal in $f"; fi
done
for f in windows/1-build.bat windows/2-restore.bat; do
	if grep -q 'check_admin' "$f"; then pass "Administrator check in $f"; else fail "no Administrator check in $f"; fi
done

# 3. settings keys
required=(DISTRO_NAME UBUNTU_WSL_NAME UBUNTU_VERSION FRAPPE_BRANCH APPS BENCH_NAME SITE_NAME LINUX_USER
	CUSTOM_APPS DB_ROOT_PASSWORD ADMIN_PASSWORD LINUX_USER_PASSWORD)
for key in "${required[@]}"; do
	if grep -q "^$key=" windows/config/settings.env; then pass "settings.env has $key"; else fail "settings.env is missing $key"; fi
done
# every key must have a comment line above it (the spec asks for one on every key)
prev=''
while IFS= read -r line; do
	line=${line%$'\r'}
	if [[ $line =~ ^[A-Z_]+= ]]; then
		if [[ $prev != \#* ]]; then fail "settings.env: no comment above ${line%%=*}"; fi
	fi
	prev=$line
done <windows/config/settings.env
pass "settings.env keys are commented"

# 4. shell glue
if bash -n windows/lib/inside.sh; then pass "bash -n windows/lib/inside.sh"; else fail "syntax error in windows/lib/inside.sh"; fi
if command -v shellcheck >/dev/null 2>&1; then
	if shellcheck -x windows/lib/inside.sh windows/tests/test-windows.sh; then
		pass "shellcheck windows/lib/inside.sh"
	else
		fail "shellcheck reports problems in windows/lib/inside.sh"
	fi
else
	echo "skip  shellcheck is not installed"
fi

echo
echo "$((checks - failures))/$checks checks passed"
((failures == 0))
