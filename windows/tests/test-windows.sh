#!/usr/bin/env bash
# Checks for the Windows portable environment. Runs on Linux and in Git Bash on Windows:
#   bash windows/tests/test-windows.sh
#
#   1. the batch, PowerShell, shell and list files exist, and the old custom-apps folder is gone
#   2. .bat and .ps1 files use CRLF on every line; .sh and list files use LF only
#   3. config/settings.env has every key the scripts read, for every version in VERSIONS
#   4. the app list files parse with the same rules as inside.sh, and the example lines are valid
#   5. the shell glue parses and passes shellcheck (when shellcheck is installed)
#   6. the batch files only call inside.sh commands that exist, and never use the old custom-apps model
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
	config/settings.env apps/README.md apps/v15.txt apps/v16.txt; do
	if [[ -f windows/$f ]]; then pass "exists windows/$f"; else fail "missing windows/$f"; fi
done
if [[ -e windows/custom-apps ]]; then fail "windows/custom-apps still exists (apps now live in windows/apps)"; else pass "windows/custom-apps is removed"; fi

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
for f in windows/lib/*.sh windows/tests/*.sh windows/apps/*.txt; do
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
settings=windows/config/settings.env
required=(DISTRO_NAME UBUNTU_WSL_NAME UBUNTU_VERSION LINUX_USER VERSIONS DEFAULT_VERSION
	DB_ROOT_PASSWORD ADMIN_PASSWORD LINUX_USER_PASSWORD)
if grep -q '^CUSTOM_APPS=' "$settings"; then fail "settings.env still has CUSTOM_APPS (use windows/apps/<version>.txt)"; else pass "settings.env has no CUSTOM_APPS"; fi
versions=$(sed -n 's/^VERSIONS=//p' "$settings" | tr -d '\r' | tr ',' ' ')
if [[ -z $versions ]]; then fail "settings.env: VERSIONS is empty"; fi
for v in $versions; do
	s=${v^^}
	required+=("FRAPPE_BRANCH_$s" "APPS_$s" "BENCH_NAME_$s" "SITE_NAME_$s")
	if [[ -f windows/apps/$v.txt ]]; then pass "app list windows/apps/$v.txt for $v"; else fail "missing windows/apps/$v.txt for $v"; fi
done
default_version=$(sed -n 's/^DEFAULT_VERSION=//p' "$settings" | tr -d '\r')
case ",${versions// /,}," in
*",$default_version,"*) pass "DEFAULT_VERSION ($default_version) is one of VERSIONS" ;;
*) fail "DEFAULT_VERSION ($default_version) is not in VERSIONS" ;;
esac
for key in "${required[@]}"; do
	if grep -q "^$key=" "$settings"; then pass "settings.env has $key"; else fail "settings.env is missing $key"; fi
done
# every key must have a comment line above it (the spec asks for one on every key)
prev=''
while IFS= read -r line; do
	line=${line%$'\r'}
	if [[ $line =~ ^[A-Z_0-9]+= ]]; then
		if [[ $prev != \#* ]]; then fail "settings.env: no comment above ${line%%=*}"; fi
	fi
	prev=$line
done <"$settings"
pass "settings.env keys are commented"

# 4. app list files: each non-comment line is a git URL, a URL@branch, or a plain app name
allowed_src='^[A-Za-z0-9._:/~+@-]+$'
allowed_branch='^[A-Za-z0-9._/+-]+$'
for list in windows/apps/*.txt; do
	[[ -f $list ]] || continue
	bad=0
	while IFS= read -r line || [[ -n $line ]]; do
		line=${line%$'\r'}
		line=${line%%[[:space:]]#*}
		line=${line#"${line%%[![:space:]]*}"}
		line=${line%"${line##*[![:space:]]}"}
		[[ -z $line || ${line:0:1} == '#' ]] && continue
		src=$line
		if [[ $line == *@* ]]; then
			after=${line##*@}
			base=${line%@*}
			if [[ $after =~ $allowed_branch && $base == *[/:]* ]]; then src=$base; fi
		fi
		if [[ ! $src =~ $allowed_src ]]; then bad=1; echo "      bad line in $list: $line"; fi
	done <"$list"
	if ((bad)); then fail "$list has lines the menu would refuse"; else pass "$list lines are valid"; fi
done

# 5. shell glue
if bash -n windows/lib/inside.sh; then pass "bash -n windows/lib/inside.sh"; else fail "syntax error in windows/lib/inside.sh"; fi
if command -v shellcheck >/dev/null 2>&1; then
	if shellcheck -x windows/lib/inside.sh windows/tests/test-windows.sh; then
		pass "shellcheck windows/lib/inside.sh and the test script"
	else
		fail "shellcheck reports problems in windows/lib/inside.sh or the test script"
	fi
else
	echo "skip  shellcheck is not installed"
fi

# 6. every inside.sh command the batch files call exists, and nothing uses the old custom-apps model
commands=$(sed -n '/^main() {/,/^}/p' windows/lib/inside.sh | sed -n 's/^[[:space:]]*\([a-z-][a-z-]*\)) .*/\1/p' | sort -u)
called=$(grep -ohE 'inside\.sh" [a-z-]+|bash "%INSIDE%" [a-z-]+' windows/*.bat | awk '{print $NF}' | sort -u)
while IFS= read -r cmd; do
	[[ -n $cmd ]] || continue
	if grep -qx -- "$cmd" <<<"$commands"; then pass "batch calls inside.sh $cmd, which exists"; else fail "batch calls inside.sh $cmd, which does not exist"; fi
done <<<"$called"
if grep -qi 'custom-apps\|CUSTOM_APPS\|link-apps' windows/*.bat windows/lib/*; then
	fail "old custom-apps model still referenced in windows/"
else
	pass "no references to the old custom-apps model"
fi

echo
echo "$((checks - failures))/$checks checks passed"
((failures == 0))
