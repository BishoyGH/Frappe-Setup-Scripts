#!/usr/bin/env bash
# Offline tests for the helper functions in lib/. No network, no root, no Frappe needed.
# Usage: tests/run-tests.sh

# shellcheck disable=SC2015,SC2012,SC2016,SC2116,SC2329,SC2030,SC2031  # test idioms: "cond && ok || bad"
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" NO_COLOR=1 FSS_LOG_DIR="$TMP/logs"
mkdir -p "$HOME"

# shellcheck source=lib/common.sh
. "$ROOT/lib/common.sh"
# shellcheck source=lib/apps.sh
. "$ROOT/lib/apps.sh"
# shellcheck source=lib/unattended.sh
. "$ROOT/lib/unattended.sh"
# shellcheck source=lib/ops.sh
. "$ROOT/lib/ops.sh"
# shellcheck source=lib/benchconfig.sh
. "$ROOT/lib/benchconfig.sh"
# shellcheck source=lib/sites.sh
. "$ROOT/lib/sites.sh"
# shellcheck source=lib/multibench.sh
. "$ROOT/lib/multibench.sh"
# shellcheck source=lib/bluegreen.sh
. "$ROOT/lib/bluegreen.sh"
# shellcheck source=lib/notebook.sh
. "$ROOT/lib/notebook.sh"

PASS=0 FAIL=0 CURRENT=''
t() { CURRENT=$1; }
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL [%s] %s\n' "$CURRENT" "$*" >&2; }
eq() { # eq <expected> <actual> [label]
	if [[ "$1" == "$2" ]]; then ok; else bad "${3:-}: expected '$1', got '$2'"; fi
}
fails() { # fails <command...>: the command must exit non-zero (run in a subshell; die exits)
	if ( "$@" ) >/dev/null 2>&1; then bad "expected failure: $*"; else ok; fi
}

# --------------------------------------------------------------------------
t "frappe_major_from_ref"
eq 15 "$(frappe_major_from_ref version-15)"
eq 15 "$(frappe_major_from_ref v15.50.0)"
eq develop "$(frappe_major_from_ref develop)"
eq develop "$(frappe_major_from_ref main)"
eq '' "$(frappe_major_from_ref my-feature)"

t "python/node for major"
eq 3.10 "$(python_for_major 14)"
eq 3.11 "$(python_for_major 15)"
eq 3.14 "$(python_for_major 16)"
eq 3.14 "$(python_for_major develop)"
eq 18 "$(node_for_major 15)"
eq 24 "$(node_for_major 16)"

t "resolve_app_deps"
eq "erpnext hrms" "$(resolve_app_deps hrms | tr '\n' ' ' | sed 's/ $//')"
eq "payments erpnext webshop" "$(resolve_app_deps webshop | tr '\n' ' ' | sed 's/ $//')"
eq "telephony helpdesk my_app" "$(resolve_app_deps my_app helpdesk | tr '\n' ' ' | sed 's/ $//')"
eq "" "$(resolve_app_deps)"

t "catalog"
eq https://github.com/frappe/health "$(app_repo healthcare)"
app_in_catalog erpnext && ok || bad "erpnext in catalog"
app_in_catalog nope && bad "nope in catalog" || ok

t "pick_app_branch"
remote_branches() { printf '%s\n' develop main version-14 version-15; }
eq version-15 "$(pick_app_branch x version-15)"
eq develop "$(pick_app_branch x develop)"
eq main "$(pick_app_branch x version-16)" "no version-16 -> main"
remote_branches() { printf '%s\n' version-13 version-14; }
eq version-14 "$(pick_app_branch x version-16)" "only old release branches -> newest"
remote_branches() { :; }
fails pick_app_branch x version-15
unset -f remote_branches
# shellcheck source=lib/apps.sh
_FSS_APPS_LOADED='' . "$ROOT/lib/apps.sh"

t "prompts with ASSUME_DEFAULTS"
ASSUME_DEFAULTS=1
ask v "Name" "frappe-bench" 2>/dev/null; eq frappe-bench "$v"
ask_optional v "Optional" "" 2>/dev/null; eq '' "$v"
ask_yes_no "Yes?" y 2>/dev/null && ok || bad "ask_yes_no default y"
ask_yes_no "No?" n 2>/dev/null && bad "ask_yes_no default n" || ok
choose v "Pick" 2 "a|first" "b|second" 2>/dev/null; eq b "$v"
choose_multi arr "Pick" "1 3" a b c 2>/dev/null; eq "a c" "${arr[*]}"
choose_multi arr "Pick" "a" a b c 2>/dev/null; eq "a b c" "${arr[*]}"
choose_multi arr "Pick" "" a b c 2>/dev/null; eq "" "${arr[*]}"
fails choose_multi arr "Pick" "9" a b
fails ask_secret v "Password" yes NOT_SET_VAR
SECRET_VAR=s3cret ask_secret v "Password" yes SECRET_VAR; eq s3cret "$v"
ASSUME_DEFAULTS=0

t "secret masking"
_FSS_SECRETS=()
mask_secret 'p@ss w0rd'
mask_secret ''
eq "new-site x --admin-password ****" "$(masked new-site x --admin-password 'p@ss w0rd')"
eq "\$ echo --db-root-password ****" "$(run echo --db-root-password 'p@ss w0rd' 2>&1 >/dev/null)"

t "password_problem"
password_problem "abcd" 4 >/dev/null && ok || bad "4 chars, min 4"
eq "Use at least 8 characters." "$(password_problem short 8)"
fails password_problem " leading-space" 1
fails password_problem "trailing-space " 1
fails password_problem $'tab\there' 1
password_problem "p@ss w0rd with spaces" 8 >/dev/null && ok || bad "inner spaces allowed"

t "password_weakness"
for w in password Password123! admin admin2024 frappe aaaaaaaaaaaa 12345678 987654 abcdefgh qwertyuiop changeme; do
	password_weakness "$w" >/dev/null && bad "'$w' should be weak" || ok
done
eq "it is shorter than 12 characters" "$(password_weakness 'Xk9#pQ2m')"
eq "it contains 'frappeuser'" "$(password_weakness 'myfrappeuser-Pw1!' frappeuser)"
eq "it contains 'erp'" "$(password_weakness 'Erp-Server-2024!' erp.example.com erp)"
password_weakness 'Tr0ub4dor&3x!' >/dev/null && ok || bad "strong mixed password"
password_weakness 'correct horse battery staple' >/dev/null && ok || bad "long passphrase"
password_weakness 'alllowercaseletters' >/dev/null && ok || bad "16+ chars needs fewer kinds"
fails password_weakness 'lowercaseonly'
password_weakness "$(gen_password 20)" >/dev/null && ok || bad "generated passwords are strong"

# Plain prompts read stdin in these tests instead of the terminal.
np() { # np <input lines> <ask_new_password args...>: prints the chosen password, then the generated list
	local input=$1; shift
	(
		_tty_read() { local __v=$1; shift; IFS= read -r "$@" "${__v?}"; }
		FSS_UI=plain _FSS_TUI_CHECKED=0 ASSUME_DEFAULTS=0
		ask_new_password out "$@" 2>/dev/null || exit 1
		printf '%s\n' "$out" "${#FSS_GENERATED_SECRETS[@]}"
	) <<<"$input"
}

t "ask_new_password: typed by the user"
eq $'Tr0ub4dor&3x!\n0' "$(np $'Tr0ub4dor&3x!\nTr0ub4dor&3x!' "DB" "" 8)" "typed twice"
eq $'Tr0ub4dor&3x!\n0' "$(np $'Tr0ub4dor&3x!\nmismatch\nTr0ub4dor&3x!\nTr0ub4dor&3x!' "DB" "" 8)" "mismatch asks again"
eq $'Tr0ub4dor&3x!\n0' "$(np $'short\nTr0ub4dor&3x!\nTr0ub4dor&3x!' "DB" "" 8)" "too short asks again"
eq $'Tr0ub4dor&3x!\n0' "$(np $'password1\nn\nTr0ub4dor&3x!\nTr0ub4dor&3x!' "DB" "" 8)" "weak, declined"
eq $'password1\n0' "$(np $'password1\ny\npassword1' "DB" "" 8)" "weak, accepted"
eq $'Tr0ub4dor&3x!\n0' "$(np $'site1-Secret-99\nn\nTr0ub4dor&3x!\nTr0ub4dor&3x!' "Admin" "" 4 site1.localhost site1)" "contains site name"

t "ask_new_password: generated"
out=$(np '' "DB" "" 8)
[[ "$(sed -n 1p <<<"$out")" =~ ^[A-Za-z0-9]{20}$ ]] && ok || bad "generated: $out"
eq 1 "$(sed -n 2p <<<"$out")" "remembered for the summary"
(
	_tty_read() { local __v=$1; shift; IFS= read -r "$@" "${__v?}"; }
	FSS_UI=plain _FSS_TUI_CHECKED=0 ASSUME_DEFAULTS=0 FSS_CRED_FILE="$TMP/creds/b1.txt" F0=$FAIL
	ask_new_password pw "MariaDB root password" "" 8 2>/dev/null <<<''
	eq 600 "$(stat -c %a "$FSS_CRED_FILE")" "saved right away, private"
	eq "MariaDB root password: $pw" "$(grep -v '^#' "$FSS_CRED_FILE")"
	((FAIL == F0))
) || bad "checks above"

t "ask_new_password: resumed run reuses generated passwords"
(
	FSS_GENERATED_SECRETS=() _FSS_SECRETS=() FSS_CRED_FILE="$TMP/creds/b1.txt" F0=$FAIL
	load_generated_secrets "$FSS_CRED_FILE"
	eq 1 "${#FSS_GENERATED_SECRETS[@]}"
	load_generated_secrets "$FSS_CRED_FILE"
	eq 1 "${#FSS_GENERATED_SECRETS[@]}" "loading twice adds nothing"
	saved=$(generated_secret "MariaDB root password")
	ask_new_password pw "MariaDB root password" "" 8 2>/dev/null </dev/null
	eq "$saved" "$pw" "no prompt, same password"
	eq "x ****" "$(masked x "$saved")" "loaded passwords are masked"
	((FAIL == F0))
) || bad "checks above"
load_generated_secrets "$TMP/does-not-exist" && ok || bad "missing file is fine"

t "ask_new_password: unattended"
(
	_FSS_SECRETS=() ASSUME_DEFAULTS=1 F0=$FAIL
	MY_PW='hunter22' ask_new_password v "DB" MY_PW 8 2>"$TMP/np.err"; eq hunter22 "$v" "env value used even if weak"
	grep -q 'MY_PW is weak' "$TMP/np.err" && ok || bad "warns about the weak env password"
	grep -q 'hunter22' "$TMP/np.err" && bad "warning must not show the password" || ok
	eq "x ****" "$(masked x hunter22)" "env password masked"
	fails ask_new_password v "DB" UNSET_PW 8
	((FAIL == F0))
) || bad "checks above"

t "answers file"
cat >"$TMP/a.conf" <<'EOF'
# comment
MODE=production
  export SITE_NAME = "erp.example.com"
APPS='erpnext, hrms'
DB_ROOT_PASSWORD=dbpw
FRAPPE_BRANCH=version-15
EOF
ANSWER=() DB_ROOT_PASSWORD=''
set_answer FRAPPE_BRANCH develop # a flag wins over the file
load_answers_file "$TMP/a.conf" MODE SITE_NAME APPS FRAPPE_BRANCH 2>/dev/null
eq production "${ANSWER[MODE]}"
eq erp.example.com "${ANSWER[SITE_NAME]}"
eq "erpnext, hrms" "${ANSWER[APPS]}"
eq develop "${ANSWER[FRAPPE_BRANCH]}" "flag wins"
eq dbpw "$DB_ROOT_PASSWORD" "secret goes to its variable"
eq "" "${ANSWER[DB_ROOT_PASSWORD]:-}" "secret not kept as an answer"
eq "erpnext hrms" "$(split_list "${ANSWER[APPS]}" | tr '\n' ' ' | sed 's/ $//')"
printf 'BOGUS=1\n' >"$TMP/b.conf"
fails load_answers_file "$TMP/b.conf" MODE
printf 'not a setting\n' >"$TMP/c.conf"
fails load_answers_file "$TMP/c.conf" MODE
fails load_answers_file "$TMP/missing.conf" MODE
printf 'MODE=development\r\nSITE_NAME=\r\n' >"$TMP/d.conf"
ANSWER=()
load_answers_file "$TMP/d.conf" MODE SITE_NAME
eq development "${ANSWER[MODE]}" "CRLF line endings"
has_answer SITE_NAME && ok || bad "empty value is still an answer"

t "preset helpers"
ANSWER=([MODE]=production [CREATE_SITE]=no [DNS]=yes [BAD]=maybe)
preset MODE "Mode" 2>/dev/null && eq production "$MODE" || bad "preset MODE"
preset NOPE "Nope" 2>/dev/null && bad "preset of missing key" || ok
preset_bool CREATE_SITE "Site?" 2>/dev/null; eq 1 "$?"
preset_bool DNS "DNS?" 2>/dev/null; eq 0 "$?"
preset_bool MISSING "x" 2>/dev/null; eq 2 "$?"
fails preset_bool BAD "x"
ASSUME_DEFAULTS=1
ask_bool_preset MISSING "Default yes" y 2>/dev/null; eq 0 "$?"
ask_bool_preset CREATE_SITE "Preset no" y 2>/dev/null; eq 1 "$?"
ASSUME_DEFAULTS=0
MODE=production; expect_one_of MODE development production && ok || bad "expect_one_of"
MODE=prod; fails expect_one_of MODE development production

t "resumable steps"
state_use install-test
count=0
work() { count=$((count + 1)); }
step one "first" work 2>/dev/null
step one "first" work 2>/dev/null
eq 1 "$count" "a finished step is skipped"
step_is_done two && bad "two not done yet" || ok
state_set appname-x real_x
state_set appname-x real_y
eq real_y "$(state_get appname-x)" "state_set overwrites"
eq one "$(last_done_step "$FSS_STATE_FILE")"
(FSS_FAIL_AFTER_STEP=two; mark_step_done two) 2>/dev/null && bad "fail hook" || ok
step_is_done two && ok || bad "step recorded before the fail hook stops"
save_answers "$TMP/saved.conf" "MODE=development" "APPS=erpnext,hrms" "CUSTOM_APPS="
eq 600 "$(stat -c %a "$TMP/saved.conf")" "answers file is private"
ANSWER=()
load_answers_file "$TMP/saved.conf" MODE APPS CUSTOM_APPS
eq "development|erpnext,hrms|" "${ANSWER[MODE]}|${ANSWER[APPS]}|${ANSWER[CUSTOM_APPS]}" "round trip"

t "log file"
out=$(
	bash -c '
		. "$1/lib/common.sh"
		setup_logging unit
		mask_secret hunter2
		run true --password hunter2
		printf "\e[31mred\e[0m\n"
		for i in $(seq 1 500); do echo "line $i"; done
		echo "LAST LINE"
	' _ "$ROOT" 2>&1
)
log=$(ls -t "$FSS_LOG_DIR"/unit-*.log | head -1)
grep -q 'LAST LINE' "$log" && ok || bad "last line reached the log"
grep -q 'hunter2' "$log" && bad "secret leaked to the log" || ok
grep -q $'\e' "$log" && bad "colour codes in the log" || ok
grep -qx 'red' "$log" && ok || bad "colour stripped text present"
eq 600 "$(stat -c %a "$log")" "log is private"
[[ "$out" == *"LAST LINE"* ]] && ok || bad "terminal output kept"
for i in $(seq 1 25); do touch -d "-$i minutes" "$FSS_LOG_DIR/unit-2000010${i}-000000-1.log"; done
bash -c '. "$1/lib/common.sh"; setup_logging unit' _ "$ROOT" >/dev/null 2>&1
eq 20 "$(find "$FSS_LOG_DIR" -name 'unit-*.log' | wc -l | tr -d ' ')" "keeps the newest 20 logs"

t "log writer does not hang on a leftover background process"
start=$(date +%s)
timeout 30 bash -c '
	. "$1/lib/common.sh"
	setup_logging hang
	sleep 60 &   # like a daemon that inherited stdout
	echo "BEFORE EXIT"
' _ "$ROOT" >/dev/null 2>&1
eq 0 "$?" "script exits (not killed by timeout)"
(( $(date +%s) - start < 20 )) && ok || bad "took $(( $(date +%s) - start ))s"
grep -q 'BEFORE EXIT' "$(ls -t "$FSS_LOG_DIR"/hang-*.log | head -1)" && ok || bad "output before exit is in the log"
pkill -f 'sleep 60' 2>/dev/null || true

t "install.sh argument handling"
fails bash "$ROOT/install.sh" --bogus
fails bash "$ROOT/install.sh" --mode
fails bash "$ROOT/install.sh" --config "$TMP/missing.conf"
bash "$ROOT/install.sh" --help | grep -q -- '--non-interactive' && ok || bad "--help lists options"

# --------------------------------------------------------------------------
t "backup sets and retention"
BK="$TMP/backups"; mkdir -p "$BK"
for d in 1 3 10 20 30 40; do
	ts=$(date -d "-$d days" +%Y%m%d_%H%M%S)
	for p in database.sql.gz files.tgz private-files.tgz site_config_backup.json; do touch "$BK/$ts-s1_test-$p"; done
done
touch "$BK/unrelated.txt"
eq 6 "$(backup_sets "$BK" | wc -l | tr -d ' ')" "six sets"
newest=$(backup_sets "$BK" | head -1)
eq "$(date -d '-1 days' +%Y%m%d)" "${newest:0:8}" "newest first"
eq "$BK/$newest-files.tgz" "$(backup_set_part "$BK" "$newest" files)" "set part"
backup_set_part "$BK" "$newest" nope >/dev/null && bad "missing part found" || ok
prune_backup_sets "$BK" 14 2 2>/dev/null
eq 3 "$(backup_sets "$BK" | wc -l | tr -d ' ')" "keeps sets newer than 14 days"
prune_backup_sets "$BK" 0 2 2>/dev/null
eq 2 "$(backup_sets "$BK" | wc -l | tr -d ' ')" "always keeps the newest 2"
[[ -f "$BK/unrelated.txt" ]] && ok || bad "other files are left alone"
eq 0 "$(newest_backup_age_hours "$BK" | tr -d ' ')" "age of the newest backup (mtime)"
eq '' "$(newest_backup_age_hours "$TMP/none")" "no backup dir"

t "offsite paths"
eq "r:site1" "$(offsite_join "r:" site1)"
eq "r:bucket/p/site1" "$(offsite_join "r:bucket/p/" site1)"
eq "r:/srv/b/site1" "$(offsite_join "r:/srv/b" site1)"

t "ops settings"
B="$TMP/bench"; mkdir -p "$B"
( ops_load_conf "$B"; eq 14 "$BACKUP_KEEP_DAYS"; eq "$HOME/frappe-backups/bench" "$BACKUP_DIR"
  OFFSITE_REMOTE='fo-x:my bucket/a b'; NOTIFY_WEBHOOK='https://h/x?a=1&b=$2'; ops_save_conf "$B" 2>/dev/null )
eq 600 "$(stat -c %a "$B/.frappe-ops.conf")" "conf is private"
( ops_load_conf "$B"; eq 'fo-x:my bucket/a b' "$OFFSITE_REMOTE"; eq 'https://h/x?a=1&b=$2' "$NOTIFY_WEBHOOK" )
( export BACKUP_KEEP_DAYS=30; ops_load_conf "$B"; eq 30 "$BACKUP_KEEP_DAYS" "environment wins over the file" )

t "site database settings"
mkdir -p "$B/sites/s1"
printf '{"db_host": "db.internal"}' >"$B/sites/common_site_config.json"
printf '{"db_name": "_abc", "db_password": "p\x27w \\"x"}' >"$B/sites/s1/site_config.json"
( site_db_info "$B" s1 && ok || bad "site_db_info"
  eq _abc "$SDB_NAME"; eq _abc "$SDB_USER" "user defaults to db name"; eq "p'w \"x" "$SDB_PASS"
  eq db.internal "$SDB_HOST" "common config"; eq 3306 "$SDB_PORT"; eq mariadb "$SDB_TYPE" )

t "mariadb tuning sizes"
( awk() { command awk "$@"; }
  read -r pool log < <(mariadb_tuning_values 2>/dev/null || true)
  [[ "$pool" =~ ^[0-9]+$ ]] && ((pool >= 256 && pool % 128 == 0)) && ok || bad "pool $pool"
  [[ "$log" =~ ^[0-9]+$ ]] && ((log >= 64 && log <= 2048)) && ok || bad "log $log" ) 2>/dev/null || true

t "cron entries"
if command -v crontab >/dev/null 2>&1; then
	crontab() { if [[ "${1:-}" == -l ]]; then cat "$TMP/crontab" 2>/dev/null; else cat >"$TMP/crontab.new" && mv "$TMP/crontab.new" "$TMP/crontab"; fi; }
	echo '0 1 * * * other job' >"$TMP/crontab"
	cron_set "backup:/b 1" "1 2 * * *" "echo a"
	cron_set "backup:/b 1" "3 4 * * *" "echo b"
	cron_set "status:/b 1" "*/10 * * * *" "echo s"
	eq 3 "$(wc -l <"$TMP/crontab" | tr -d ' ')" "replaced, not duplicated"
	eq "3 4 * * * echo b # frappe-ops:backup:/b 1" "$(cron_get "backup:/b 1")"
	cron_remove "backup:/b 1"; cron_remove "status:/b 1"
	eq "0 1 * * * other job" "$(cat "$TMP/crontab")" "other jobs kept"
	unset -f crontab
fi

t "ops.sh argument handling"
fails bash "$ROOT/ops.sh" bogus
bash "$ROOT/ops.sh" --help | grep -q 'rollback' && ok || bad "--help lists commands"

t "bench_node_major"
mkdir -p "$TMP/nb"
node() { echo v18.20.4; }
eq 18 "$(bench_node_major "$TMP/nb")" "no .nvmrc: node on PATH"
echo ' 24 ' >"$TMP/nb/.nvmrc"
eq 24 "$(bench_node_major "$TMP/nb")" ".nvmrc wins"
echo 'v20.1.0' >"$TMP/nb/.nvmrc"
eq 20 "$(bench_node_major "$TMP/nb")" "full version in .nvmrc"
unset -f node

t "strip_sql_definers"
eq '/*!50003 CREATE*/ /*!50003 TRIGGER t BEFORE INSERT ON `x` FOR EACH ROW' \
	"$(echo '/*!50003 CREATE*/ /*!50017 DEFINER=`root`@`localhost`*/ /*!50003 TRIGGER t BEFORE INSERT ON `x` FOR EACH ROW' | strip_sql_definers)" "trigger"
eq '/*!50013 SQL SECURITY DEFINER */' "$(echo '/*!50013 DEFINER=`root`@`%` SQL SECURITY DEFINER */' | strip_sql_definers)" "view"
eq "INSERT INTO \`t\` VALUES ('DEFINER=\`a\`@\`b\`');" "$(echo "INSERT INTO \`t\` VALUES ('DEFINER=\`a\`@\`b\`');" | strip_sql_definers)" "data untouched"

t "update-bench.sh argument handling"
fails bash "$ROOT/update-bench.sh" --to
fails bash "$ROOT/update-bench.sh" --action update --to version-16
[[ "$(bash "$ROOT/update-bench.sh" --help)" == *"--to BRANCH"* ]] && ok || bad "--help mentions --to"

t "backup verification: file checks"
VB="$TMP/verify"; mkdir -p "$VB"
mkdump() { # mkdump <file.sql.gz> <tables>: a plausible Frappe dump of about <tables> tables
	local i
	{ for ((i = 0; i < $2; i++)); do
		printf 'CREATE TABLE `tab%s` (`name` varchar(140));\nINSERT INTO `tab%s` VALUES ' "Doc$i" "Doc$i"
		head -c 3000 /dev/urandom | base64 -w0; echo ';'
	done; echo 'CREATE TABLE `tabDocType` (`name` varchar(140));'; } | gzip >"$1"
}
old=$(date -d '-1 days' +%Y%m%d_%H%M%S); new=$(date +%Y%m%d_%H%M%S)
mkdump "$VB/$old-s1-database.sql.gz" 40
mkdump "$VB/$new-s1-database.sql.gz" 40
tar -czf "$VB/$new-s1-files.tgz" -C "$TMP" verify 2>/dev/null
echo '{"db_name": "_x"}' >"$VB/$new-s1-site_config_backup.json"
verify_backup_set "$VB" "$new-s1" >/dev/null && ok || bad "a good set passes: $(verify_backup_set "$VB" "$new-s1")"
backup_file_problem "$VB/$new-s1-files.tgz" && ok || bad "valid tgz"
cp "$VB/$new-s1-files.tgz" "$TMP/broken.tgz"; truncate -s 100 "$TMP/broken.tgz"
eq "broken.tgz is not a valid gzip file (truncated or corrupt)" "$(backup_file_problem "$TMP/broken.tgz")"
: >"$TMP/empty.sql.gz"; eq "empty.sql.gz is empty" "$(backup_file_problem "$TMP/empty.sql.gz")"
echo '{' >"$TMP/bad.json"; backup_file_problem "$TMP/bad.json" >/dev/null && bad "invalid JSON passes" || ok
# Truncated database dump
cp "$VB/$new-s1-database.sql.gz" "$TMP/keep.gz"
truncate -s 2000 "$VB/$new-s1-database.sql.gz"
out=$(verify_backup_set "$VB" "$new-s1"); rc=$?
[[ $rc -ne 0 && "$out" == *"not a valid gzip"* ]] && ok || bad "truncated dump: $out"
# Shrunk to a fraction of the previous dump
mkdump "$VB/$new-s1-database.sql.gz" 5
out=$(verify_backup_set "$VB" "$new-s1"); rc=$?
[[ $rc -ne 0 && "$out" == *"shrank from"* ]] && ok || bad "shrunk dump: $out"
( VERIFY_SHRINK_PCT=5 VERIFY_MIN_DB_KB=1; verify_backup_set "$VB" "$new-s1" >/dev/null ) && ok || bad "VERIFY_SHRINK_PCT relaxes the check"
# Tiny and not a Frappe dump
echo 'SELECT 1;' | gzip >"$VB/$new-s1-database.sql.gz"
out=$(verify_backup_set "$VB" "$new-s1")
[[ "$out" == *"only 1 KB"* && "$out" == *"has no tables"* ]] && ok || bad "tiny dump: $out"
mv "$TMP/keep.gz" "$VB/$new-s1-database.sql.gz"
rm "$VB/$new-s1-database.sql.gz"
out=$(verify_backup_set "$VB" "$new-s1"); eq "$new-s1 has no database dump" "$out" "set without a dump"

t "backup verification: restore test"
( mkdir -p "$TMP/rt/sites"
  bench_sites() { printf '%s\n' site1 fss-verify-20250101000000-1.localhost; }
  eq fss-verify-20250101000000-1.localhost "$(restore_test_leftovers "$TMP/rt")" "finds leftover throwaway sites"
  restore_test_drop "$TMP/rt" site1 pw && bad "refuses to drop a real site" || ok
  df() { printf 'Filesystem 1K-blocks Used Available Use%% Mounted\n/dev/x 100 50 50 50%% /\n'; }
  out=$(restore_test "$TMP/rt" site1 "$VB" "$old-s1" pw 2>/dev/null); rc=$?
  [[ $rc -ne 0 && "$out" == *"not enough free disk"* ]] && ok || bad "checks free disk first: $out" )

( RB="$TMP/rtb"; mkdir -p "$RB/sites"; L="$TMP/rt.log"; : >"$L"
  bench() {
	echo "$*" >>"$L"
	case "$1 ${3:-}" in
		"new-site "*) mkdir -p "sites/$2"; echo '{}' >"sites/$2/site_config.json" ;;
		"drop-site "*) rm -rf "sites/$2" ;;
	esac
	[[ "$*" == *" restore "* && -n "${RT_FAIL:-}" ]] && return 1
	return 0
  }
  site_db_info() { SDB_NAME=_db SDB_TYPE=mariadb SDB_HOST=127.0.0.1 SDB_PORT=3306; }
  _table_count() { echo "${RT_TABLES:-100}"; }
  _site_sql() { echo 250; }
  restore_test "$RB" site1 "$VB" "$old-s1" rootpw >"$TMP/rt.out" 2>/dev/null && ok || bad "restore test passes: $(cat "$TMP/rt.out")"
  eq '' "$(restore_test_leftovers "$RB")" "throwaway site dropped"
  grep -n 'pause_scheduler\|mute_emails\| restore ' "$L" | awk -F: '{print $1}' | paste -sd' ' | grep -qE '^[0-9]+ [0-9]+ [0-9]+$' && ok || bad "log: $(cat "$L")"
  [[ $(grep -n 'mute_emails' "$L" | cut -d: -f1) -lt $(grep -n ' restore ' "$L" | cut -d: -f1) ]] && ok || bad "emails muted before the restore"
  grep -q "restore $VB/$old-s1-database.sql.gz --db-root-password rootpw --force" "$L" && ok || bad "restore command: $(cat "$L")"
  RT_FAIL=1 restore_test "$RB" site1 "$VB" "$old-s1" rootpw >"$TMP/rt.out" 2>/dev/null && bad "a failed restore passes" || ok
  grep -q 'bench restore of .* failed' "$TMP/rt.out" && ok || bad "failure reason: $(cat "$TMP/rt.out")"
  eq '' "$(restore_test_leftovers "$RB")" "dropped after a failed restore too"
  # Live site has far more tables than the restored copy (mocked: live 100 -> restored 50)
  _table_count() { if [[ -n "$_RT_SITE" && -d "$RB/sites/$_RT_SITE" ]]; then echo 50; else echo 100; fi; }
  restore_test "$RB" site1 "$VB" "$old-s1" rootpw >"$TMP/rt.out" 2>/dev/null && bad "missing tables pass" || ok
  grep -q 'has 50 tables, the live site 100' "$TMP/rt.out" && ok || bad "table count: $(cat "$TMP/rt.out")" )

t "MariaDB root password for the scheduled check"
mkdir -p "$HOME/.frappe-credentials"
printf '# x\nMariaDB root password: s3cr et\nAdministrator password: a\n' >"$HOME/.frappe-credentials/b1.txt"
eq 's3cr et' "$( DB_ROOT_PASSWORD='' ops_db_root_password "$TMP/b1")" "from the installer's credentials file"
eq envpw "$( DB_ROOT_PASSWORD=envpw ops_db_root_password "$TMP/b1")" "environment wins"
ops_save_db_root_password "$TMP/b1" 'n3w' 2>/dev/null
eq 600 "$(stat -c %a "$HOME/.frappe-credentials/b1-ops.txt")" "saved password is private"
eq n3w "$( DB_ROOT_PASSWORD='' ops_db_root_password "$TMP/b1")" "the saved one comes first"
( DB_ROOT_PASSWORD=''; ops_db_root_password "$TMP/none" >/dev/null ) && bad "no password anywhere" || ok

t "weekly schedules"
eq "30 4 * * 0" "$(weekly_cron sun 04:30)"
eq "5 23 * * 6" "$(weekly_cron Saturday 23:05)"
eq "0 7 * * *" "$(weekly_cron daily 7:00)"
eq "0 3 * * 2" "$(when_cron 'tue 03:00' sun)"
eq "15 6 * * 0" "$(when_cron '06:15' sun)" "time only uses the default day"
eq "15 6 * * *" "$(when_cron '06:15')" "default day is daily"
weekly_cron sun 24:00 >/dev/null && bad "24:00 accepted" || ok
weekly_cron someday 03:00 >/dev/null && bad "unknown day accepted" || ok
eq "sun 04:30" "$(cron_day_time '30 4 * * 0 cd /x && ops.sh verify # frappe-ops:verify:/b')"
eq "daily 07:05" "$(cron_day_time '5 7 * * * cmd')"

t "notify once per change"
( NOTIFY_WEBHOOK=x; sent=0
  ops_notify() { sent=$((sent + 1)); }
  notify_once "$TMP/n.state" "a@1" info "m"; notify_once "$TMP/n.state" "a@1" info "m"
  eq 1 "$sent" "same key alerts once"
  notify_once "$TMP/n.state" "a@2" info "m"; eq 2 "$sent" "new key alerts again" )

t "upstream commits"
UP="$TMP/upstream-app"; git init -q -b version-15 "$UP"
gc() { git -C "$1" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "$2"; }
gc "$UP" one
UB="$TMP/ubench"; mkdir -p "$UB/apps" "$UB/sites"; printf 'frappe\nmyapp\ngone\n' >"$UB/sites/apps.txt"
git clone -q "$UP" "$UB/apps/frappe" && git -C "$UB/apps/frappe" remote rename origin upstream
git clone -q "$UP" "$UB/apps/myapp"
git init -q -b main "$UB/apps/gone" && gc "$UB/apps/gone" init && git -C "$UB/apps/gone" remote add upstream "$TMP/does-not-exist"
eq '' "$(app_new_commits "$UB" frappe)" "up to date"
gc "$UP" two; gc "$UP" three
read -r a br n _ <<<"$(app_new_commits "$UB" frappe)"
eq "frappe version-15 2" "$a $br $n" "two new commits, remote 'upstream'"
read -r a br n _ <<<"$(app_new_commits "$UB" myapp)"
eq "myapp 2" "$a $n" "tracking remote 'origin'"
gc "$UB/apps/myapp" local-only
git -C "$UB/apps/myapp" merge -q --ff-only FETCH_HEAD 2>/dev/null || git -C "$UB/apps/myapp" -c user.email=t@t -c user.name=t merge -q FETCH_HEAD -m m
eq '' "$(app_new_commits "$UB" myapp)" "local commits ahead of upstream are not updates"
app_new_commits "$UB" gone >/dev/null; eq 2 "$?" "unreachable remote"
eq "frappe gone" "$(bench_new_commits "$UB" | awk '{print $1}' | paste -sd' ')" "bench-wide list"
eq "?" "$(bench_new_commits "$UB" | awk '$1 == "gone" {print $3}')" "unreachable app is marked"

t "WSL drive mounts"
cat >"$TMP/mounts" <<'MOUNTS'
none /mnt/wsl tmpfs rw,relatime 0 0
C:\134 /mnt/c 9p rw,noatime,dirsync,aname=drvfs;path=C:\;uid=1000;gid=1000;symlinkroot=/mnt/ 0 0
drvfs /mnt/d 9p rw,noatime,aname=drvfs;path=D:\;uid=1000 0 0
/dev/sdc / ext4 rw,relatime 0 0
MOUNTS
eq "c /mnt/c|d /mnt/d" "$(wsl_drive_mounts "$TMP/mounts" | paste -sd'|')"

t "WSL virtual disk location"
lxss=$'HKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\CurrentVersion\\Lxss\r\n    DefaultDistribution    REG_SZ    {a}\r\n\r\n'
lxss+=$'HKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\CurrentVersion\\Lxss\\{a}\r\n    BasePath    REG_SZ    C:\\Users\\Me\\AppData\\Local\\Packages\\Ubuntu\\LocalState\r\n    DistributionName    REG_SZ    Ubuntu\r\n\r\n'
lxss+=$'HKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\CurrentVersion\\Lxss\\{b}\r\n    DistributionName    REG_SZ    Debian Test\r\n    BasePath    REG_SZ    \\\\?\\E:\\WSL\\Debian\r\n'
eq 'C:\Users\Me\AppData\Local\Packages\Ubuntu\LocalState' "$(wsl_lxss_base_path Ubuntu <<<"$lxss")"
eq '\\?\E:\WSL\Debian' "$(wsl_lxss_base_path 'Debian Test' <<<"$lxss")" "last key, name with a space"
eq '' "$(wsl_lxss_base_path Arch <<<"$lxss")" "unknown distro"

t "WSL PATH and .wslconfig"
( IS_WSL=1 PATH="/usr/bin:/mnt/c/Windows/system32:/home/u/.local/bin:/mnt/c/Program Files/nodejs:/mnt/data/bin:/bin"
  wsl_strip_windows_path; eq "/usr/bin:/home/u/.local/bin:/mnt/data/bin:/bin" "$PATH" )
( IS_WSL=0 PATH="/usr/bin:/mnt/c/x"; wsl_strip_windows_path; eq "/usr/bin:/mnt/c/x" "$PATH" "not WSL: unchanged" )
( res_meminfo_mb() { echo 16000; }; wslconfig_recommended | grep -qx 'memory=6GB' && ok || bad "memory capped at 6 GB" )
( res_meminfo_mb() { echo 3900; }; wslconfig_recommended | grep -qx 'memory=4GB' && ok || bad "memory at least 4 GB" )
printf '[wsl2]\n# memory=2GB\nswap=0\n' >"$TMP/wslconfig"
wslconfig_has "$TMP/wslconfig" memory && bad "commented key counts" || ok
printf '[wsl2]\r\nMemory = 4GB\r\n' >"$TMP/wslconfig"
wslconfig_has "$TMP/wslconfig" memory && ok || bad "key with spaces and CRLF"

t "resource helpers"
[[ "$(res_free_mb "$TMP/does/not/exist")" =~ ^[0-9]+$ ]] && ok || bad "free space of a missing path"
[[ "$(res_meminfo_mb MemTotal)" =~ ^[1-9][0-9]*$ ]] && ok || bad "MemTotal"
eq 0 "$(res_meminfo_mb NoSuchKey)"
( IS_WSL=0; res_disk_problem "$TMP" 1 >/dev/null && bad "plenty of space" || ok
  msg=$(res_disk_problem "$TMP" 999999999) && [[ "$msg" == "only "* ]] && ok || bad "low space: $msg" )
sleep 30 & sl=$!
( sleep 31 ) & sub=$!
desc=" $(res_descendants $$ "$sub" | tr '\n' ' ') "
[[ "$desc" == *" $sl "* ]] && ok || bad "child listed"
[[ "$desc" != *" $sub "* ]] && ok || bad "excluded child skipped"
pkill -P "$sub" 2>/dev/null; kill "$sl" "$sub" 2>/dev/null; wait 2>/dev/null

t "resource guard stops a run"
guarded() { # guarded <name> <guard env...> -- <command...>: a small script that runs <command> under the guard
	local name=$1; shift
	local -a env=()
	while [[ "$1" != -- ]]; do env+=("$1"); shift; done; shift
	{
		printf '. %q\nstrict_mode\nsetup_logging %q\nIS_WSL=0\n' "$ROOT/lib/common.sh" "$name"
		printf '%s ' FSS_GUARD_INTERVAL=1 "${env[@]}"; printf 'resource_guard_start %q\n' "$TMP"
		printf '%s\necho "after"\n' "$*"
	} >"$TMP/$name.sh"
	bash "$TMP/$name.sh" 2>&1
}
start=$(date +%s)
out=$(guarded g1 FSS_MIN_FREE_MB=999999999 -- run sleep 60); rc=$?
eq 143 "$rc" "exit status"
(( $(date +%s) - start < 20 )) && ok || bad "stopped quickly"
[[ "$out" == *"Safety stop. Disk almost full"* && "$out" == *"Stopped by the safety check"* ]] && ok || bad "explains the stop: $out"
[[ "$out" != *after* ]] && ok || bad "script did not continue"
grep -q '^# resources' "$FSS_LOG_DIR"/g1-*.log && ok || bad "resource snapshot in the log"
out=$(guarded g2 FSS_LOG_MAX_MB=1 -- run yes | tail -c 2000)
[[ "$out" == *"The log grew past 1 MB"* ]] && ok || bad "endless output stopped"
out=$(guarded g3 FSS_MIN_FREE_MB=999999999 -- 'while :; do :; done')
[[ "$out" == *"Stopped by the safety check"* ]] && ok || bad "busy script stopped"
out=$(guarded g4 -- echo fine); rc=$?
eq 0 "$rc" "a normal run is not affected"
[[ "$out" == *fine*after* && "$out" != *Safety* ]] && ok || bad "normal output: $out"

t "git_url_key"
eq github.com/frappe/hrms "$(git_url_key https://github.com/frappe/hrms)"
eq github.com/frappe/hrms "$(git_url_key https://github.com/Frappe/hrms.git/)"
eq github.com/frappe/hrms "$(git_url_key git@github.com:frappe/hrms.git)"
eq github.com/frappe/hrms "$(git_url_key ssh://git@github.com/frappe/hrms)"
eq github.com/me/app "$(git_url_key https://user:token@github.com/me/app)"

t "bench_app_for_url"
FB="$TMP/urlbench"; mkdir -p "$FB/apps"
git init -q "$FB/apps/healthcare" && git -C "$FB/apps/healthcare" remote add upstream https://github.com/frappe/health
mkdir -p "$FB/apps/plain"
eq healthcare "$(bench_app_for_url "$FB" git@github.com:frappe/health.git)" "name differs from the repository"
bench_app_for_url "$FB" https://github.com/frappe/hrms >/dev/null && bad "unknown URL matched" || ok
bench_has_app "$FB" plain && ok || bad "bench_has_app"
bench_has_app "$FB" nope && bad "bench_has_app nope" || ok

t "manage-sites.sh install-app argument handling"
fails bash "$ROOT/manage-sites.sh" install-app --bogus
fails bash "$ROOT/manage-sites.sh" install-app --site
fails bash "$ROOT/manage-sites.sh" install-app --app-url not-a-url
fails bash "$ROOT/manage-sites.sh" --bogus
out=$(bash "$ROOT/manage-sites.sh" install-app --help); [[ "$out" == *--app-url* ]] && ok || bad "install-app --help lists options"
out=$(bash "$ROOT/manage-sites.sh" --help); [[ "$out" == *install-app* ]] && ok || bad "--help mentions install-app"
out=$(ASSUME_DEFAULTS=1 bash "$ROOT/manage-sites.sh" install-app --yes 2>&1) && bad "--yes without an app" || ok
[[ "$out" == *"--app NAME or --app-url URL"* ]] && ok || bad "asks for an app: $out"

# End-to-end against a fake bench: a stub `bench` records its calls and acts like get-app,
# install-app and list-apps would. The scripts refuse to run as root, so this needs a normal user.
t "manage-sites.sh install-app on a fake bench"
if [[ "$(id -u)" -eq 0 ]]; then
	echo "SKIP [$CURRENT] run as a normal user to test this (the scripts refuse root)" >&2
else
	mkdir -p "$TMP/bin"
	cat >"$TMP/bin/bench" <<'STUB'
#!/usr/bin/env bash
echo "bench $*" >>"$STUB_LOG"
site=''
if [[ "$1" == --site ]]; then site=$2; shift 2; fi
case "$1" in
	get-app)
		url=${*: -1}; name=$(basename "${url%.git}")
		[[ "$name" == health ]] && name=healthcare
		git init -q "apps/$name" && git -C "apps/$name" remote add upstream "$url"
		echo "$name" >>sites/apps.txt ;;
	list-apps) echo "frappe 16.0.0 version-16"; cat "sites/$site/installed" 2>/dev/null | sed 's/$/ 1.0.0 main/' ;;
	install-app) shift; [[ -n "${STUB_FAIL_INSTALL:-}" ]] && exit 1; printf '%s\n' "$@" >>"sites/$site/installed" ;;
	new-site) mkdir -p "sites/$2" && echo '{"encryption_key": "fresh"}' >"sites/$2/site_config.json" ;;
	backup)
		shift; dir="sites/$site/private/backups" files=0
		while (($#)); do case "$1" in --backup-path) dir=$2; shift ;; --with-files) files=1 ;; esac; shift; done
		mkdir -p "$dir"; stem="$dir/20261128_000000-${site//./_}"
		: >"$stem-database.sql.gz"
		((files)) && : >"$stem-files.tar" && : >"$stem-private-files.tar" ;;
	set-config)
		shift; file="sites/$site/site_config.json"
		[[ "$1" == -g ]] && { file=sites/common_site_config.json; shift; }
		python3 -c 'import json,sys; f=sys.argv[1]
try: d=json.load(open(f))
except Exception: d={}
d[sys.argv[2]]=sys.argv[3]; json.dump(d,open(f,"w"))' "$file" "$1" "$2" ;;
	new-app)
		[[ -n "${STUB_FAIL_NEWAPP:-}" ]] && exit 1
		cat >"$STUB_LOG.answers"
		git init -q -b master "apps/$2" && git -C "apps/$2" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "feat: Initialize App"
		echo "$2" >>sites/apps.txt ;;
esac
exit 0
STUB
	chmod +x "$TMP/bin/bench"
	cp "$TMP/bin/bench" "$TMP/bench-sites-stub"  # notebook.sh tests below reuse it (later tests replace bin/bench)
	mkbench() { # mkbench <dir> <site...>
		local d=$1 s; shift
		rm -rf "$d"; mkdir -p "$d/apps" "$d/sites"
		git init -q "$d/apps/frappe" && git -C "$d/apps/frappe" checkout -q -b version-16
		git init -q "$d/apps/erpnext" && git -C "$d/apps/erpnext" remote add upstream https://github.com/frappe/erpnext
		printf 'frappe\nerpnext\n' >"$d/sites/apps.txt"
		for s in "$@"; do mkdir -p "$d/sites/$s" && echo '{}' >"$d/sites/$s/site_config.json"; done
	}
	# A local git repository stands in for a third-party app's URL.
	APPREPO="$TMP/src/my_app"; git init -q -b main "$APPREPO"
	git -C "$APPREPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
	ms() { PATH="$TMP/bin:$PATH" STUB_LOG="$TMP/bench.log" FSS_GUARD=0 FSS_UI=plain \
		bash "$ROOT/manage-sites.sh" install-app "$@" </dev/null 2>&1; }
	FBENCH="$TMP/fss-test-bench-$$"
	mkbench "$FBENCH" one.localhost two.localhost

	: >"$TMP/bench.log"
	out=$(ms --bench "$FBENCH" --site two.localhost --app hrms --branch version-16 --yes); rc=$?
	eq 0 "$rc" "official app: exit status ($out)"
	grep -qx 'bench get-app --branch version-16 https://github.com/frappe/hrms' "$TMP/bench.log" && ok || bad "get-app hrms: $(cat "$TMP/bench.log")"
	grep -q 'get-app.*erpnext' "$TMP/bench.log" && bad "erpnext was already in the bench" || ok
	grep -qx 'bench --site two.localhost install-app erpnext hrms' "$TMP/bench.log" && ok || bad "installs the dependency first"
	grep -qx 'bench --site two.localhost migrate' "$TMP/bench.log" && ok || bad "migrates the site"
	grep -q 'one.localhost' "$TMP/bench.log" && bad "touched the other site" || ok
	grep -q 'bench restart' "$TMP/bench.log" && bad "restarted a development bench" || ok

	: >"$TMP/bench.log"
	out=$(ms --bench "$FBENCH" --site two.localhost --app hrms --yes); rc=$?
	eq 0 "$rc" "second run: exit status"
	grep -q 'get-app\|install-app' "$TMP/bench.log" && bad "second run fetched or installed again: $(cat "$TMP/bench.log")" || ok
	[[ "$out" == *"already on two.localhost"* ]] && ok || bad "says nothing to do: $out"

	: >"$TMP/bench.log"
	out=$(ms --bench "$FBENCH" --site one.localhost --app-url "$APPREPO" --yes --no-migrate); rc=$?
	eq 0 "$rc" "git URL app: exit status ($out)"
	grep -qx "bench get-app --branch main $APPREPO" "$TMP/bench.log" && ok || bad "get-app from URL, branch main: $(cat "$TMP/bench.log")"
	grep -qx 'bench --site one.localhost install-app my_app' "$TMP/bench.log" && ok || bad "installs the URL app"
	grep -q 'migrate' "$TMP/bench.log" && bad "--no-migrate was ignored" || ok

	out=$(ms --bench "$FBENCH" --app crm --yes); rc=$?
	[[ $rc -ne 0 && "$out" == *"pick one with --site"* ]] && ok || bad "several sites need --site with --yes: $out"
	out=$(ms --bench "$FBENCH" --site nope.localhost --app crm --yes); rc=$?
	[[ $rc -ne 0 && "$out" == *"No site named nope.localhost"* ]] && ok || bad "unknown site: $out"
	out=$(ms --bench "$FBENCH" --site one.localhost --app not_an_app --yes); rc=$?
	[[ $rc -ne 0 && "$out" == *"--app-url"* ]] && ok || bad "unknown app points to --app-url: $out"
	out=$(STUB_FAIL_INSTALL=1 ms --bench "$FBENCH" --site one.localhost --app erpnext --yes); rc=$?
	[[ $rc -ne 0 ]] && ok || bad "a failed install-app fails the run: $out"

	# One site: no --site needed. Asked interactively (setsid: no terminal, so prompts read stdin):
	# "already in the bench" (1), then the first app (1).
	mkbench "$FBENCH" only.localhost
	: >"$TMP/bench.log"
	out=$(printf '1\n1\n' | PATH="$TMP/bin:$PATH" STUB_LOG="$TMP/bench.log" FSS_GUARD=0 FSS_UI=plain \
		setsid -w bash "$ROOT/manage-sites.sh" install-app --bench "$FBENCH" 2>&1); rc=$?
	eq 0 "$rc" "interactive: exit status ($out)"
	grep -qx 'bench --site only.localhost install-app erpnext' "$TMP/bench.log" && ok || bad "interactive install: $(cat "$TMP/bench.log")"
	rm -rf "$FBENCH"
fi

t "manage-sites.sh clone-site and new-app argument handling"
fails bash "$ROOT/manage-sites.sh" clone-site --bogus
fails bash "$ROOT/manage-sites.sh" clone-site --to
fails bash "$ROOT/manage-sites.sh" clone-site --from a.localhost --to a.localhost
fails bash "$ROOT/manage-sites.sh" clone-site --host-name ftp://x
fails bash "$ROOT/manage-sites.sh" new-app --app Bad-Name
fails bash "$ROOT/manage-sites.sh" new-app --app json
fails bash "$ROOT/manage-sites.sh" new-app --push
fails bash "$ROOT/manage-sites.sh" new-app --app my_app --site a.localhost --no-install
out=$(ASSUME_DEFAULTS=1 bash "$ROOT/manage-sites.sh" new-app --yes 2>&1) && bad "new-app --yes without --app" || ok
[[ "$out" == *"--app NAME"* ]] && ok || bad "new-app asks for --app: $out"
out=$(bash "$ROOT/manage-sites.sh" clone-site --help); [[ "$out" == *--replace* && "$out" == *mute* ]] && ok || bad "clone-site --help"
out=$(bash "$ROOT/manage-sites.sh" new-app --help); [[ "$out" == *--remote* ]] && ok || bad "new-app --help"
out=$(bash "$ROOT/manage-sites.sh" --help); [[ "$out" == *clone-site* && "$out" == *new-app* ]] && ok || bad "--help lists the commands"

t "staging and new-app helpers"
SB="$TMP/sitesbench"; mkdir -p "$SB/sites/a.localhost" "$SB/sites/b.localhost" "$SB/apps/frappe"
echo '{"webserver_port": 8001}' >"$SB/sites/common_site_config.json"
echo '{"encryption_key": "abc=", "mute_emails": true}' >"$SB/sites/a.localhost/site_config.json"
echo '{}' >"$SB/sites/b.localhost/site_config.json"
eq "abc=" "$(json_value "$SB/sites/a.localhost/site_config.json" encryption_key)" "json string"
eq 1 "$(json_value "$SB/sites/a.localhost/site_config.json" mute_emails)" "json true"
json_value "$SB/sites/b.localhost/site_config.json" encryption_key >/dev/null && bad "missing key found" || ok
eq http://s.localhost:8001 "$(staging_host_url s.localhost 0 "$SB")" "dev host uses the bench port"
eq https://staging.example.com "$(staging_host_url staging.example.com 1 "$SB")" "production host"
bench_dev_mode "$SB" && bad "dev mode off" || ok
echo '{"encryption_key": "abc=", "developer_mode": 1}' >"$SB/sites/a.localhost/site_config.json"
bench_dev_mode "$SB" && ok || bad "a site's developer mode counts"
site_dev_mode "$SB" b.localhost && bad "b has no developer mode" || ok
echo '{"developer_mode": 1}' >"$SB/sites/common_site_config.json"
site_dev_mode "$SB" b.localhost && ok || bad "b inherits the bench's developer mode"
echo '{"developer_mode": 0}' >"$SB/sites/b.localhost/site_config.json"
site_dev_mode "$SB" b.localhost && bad "a site can turn it off" || ok
valid_host_url https://staging.example.com >/dev/null && ok || bad "https URL"
valid_host_url http://s.localhost:8000 >/dev/null && ok || bad "URL with port"
valid_host_url staging.example.com >/dev/null && bad "URL without scheme" || ok
valid_clone_target b.localhost a.localhost >/dev/null && ok || bad "clone target"
valid_clone_target a.localhost a.localhost >/dev/null && bad "clone onto itself" || ok
valid_app_name my_app "$SB" >/dev/null && ok || bad "my_app"
valid_app_name frappe "$SB" >/dev/null && bad "frappe" || ok
valid_app_name 1app >/dev/null && bad "starts with a digit" || ok
valid_app_name my-app >/dev/null && bad "dash" || ok
valid_app_name json >/dev/null && bad "python module" || ok
valid_app_name class >/dev/null && bad "keyword" || ok
eq "My Cool App" "$(app_title_from_name my_cool_app)" "title from name"
valid_app_title "My App 2" >/dev/null && ok || bad "title"
valid_app_title "2 App" >/dev/null && bad "title starts with a digit" || ok
eq "T|D|P|e@x.io|mit|n|develop" "$(new_app_answers T D P e@x.io mit n develop | paste -sd'|')" "answers order"

# End-to-end on a fake bench, with the same stub bench as install-app (normal user only).
t "manage-sites.sh clone-site on a fake bench"
if [[ "$(id -u)" -eq 0 ]]; then
	echo "SKIP [$CURRENT] run as a normal user to test this (the scripts refuse root)" >&2
else
	printf '#!/bin/sh\nexit 0\n' >"$TMP/bin/mariadb"; chmod +x "$TMP/bin/mariadb"
	cs() { PATH="$TMP/bin:$PATH" STUB_LOG="$TMP/bench.log" FSS_GUARD=0 FSS_UI=plain DB_ROOT_PASSWORD=rootpw \
		bash "$ROOT/manage-sites.sh" clone-site "$@" </dev/null 2>&1; }
	FBENCH="$TMP/fss-test-bench-$$"
	mkbench "$FBENCH" one.localhost two.localhost
	echo '{"db_name": "_one", "encryption_key": "SECRETKEY"}' >"$FBENCH/sites/one.localhost/site_config.json"

	: >"$TMP/bench.log"
	out=$(cs --bench "$FBENCH" --from one.localhost --yes); rc=$?
	eq 0 "$rc" "clone: exit status ($out)"
	grep -qE '^bench --site one.localhost backup --backup-path .*/clone-to-staging.one.localhost-[0-9-]+ --with-files$' "$TMP/bench.log" && ok || bad "backs up the source with files: $(cat "$TMP/bench.log")"
	[[ $(grep -c '^bench --site one.localhost ' "$TMP/bench.log") == 1 ]] && ok || bad "only a backup touches the source"
	grep -qx 'bench new-site staging.one.localhost --admin-password .* --db-root-password rootpw' "$TMP/bench.log" && ok || bad "creates the copy"
	grep -qE '^bench --site staging.one.localhost restore .*-database.sql.gz --db-root-password rootpw --force --with-public-files .*-files.tar --with-private-files .*-private-files.tar$' "$TMP/bench.log" && ok || bad "restores data and files"
	l_mute=$(grep -n 'staging.one.localhost set-config mute_emails 1' "$TMP/bench.log" | cut -d: -f1)
	l_pause=$(grep -n 'staging.one.localhost set-config pause_scheduler 1' "$TMP/bench.log" | cut -d: -f1)
	l_rest=$(grep -n 'staging.one.localhost restore' "$TMP/bench.log" | cut -d: -f1)
	[[ -n "$l_mute" && -n "$l_pause" && $l_mute -lt $l_rest && $l_pause -lt $l_rest ]] && ok || bad "emails muted and scheduler paused before the data arrives"
	grep -qx 'bench --site staging.one.localhost disable-scheduler' "$TMP/bench.log" && ok || bad "scheduler turned off in the restored database"
	grep -qx 'bench --site staging.one.localhost set-config host_name http://staging.one.localhost:8000' "$TMP/bench.log" && ok || bad "host_name set"
	eq SECRETKEY "$(json_value "$FBENCH/sites/staging.one.localhost/site_config.json" encryption_key)" "copy keeps the source's encryption key"
	eq 1 "$(json_value "$FBENCH/sites/staging.one.localhost/site_config.json" mute_emails)" "mute_emails in the copy's config"
	[[ "$out" != *SECRETKEY* ]] && ok || bad "encryption key printed"
	ls -d "$FBENCH"/sites/one.localhost/private/backups/clone-to-* >/dev/null 2>&1 && bad "clone backup left behind" || ok

	: >"$TMP/bench.log"
	out=$(cs --bench "$FBENCH" --from one.localhost --yes); rc=$?
	[[ $rc -ne 0 && "$out" == *--replace* ]] && ok || bad "existing target needs --replace: $out"
	grep -q 'backup\|restore' "$TMP/bench.log" && bad "did work before refusing" || ok
	out=$(cs --bench "$FBENCH" --from one.localhost --replace --no-files --host-name https://stg.example.com --yes); rc=$?
	eq 0 "$rc" "refresh: exit status ($out)"
	grep -q 'new-site' "$TMP/bench.log" && bad "refresh created the site again" || ok
	grep -qE 'one.localhost backup --backup-path [^ ]+$' "$TMP/bench.log" && ok || bad "--no-files backs up the database only"
	grep -qE 'staging.one.localhost restore .* --force$' "$TMP/bench.log" && ok || bad "--no-files restores the database only"
	grep -qx 'bench --site staging.one.localhost set-config host_name https://stg.example.com' "$TMP/bench.log" && ok || bad "--host-name"

	out=$(cs --bench "$FBENCH" --yes); rc=$?
	[[ $rc -ne 0 && "$out" == *"--from SITE"* ]] && ok || bad "several sites need --from with --yes: $out"
	out=$(cs --bench "$FBENCH" --from nope.localhost --yes); rc=$?
	[[ $rc -ne 0 && "$out" == *"No site named"* ]] && ok || bad "unknown source: $out"

	# Interactive, one site: name, host_name and files take their defaults, then confirm.
	mkbench "$FBENCH" only.localhost
	: >"$TMP/bench.log"
	out=$(printf '\n\n\n\n' | PATH="$TMP/bin:$PATH" STUB_LOG="$TMP/bench.log" FSS_GUARD=0 FSS_UI=plain DB_ROOT_PASSWORD=rootpw \
		setsid -w bash "$ROOT/manage-sites.sh" clone-site --bench "$FBENCH" 2>&1); rc=$?
	eq 0 "$rc" "interactive clone: exit status ($out)"
	grep -qx 'bench --site staging.only.localhost disable-scheduler' "$TMP/bench.log" && ok || bad "interactive clone: $(cat "$TMP/bench.log")"
	rm -rf "$FBENCH"
fi

t "manage-sites.sh new-app on a fake bench"
if [[ "$(id -u)" -eq 0 ]]; then
	echo "SKIP [$CURRENT] run as a normal user to test this (the scripts refuse root)" >&2
else
	na() { PATH="$TMP/bin:$PATH" STUB_LOG="$TMP/bench.log" FSS_GUARD=0 FSS_UI=plain \
		bash "$ROOT/manage-sites.sh" new-app "$@" </dev/null 2>&1; }
	FBENCH="$TMP/fss-test-bench-$$"
	mkbench "$FBENCH" one.localhost two.localhost
	: >"$TMP/bench.log"
	out=$(na --bench "$FBENCH" --app my_tool --site one.localhost --yes); rc=$?
	[[ $rc -ne 0 && "$out" == *"eveloper mode"* ]] && ok || bad "refuses without developer mode: $out"
	grep -q new-app "$TMP/bench.log" && bad "created an app without developer mode" || ok
	out=$(printf '' | PATH="$TMP/bin:$PATH" STUB_LOG="$TMP/bench.log" FSS_GUARD=0 FSS_UI=plain setsid -w bash "$ROOT/manage-sites.sh" "$FBENCH" 2>&1)
	[[ "$out" == *devmode* && "$out" != *new-app* ]] && ok || bad "menu hides new-app without developer mode"

	echo '{"developer_mode": 1}' >"$FBENCH/sites/common_site_config.json"
	out=$(printf '' | PATH="$TMP/bin:$PATH" STUB_LOG="$TMP/bench.log" FSS_GUARD=0 FSS_UI=plain setsid -w bash "$ROOT/manage-sites.sh" "$FBENCH" 2>&1)
	[[ "$out" == *new-app* ]] && ok || bad "menu offers new-app in developer mode"
	out=$(na --bench "$FBENCH" --app my_tool --yes); rc=$?
	[[ $rc -ne 0 && "$out" == *"--site NAME"* ]] && ok || bad "several sites need --site: $out"
	out=$(na --bench "$FBENCH" --app erpnext --yes); rc=$?
	[[ $rc -ne 0 && "$out" == *"already has an app"* ]] && ok || bad "existing app name: $out"
	grep -q new-app "$TMP/bench.log" && bad "created an app before refusing" || ok

	REMOTE="$TMP/remote/my_tool.git"; git init -q --bare "$REMOTE"
	: >"$TMP/bench.log"
	out=$(na --bench "$FBENCH" --app my_tool --site one.localhost --publisher "Acme Ltd" --email dev@acme.io \
		--remote "$REMOTE" --push --yes); rc=$?
	eq 0 "$rc" "new-app: exit status ($out)"
	grep -qx 'bench new-app my_tool' "$TMP/bench.log" && ok || bad "runs bench new-app: $(cat "$TMP/bench.log")"
	eq "My Tool|My Tool|Acme Ltd|dev@acme.io|mit|n|version-16" "$(paste -sd'|' "$TMP/bench.log.answers")" "answers given to bench new-app"
	eq version-16 "$(git -C "$FBENCH/apps/my_tool" symbolic-ref --short HEAD)" "app branch follows Frappe's"
	eq "$REMOTE" "$(git -C "$FBENCH/apps/my_tool" remote get-url origin)" "origin remote"
	git -C "$REMOTE" rev-parse -q --verify refs/heads/version-16 >/dev/null && ok || bad "first commit pushed"
	grep -qx 'bench --site one.localhost install-app my_tool' "$TMP/bench.log" && ok || bad "installs on the chosen site"
	grep -qx 'bench --site one.localhost migrate' "$TMP/bench.log" && ok || bad "migrates the site"
	grep -q 'two.localhost' "$TMP/bench.log" && bad "touched the other site" || ok

	: >"$TMP/bench.log"
	out=$(na --bench "$FBENCH" --app other_tool --no-install --branch main --license agpl-3.0 --github-workflow --yes); rc=$?
	eq 0 "$rc" "new-app --no-install: exit status ($out)"
	grep -q 'install-app' "$TMP/bench.log" && bad "--no-install installed the app" || ok
	eq main "$(git -C "$FBENCH/apps/other_tool" symbolic-ref --short HEAD)" "--branch"
	eq "agpl-3.0|y|main" "$(tail -3 "$TMP/bench.log.answers" | paste -sd'|')" "--license, --github-workflow, --branch"
	out=$(STUB_FAIL_NEWAPP=1 na --bench "$FBENCH" --app third_tool --no-install --yes); rc=$?
	[[ $rc -ne 0 ]] && ok || bad "a failed bench new-app fails the run: $out"
	rm -rf "$FBENCH"
fi

# --------------------------------------------------------------------------
t "bluegreen: pair file, config copy, cron move"
BG=$TMP/bg; mkdir -p "$BG/blue/sites/s1" "$BG/green/sites"
bg_save "$BG/green" BLUE=/x/blue STATE=building
bg_save "$BG/green" STATE=copied
eq /x/blue "$(bg_get "$BG/green" BLUE)" "pair file: BLUE"
eq copied "$(bg_get "$BG/green" STATE)" "pair file: a key saved again replaces the old value"
eq 1 "$(grep -c '^STATE=' "$BG/green/$BG_FILE")" "pair file: one STATE line"
eq '' "$(bg_get "$BG/blue" GREEN)" "pair file: missing file"
echo '{"webserver_port": 8000, "redis_cache": "redis://127.0.0.1:13000", "dns_multitenant": true, "background_workers": 3, "maintenance_mode": 1}' >"$BG/blue/sites/common_site_config.json"
echo '{"webserver_port": 8001, "redis_cache": "redis://127.0.0.1:13001"}' >"$BG/green/sites/common_site_config.json"
copy_config "$BG/blue/sites/common_site_config.json" "$BG/green/sites/common_site_config.json" "$BENCH_SKIP_KEYS"
GF=$BG/green/sites/common_site_config.json
eq 8001 "$(bc_get "$GF" webserver_port)" "bench copy keeps the new bench's port"
eq redis://127.0.0.1:13001 "$(bc_get "$GF" redis_cache)" "bench copy keeps the new bench's Redis"
eq true "$(bc_get "$GF" dns_multitenant)" "bench copy brings dns_multitenant"
eq 3 "$(bc_get "$GF" background_workers)" "bench copy brings the workers"
bc_get "$GF" maintenance_mode >/dev/null && bad "maintenance mode copied" || ok
echo '{"db_name": "_old", "db_password": "oldpw", "encryption_key": "k1", "host_name": "https://erp.example.com"}' >"$BG/blue/sites/s1/site_config.json"
new_site_config "$BG/blue/sites/s1/site_config.json" "$BG/green/sites/s1/site_config.json"
SF=$BG/green/sites/s1/site_config.json
eq k1 "$(bc_get "$SF" encryption_key)" "site copy brings the encryption key"
eq https://erp.example.com "$(bc_get "$SF" host_name)" "site copy brings host_name"
n1=$(bc_get "$SF" db_name)
[[ "$n1" =~ ^_[0-9a-f]{16}$ && "$n1" != _old ]] && ok || bad "site copy gets its own database name: $n1"
[[ "$(bc_get "$SF" db_password)" != oldpw ]] && ok || bad "site copy gets its own database password"
new_site_config "$BG/blue/sites/s1/site_config.json" "$SF"
eq "$n1" "$(bc_get "$SF" db_name)" "copying again keeps the copy's database"

# move_cron with a stub crontab; the new bench's path starts with the old one's.
crontab() { if [[ "$1" == -l ]]; then cat "$TMP/bg-cron"; else cat >"$TMP/bg-cron"; fi; }
printf '%s\n' "0 2 * * * cd /s && BENCH_PATH=/h/bench x # frappe-ops:backup:/h/bench" \
	"0 3 * * * other job /h/bench-old" "*/10 * * * * cd /s && BENCH_PATH=/h/zz y # frappe-ops:status:/h/zz" >"$TMP/bg-cron"
move_cron /h/bench /h/bench-v16 2>/dev/null
eq "0 2 * * * cd /s && BENCH_PATH=/h/bench-v16 x # frappe-ops:backup:/h/bench-v16" "$(sed -n 1p "$TMP/bg-cron")" "cron job moved to the new bench"
eq "0 3 * * * other job /h/bench-old" "$(sed -n 2p "$TMP/bg-cron")" "untagged line untouched"
eq "*/10 * * * * cd /s && BENCH_PATH=/h/zz y # frappe-ops:status:/h/zz" "$(sed -n 3p "$TMP/bg-cron")" "other bench's job untouched"
move_cron /h/bench-v16 /h/bench 2>/dev/null
eq "0 2 * * * cd /s && BENCH_PATH=/h/bench x # frappe-ops:backup:/h/bench" "$(sed -n 1p "$TMP/bg-cron")" "and back again"
unset -f crontab

# --------------------------------------------------------------------------
# End-to-end against a fake development bench: stub bench, MariaDB client, crontab and sudo.
t "remove-bench.sh on a fake bench"
if [[ "$(id -u)" -eq 0 ]]; then
	echo "SKIP [$CURRENT] run as a normal user to test this (the scripts refuse root)" >&2
else
	RB="$TMP/rbbin"; mkdir -p "$RB"
	cat >"$RB/bench" <<'STUB'
#!/usr/bin/env bash
echo "bench $*" >>"$STUB_LOG"
if [[ "$1" == --site && "$3" == backup ]]; then
	dest=${*: -1}; for a in "$@"; do [[ "$prev" == --backup-path ]] && dest=$a; prev=$a; done
	[[ -n "${STUB_FAIL_BACKUP:-}" ]] && exit 1
	mkdir -p "$dest"; : >"$dest/20261128_120000-${2//./_}-database.sql.gz"
fi
exit 0
STUB
	printf '#!/usr/bin/env bash\necho "mariadb $* pw=$MYSQL_PWD" >>"$STUB_LOG"\nexit 0\n' >"$RB/mariadb"
	printf '#!/usr/bin/env bash\nif [[ "$1" == -l ]]; then cat "$CRON_FILE" 2>/dev/null; elif [[ "$1" == -r ]]; then rm -f "$CRON_FILE"; else cat >"$CRON_FILE"; fi\n' >"$RB/crontab"
	printf '#!/usr/bin/env bash\n[[ "$1" == -n ]] && shift\n[[ "$1" == true ]] && exit 0\necho "sudo $*" >>"$STUB_LOG"\nexit 0\n' >"$RB/sudo"
	chmod +x "$RB"/*
	rbench() { # rbench <dir> <site...>
		local d=$1 s; shift
		rm -rf "$d"; mkdir -p "$d/apps/frappe" "$d/sites"
		echo '{"db_host": "127.0.0.1"}' >"$d/sites/common_site_config.json"
		for s in "$@"; do mkdir -p "$d/sites/$s"; printf '{"db_name": "_db_%s", "db_password": "x"}\n' "${s%%.*}" >"$d/sites/$s/site_config.json"; done
	}
	rb() { PATH="$RB:$PATH" STUB_LOG="$TMP/rb.log" CRON_FILE="$TMP/cron" FSS_GUARD=0 FSS_UI=plain \
		DB_ROOT_PASSWORD=rootpw bash "$ROOT/remove-bench.sh" "$@" </dev/null 2>&1; }
	RBENCH="$HOME/rb-bench"; KEEP="$HOME/rb-other"
	rbench "$RBENCH" one.localhost two.localhost
	rbench "$KEEP" other.localhost
	printf '0 2 * * * /x/ops.sh backup # frappe-ops:backup:%s\n*/10 * * * * /x/ops.sh status # frappe-ops:status:%s\n0 3 * * * echo keep # frappe-ops:backup:%s\n' "$RBENCH" "$RBENCH" "$KEEP" >"$TMP/cron"
	# A bench whose path starts with this one's (the new bench of a blue/green upgrade) keeps its line.
	printf '0 4 * * * cd %s-v16 && echo keep2\n' "$RBENCH" >>"$TMP/cron"
	mkdir -p "$FSS_STATE_DIR"; : >"$FSS_STATE_DIR/install-rb-bench.steps"

	out=$(rb --bench "$RBENCH" --yes); rc=$?
	[[ $rc -ne 0 && "$out" == *"--confirm"* ]] && ok || bad "--yes needs --confirm: $out"
	out=$(rb --bench "$RBENCH" --yes --confirm wrong-name); rc=$?
	[[ $rc -ne 0 && -d "$RBENCH" ]] && ok || bad "a wrong --confirm removes nothing: $out"
	out=$(rb --bench "$RBENCH" --dry-run); rc=$?
	eq 0 "$rc" "dry run: exit status ($out)"
	[[ -d "$RBENCH" && "$out" == *"one.localhost two.localhost"* && "$out" == *"2 backup/health job"* ]] && ok || bad "dry run lists the plan: $out"
	out=$(STUB_FAIL_BACKUP=1 rb --bench "$RBENCH" --yes --confirm rb-bench); rc=$?
	[[ $rc -ne 0 && -d "$RBENCH" && "$out" == *"nothing was removed"* ]] && ok || bad "a failed backup stops before removing: $out"

	: >"$TMP/rb.log"
	out=$(rb --bench "$RBENCH" --yes --confirm rb-bench); rc=$?
	eq 0 "$rc" "remove: exit status ($out)"
	[[ -e "$RBENCH" ]] && bad "bench directory still there" || ok
	[[ -d "$KEEP" ]] && ok || bad "the other bench was touched"
	ls "$HOME/frappe-backups/rb-bench/one.localhost/"*-database.sql.gz >/dev/null 2>&1 && ok || bad "final backup of one.localhost"
	[[ -f "$HOME/frappe-backups/rb-bench/two.localhost/site_config-final.json" ]] && ok || bad "site config kept with the backup"
	grep -q 'DROP DATABASE IF EXISTS `_db_one`' "$TMP/rb.log" && grep -q "DROP USER IF EXISTS '_db_two'@'%'" "$TMP/rb.log" && ok || bad "databases and users dropped: $(cat "$TMP/rb.log")"
	grep -q 'pw=rootpw' "$TMP/rb.log" && ok || bad "uses the MariaDB root password"
	eq 2 "$(grep -c . "$TMP/cron")" "only the other benches' cron lines are left"
	grep -q 'keep2' "$TMP/cron" && ok || bad "a line naming rb-bench-v16 is not this bench's"
	grep -q "$KEEP" "$TMP/cron" && ok || bad "kept the other bench's job"
	[[ -e "$FSS_STATE_DIR/install-rb-bench.steps" ]] && bad "installer state left" || ok
	grep -q 'supervisorctl\|nginx' "$TMP/rb.log" && bad "touched nginx/supervisor on a development bench" || ok

	# --delete-backups, no sites.
	rbench "$RBENCH"
	out=$(rb --bench "$RBENCH" --yes --confirm rb-bench --delete-backups); rc=$?
	eq 0 "$rc" "empty bench: exit status ($out)"
	[[ -e "$HOME/frappe-backups/rb-bench" ]] && bad "--delete-backups left the backups" || ok
	rm -rf "$KEEP"
fi

# --------------------------------------------------------------------------
t "bench config: catalog and values"
eq flag "$(bc_type developer_mode)"
eq int:1:32 "$(bc_type background_workers)"
eq bench "$(bc_scope webserver_port)"
eq any "$(bc_scope maintenance_mode)"
eq int "$(bc_type my_key 42)" "unknown key, number"
eq bool "$(bc_type my_key true)" "unknown key, true/false"
eq text "$(bc_type my_key hello)" "unknown key, text"
eq 1 "$(bc_to_json developer_mode on)"
eq 0 "$(bc_to_json developer_mode no)"
eq true "$(bc_to_json dns_multitenant 1)"
eq 8 "$(bc_to_json background_workers 08)" "leading zero is not octal"
eq '"https://erp.example.com"' "$(bc_to_json host_name https://erp.example.com)"
eq on "$(bc_display developer_mode 1)"
eq off "$(bc_display serve_default_site false)"
eq '(hidden)' "$(bc_display db_password s3cret)"
eq '(not set)' "$(bc_display host_name '')"

t "bench config: validators"
valid_flag_value off >/dev/null && ok || bad "off is a flag value"
valid_flag_value maybe >/dev/null && bad "maybe is not a flag value" || ok
valid_int_range 4 1 32 >/dev/null && ok || bad "4 in 1-32"
valid_int_range 0 1 32 >/dev/null && bad "0 in 1-32" || ok
valid_int_range 2x 1 32 >/dev/null && bad "2x is a number" || ok
valid_redis_url redis://127.0.0.1:13000 >/dev/null && ok || bad "redis url"
valid_redis_url rediss://user:pw@cache.internal:6380/2 >/dev/null && ok || bad "rediss url with auth and db"
valid_redis_url http://127.0.0.1:13000 >/dev/null && bad "http is not redis" || ok
valid_http_url https://erp.example.com >/dev/null && ok || bad "https url"
valid_http_url http://site1.localhost:8000/ >/dev/null && ok || bad "url with port"
valid_http_url erp.example.com >/dev/null && bad "no scheme" || ok
valid_http_url https://erp.example.com/app >/dev/null && bad "url with a path" || ok
valid_config_key background_workers >/dev/null && ok || bad "config key"
valid_config_key 'Bad-Key' >/dev/null && bad "Bad-Key accepted" || ok

t "bench config: read, write, effective value, ports"
CB="$TMP/cfg-bench"; mkdir -p "$CB/apps/frappe" "$CB/sites/s1.localhost"
printf '{\n "background_workers": 2,\n "webserver_port": 8000,\n "redis_cache": "redis://127.0.0.1:13000",\n "note": "a\\tb"\n}\n' >"$CB/sites/common_site_config.json"
echo '{"db_name": "x"}' >"$CB/sites/s1.localhost/site_config.json"
chmod 640 "$CB/sites/s1.localhost/site_config.json"
eq 2 "$(bc_get "$CB/sites/common_site_config.json" background_workers)"
eq 'a\tb' "$(bc_get "$CB/sites/common_site_config.json" note)" "tabs are escaped"
bc_get "$CB/sites/common_site_config.json" nope >/dev/null && bad "missing key found" || ok
eq "$(printf 'bench\t2')" "$(bc_effective "$CB" background_workers s1.localhost)"
eq "$(printf 'default\t120')" "$(bc_effective "$CB" http_timeout)"
eq "$(printf 'default\t')" "$(bc_effective "$CB" host_name)" "no default"
bc_write "$CB/sites/s1.localhost/site_config.json" developer_mode 1
eq "$(printf 'site\t1')" "$(bc_effective "$CB" developer_mode s1.localhost)"
eq x "$(bc_get "$CB/sites/s1.localhost/site_config.json" db_name)" "other keys kept"
eq 640 "$(stat -c %a "$CB/sites/s1.localhost/site_config.json")" "file mode kept"
bc_write "$CB/sites/s1.localhost/site_config.json" developer_mode --delete
bc_get "$CB/sites/s1.localhost/site_config.json" developer_mode >/dev/null && bad "key not deleted" || ok
eq "8000 6787 13000" "$(bc_bench_ports "$CB" | awk '$2 != "socketio_port" { print $1 }' | tr '\n' ' ' | sed 's/ $//')"
bc_port_in_use() { return 1; }
valid_bench_port 8000 "$CB" webserver_port >/dev/null && ok || bad "own port is fine"
msg=$(valid_bench_port 13000 "$CB" socketio_port) && bad "redis port accepted" || ok
[[ "$msg" == *redis_cache* ]] && ok || bad "says which setting uses it: $msg"
valid_bench_port 80 "$CB" webserver_port >/dev/null && bad "port below 1024" || ok
bc_port_in_use() { return 0; }
msg=$(valid_bench_port 8123 "$CB" webserver_port) && bad "busy port accepted" || ok
[[ "$msg" == *listening* ]] && ok || bad "busy port message: $msg"
unset -f bc_port_in_use
# shellcheck source=lib/benchconfig.sh
_FSS_BENCHCONFIG_LOADED='' . "$ROOT/lib/benchconfig.sh"

t "bench config: catalog is well formed and covers the Frappe docs"
for k in "${BC_KEYS[@]}"; do
	IFS='|' read -r -a f <<<"${BC_INFO[$k]}"
	[[ ${#f[@]} -eq 5 ]] || bad "$k: ${#f[@]} fields"
	[[ "${f[0]}" =~ ^(flag|bool|int:[0-9]+:[0-9]+|port|redis|url|host|email|path|enum:[a-z/]+|list|json|secret|text)$ ]] || bad "$k: type ${f[0]}"
	[[ "${f[1]}" =~ ^(none|cache|restart|procfile|reload)$ ]] || bad "$k: apply ${f[1]}"
	[[ "${f[2]}" =~ ^(bench|site|any)$ ]] || bad "$k: scope ${f[2]}"
done
eq "${#BC_KEYS[@]}" "$(bc_keys | sort -u | grep -c .)" "no duplicate keys"
# Keys documented on https://docs.frappe.io/framework/user/en/basics/site_config (except the
# provider-specific integration keys, which can still be set as "another setting").
for k in db_type db_name db_password admin_password allow_tests allow_cors allowed_referrers \
	backup_encryption_key data_import_batch_size db_user deny_multiple_logins deny_multiple_sessions \
	developer_mode disable_async disable_error_snapshot disable_global_search disable_scheduler \
	disable_session_cache disable_website_cache encryption_key enable_frappe_logger error_report_email \
	ignore_csrf install_apps host_name http_port keep_backups_for_hours local_infile logging \
	maintenance_mode max_file_size max_reports_per_user monitor mute_emails pause_scheduler rate_limit \
	robots_txt root_login root_password server_script_enabled skip_setup_wizard socketio_backend \
	socketio_port webserver_port app_include_js app_include_css disable_transaction_log db_host db_port \
	db_ssl_ca db_ssl_cert db_ssl_key rds_db read_from_replica different_credentials_for_replica \
	replica_host replica_db_name replica_db_password auto_email_id mail_login \
	always_use_account_email_id_as_sender always_use_account_name_as_sender_name email_sender_name \
	mail_server mail_port mail_password pop_timeout use_ssl use_tls restart_supervisor_on_update \
	restart_systemd_on_update release_bench background_workers dns_multitenant file_watcher_port \
	frappe_user gunicorn_workers gunicorn_max_requests redis_cache redis_queue redis_socketio \
	scheduler_tick_interval live_reload workers redis_cache_sentinel_enabled redis_cache_sentinels \
	redis_cache_sentinel_password redis_cache_master_service redis_cache_master_password \
	redis_queue_sentinel_enabled redis_queue_sentinels redis_queue_sentinel_password \
	redis_queue_master_service redis_queue_master_password google_analytics_id extra_config \
	db_socket serve_default_site; do
	bc_known "$k" || bad "documented key missing from the catalog: $k"
done

t "bench config: lists, JSON, choices and scopes"
eq '["https://a.com", "https://b.com"]' "$(bc_to_json allow_cors 'https://a.com, https://b.com')"
eq '"*"' "$(bc_to_json allow_cors '*')" "allow_cors * stays a string"
eq '["x"]' "$(bc_to_json install_apps '["x"]')" "JSON array accepted"
eq '{"q": {"timeout": 30}}' "$(bc_to_json workers '{"q": {"timeout": 30}}')"
bc_validate "$TMP" workers '[1' >/dev/null && bad "broken JSON accepted" || ok
bc_validate "$TMP" workers '"text"' >/dev/null && bad "JSON string accepted for an object" || ok
bc_validate "$TMP" install_apps ' , ' >/dev/null && bad "empty list accepted" || ok
bc_validate "$TMP" socketio_backend python >/dev/null && ok || bad "enum value"
bc_validate "$TMP" socketio_backend go >/dev/null && bad "bad enum value accepted" || ok
bc_validate "$TMP" auto_email_id noreply@example.com >/dev/null && ok || bad "email"
bc_validate "$TMP" auto_email_id nope >/dev/null && bad "bad email accepted" || ok
bc_validate "$TMP" db_host 10.0.0.5 >/dev/null && ok || bad "IPv4 host"
bc_validate "$TMP" db_host ::1 >/dev/null && ok || bad "IPv6 host"
bc_validate "$TMP" db_host 'bad host' >/dev/null && bad "host with a space" || ok
bc_validate "$TMP" db_ssl_ca relative.pem >/dev/null 2>&1 && bad "relative path accepted" || ok
bc_validate "$TMP" logging 3 >/dev/null && bad "logging 3 accepted" || ok
eq json "$(bc_type my_key '{"a": 1}')" "unknown key, JSON"
eq '(hidden)' "$(bc_display mail_password x)" "secret type"
eq '(hidden)' "$(bc_display dropbox_secret_key x)" "unknown secret-looking key"
eq /etc/ssl/key.pem "$(bc_display db_ssl_key /etc/ssl/key.pem)" "a path to a key is shown"
bc_in_scope db_name '' && bad "db_name is per site" || ok
bc_in_scope db_name s1 && ok || bad "db_name in a site"
bc_in_scope webserver_port s1 && bad "webserver_port is bench-wide" || ok
bc_in_scope mute_emails '' && bc_in_scope mute_emails s1 && ok || bad "mute_emails anywhere"
eq "Outgoing email" "$(bc_group mail_server)"
[[ "$(bc_group_keys Redis | grep -c .)" -ge 10 ]] && ok || bad "Redis group"

t "bench-config.sh argument handling"
fails bash "$ROOT/bench-config.sh" set
fails bash "$ROOT/bench-config.sh" set developer_mode
fails bash "$ROOT/bench-config.sh" set Bad-Key=1
fails bash "$ROOT/bench-config.sh" unset
fails bash "$ROOT/bench-config.sh" show --bogus
out=$(bash "$ROOT/bench-config.sh" set webserver_port=8001 --site x 2>&1) && bad "bench-wide key with --site" || ok
[[ "$out" == *"bench-wide setting"* ]] && ok || bad "explains bench-wide keys: $out"
out=$(bash "$ROOT/bench-config.sh" --help); [[ "$out" == *background_workers* && "$out" == *--no-restart* ]] && ok || bad "--help lists settings and options"
out=$(bash "$ROOT/bench-config.sh" set db_name=x 2>&1) && bad "per-site key without --site" || ok
[[ "$out" == *"add --site"* ]] && ok || bad "asks for --site: $out"

# End-to-end against a fake bench (normal user only, like install-app above).
t "bench-config.sh on a fake bench"
if [[ "$(id -u)" -eq 0 ]]; then
	echo "SKIP [$CURRENT] run as a normal user to test this (the scripts refuse root)" >&2
else
	mkdir -p "$TMP/bin"
	cat >"$TMP/bin/bench" <<'STUB'
#!/usr/bin/env bash
echo "bench $*" >>"$STUB_LOG"
exit 0
STUB
	chmod +x "$TMP/bin/bench"
	FB2="$TMP/fss-cfg-bench-$$"
	mkdir -p "$FB2/apps/frappe" "$FB2/sites/one.localhost" "$FB2/sites/two.localhost"
	printf '{"background_workers": 1, "webserver_port": 8000, "db_password": "hush"}\n' >"$FB2/sites/common_site_config.json"
	echo '{}' >"$FB2/sites/one.localhost/site_config.json"; echo '{}' >"$FB2/sites/two.localhost/site_config.json"
	bc() { PATH="$TMP/bin:$PATH" STUB_LOG="$TMP/bench.log" FSS_GUARD=0 FSS_UI=plain \
		bash "$ROOT/bench-config.sh" "$@" </dev/null 2>&1; }
	CF="$FB2/sites/common_site_config.json"

	out=$(bc show --bench "$FB2" --all); rc=$?
	eq 0 "$rc" "show: exit status ($out)"
	[[ "$out" == *"background_workers"*1* && "$out" == *"http_timeout"*"120 (default)"* ]] && ok || bad "show lists values: $out"
	[[ "$out" == *hush* ]] && bad "show printed a password" || ok

	: >"$TMP/bench.log"
	out=$(bc set background_workers=3 developer_mode=on webserver_port=18765 my_flag=true --bench "$FB2" --yes); rc=$?
	eq 0 "$rc" "set: exit status ($out)"
	eq 3 "$(bc_get "$CF" background_workers)"
	eq 1 "$(bc_get "$CF" developer_mode)"
	eq 18765 "$(bc_get "$CF" webserver_port)"
	eq true "$(bc_get "$CF" my_flag)" "unknown key stored as a boolean"
	eq hush "$(bc_get "$CF" db_password)" "other keys kept"
	out=$(bc set 'allow_cors=https://a.example, https://b.example' mail_password=s3cr3t --bench "$FB2" --yes); rc=$?
	eq 0 "$rc" "set list and secret ($out)"
	eq '["https://a.example", "https://b.example"]' "$(bc_get "$CF" allow_cors)"
	[[ "$out" == *s3cr3t* ]] && bad "printed a secret: $out" || ok
	grep -qx 'bench --site all clear-cache' "$TMP/bench.log" && ok || bad "developer mode clears the cache: $(cat "$TMP/bench.log")"
	grep -qx 'bench setup procfile' "$TMP/bench.log" && ok || bad "port change regenerates the Procfile"
	grep -q 'restart' "$TMP/bench.log" && bad "restarted a development bench" || ok

	out=$(bc set background_workers=99 --bench "$FB2" --yes); rc=$?
	[[ $rc -ne 0 && "$out" == *"1 to 32"* ]] && ok || bad "out of range value: $out"
	eq 3 "$(bc_get "$CF" background_workers)" "invalid value not saved"
	out=$(bc set socketio_port=18765 --bench "$FB2" --yes); rc=$?
	[[ $rc -ne 0 && "$out" == *webserver_port* ]] && ok || bad "port clash: $out"

	: >"$TMP/bench.log"
	out=$(bc set maintenance_mode=1 --site two.localhost --bench "$FB2" --yes); rc=$?
	eq 0 "$rc" "site set: exit status ($out)"
	eq 1 "$(bc_get "$FB2/sites/two.localhost/site_config.json" maintenance_mode)"
	bc_get "$CF" maintenance_mode >/dev/null && bad "site setting went bench-wide" || ok
	out=$(bc set maintenance_mode=1 --site nope.localhost --bench "$FB2" --yes); rc=$?
	[[ $rc -ne 0 && "$out" == *"No site named"* ]] && ok || bad "unknown site: $out"

	out=$(bc unset my_flag webserver_port --bench "$FB2" --yes); rc=$?
	eq 0 "$rc" "unset: exit status ($out)"
	bc_get "$CF" my_flag >/dev/null && bad "my_flag still set" || ok
	bc_get "$CF" webserver_port >/dev/null && bad "webserver_port still set" || ok

	# Menu (setsid: no terminal, prompts read stdin): group "Workers and performance" (5),
	# background_workers (1), value 4, back (7), quit (17), apply (y).
	: >"$TMP/bench.log"
	out=$(printf '5\n1\n4\n7\n17\ny\n' | PATH="$TMP/bin:$PATH" STUB_LOG="$TMP/bench.log" FSS_GUARD=0 FSS_UI=plain \
		setsid -w bash "$ROOT/bench-config.sh" "$FB2" 2>&1); rc=$?
	eq 0 "$rc" "menu: exit status ($out)"
	eq 4 "$(bc_get "$CF" background_workers)" "menu changed the value"
	rm -rf "$FB2"
fi

# End-to-end runs of ops.sh verify / updates / auto-update / schedule against a fake bench, with
# stub bench, curl (webhook), crontab and pgrep. Normal user only, like install-app above.
t "ops.sh verify, updates and schedule on a fake bench"
if [[ "$(id -u)" -eq 0 ]]; then
	echo "SKIP [$CURRENT] run as a normal user to test this (the scripts refuse root)" >&2
else
	OB="$TMP/opsbin"; mkdir -p "$OB"
	printf '#!/usr/bin/env bash\necho "bench $*" >>"$OPS_LOG"\n' >"$OB/bench"
	printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"$OPS_HOOK"\n' >"$OB/curl"
	cat >"$OB/crontab" <<'STUB'
#!/usr/bin/env bash
if [[ "${1:-}" == -l ]]; then cat "$OPS_CRON" 2>/dev/null; else cat >"$OPS_CRON.new" && mv "$OPS_CRON.new" "$OPS_CRON"; fi
STUB
	printf '#!/usr/bin/env bash\nexit 0\n' >"$OB/pgrep"; cp "$OB/pgrep" "$OB/rclone"
	chmod +x "$OB"/*
	FB="$TMP/opsbench"; mkdir -p "$FB/apps" "$FB/sites/one.localhost"
	echo '{}' >"$FB/sites/one.localhost/site_config.json"; echo frappe >"$FB/sites/apps.txt"
	git clone -q "$UP" "$FB/apps/frappe"
	export OPS_LOG="$TMP/ops-bench.log" OPS_HOOK="$TMP/ops-hook.log" OPS_CRON="$TMP/ops-cron"
	ops() { PATH="$OB:$PATH" BENCH_PATH="$FB" BACKUP_DIR="$TMP/opsbk" NOTIFY_WEBHOOK=https://hook.example/x \
		DB_ROOT_PASSWORD='' FSS_GUARD=0 FSS_UI=plain ASSUME_DEFAULTS=1 bash "$ROOT/ops.sh" "$@" </dev/null 2>&1; }
	mkdir -p "$TMP/opsbk/one.localhost"
	cp "$VB/$old-s1-database.sql.gz" "$TMP/opsbk/one.localhost/$old-one.localhost-database.sql.gz"
	cp "$VB/$new-s1-database.sql.gz" "$TMP/opsbk/one.localhost/$new-one.localhost-database.sql.gz"

	: >"$OPS_HOOK"
	out=$(ops verify --no-restore --notify); rc=$?
	eq 0 "$rc" "good backups: exit status ($out)"
	[[ -s "$OPS_HOOK" ]] && bad "alerted although the backups are fine: $(cat "$OPS_HOOK")" || ok
	truncate -s 3000 "$TMP/opsbk/one.localhost/$new-one.localhost-database.sql.gz"
	out=$(ops verify --no-restore --notify); rc=$?
	eq 2 "$rc" "broken backup: exit status"
	grep -q 'exist but are broken' "$OPS_HOOK" && ok || bad "broken backup alert: $(cat "$OPS_HOOK")"
	out=$(ops status); [[ "$out" == *"backup check"*"not a valid gzip"* ]] && ok || bad "status shows the failed check: $out"
	out=$(ops verify --notify); rc=$?
	[[ "$out" == *"restore test skipped"* ]] && ok || bad "no root password: restore skipped ($out)"

	: >"$OPS_HOOK"
	out=$(ops updates --notify); rc=$?
	eq 0 "$rc" "updates: exit status ($out)"
	[[ "$out" == *"Every app is up to date"* ]] && ok || bad "up to date: $out"
	gc "$UP" four
	ops updates --notify >/dev/null; ops updates --notify >/dev/null
	eq 1 "$(grep -c 'Updates available' "$OPS_HOOK")" "one alert for the same new commits"
	grep -q 'frappe (1 new on version-15)' "$OPS_HOOK" && ok || bad "alert names the app: $(cat "$OPS_HOOK")"
	git -C "$FB/apps/frappe" pull -q 2>/dev/null
	out=$(ops auto-update); rc=$?
	[[ $rc -eq 0 && "$out" == *"nothing to do"* ]] && ok || bad "auto-update without new commits does nothing: $out"

	: >"$OPS_CRON"
	out=$(OFFSITE_REMOTE=r: ops schedule --verify-at 'sat 05:15' --updates auto --update-at 'sun 03:00'); rc=$?
	eq 0 "$rc" "schedule: exit status ($out)"
	grep -q "^15 5 \* \* 6 .*ops.sh verify --notify.*# frappe-ops:verify:$FB\$" "$OPS_CRON" && ok || bad "verify job: $(cat "$OPS_CRON")"
	grep -q "^0 3 \* \* 0 .*ops.sh auto-update .*# frappe-ops:updates:$FB\$" "$OPS_CRON" && ok || bad "update job: $(cat "$OPS_CRON")"
	OFFSITE_REMOTE=r: ops schedule --no-verify --updates notify --update-at 'daily 07:00' >/dev/null
	grep -q 'frappe-ops:verify:' "$OPS_CRON" && bad "--no-verify keeps the job" || ok
	grep -q "^0 7 \* \* \* .*ops.sh updates --notify.*# frappe-ops:updates:$FB\$" "$OPS_CRON" && ok || bad "notify replaces auto: $(cat "$OPS_CRON")"
	eq 1 "$(grep -c 'frappe-ops:updates:' "$OPS_CRON")" "one update job"
	out=$(ops schedule --updates sometimes); [[ "$out" == *"none, notify or auto"* ]] && ok || bad "bad --updates value: $out"
	ops schedule --remove >/dev/null
	eq 0 "$(grep -c frappe-ops "$OPS_CRON")" "--remove clears every job"
fi

# --------------------------------------------------------------------------
t "notebook: platform and storage"
eq colab "$(env -u KAGGLE_KERNEL_RUN_TYPE COLAB_RELEASE_TAG=release-colab_20261101 bash -c ". '$ROOT/lib/common.sh'; . '$ROOT/lib/notebook.sh'; nb_platform")" "Colab by its environment"
eq kaggle "$(env -u COLAB_RELEASE_TAG KAGGLE_KERNEL_RUN_TYPE=Interactive bash -c ". '$ROOT/lib/common.sh'; . '$ROOT/lib/notebook.sh'; nb_platform")" "Kaggle by its environment"
eq colab "$(FSS_NB_PLATFORM=colab nb_platform)" "override"
eq /content/drive/MyDrive/frappe-notebook "$(nb_default_store colab)"
eq /kaggle/working/frappe-notebook "$(nb_default_store kaggle)"
eq "$HOME/frappe-notebook" "$(nb_default_store generic)"
out=$(FSS_NB_DRIVE="$TMP/no-drive" nb_store_problem colab "$TMP/no-drive/frappe-notebook")
[[ "$out" == *"Drive is not mounted"* ]] && ok || bad "unmounted Drive: $out"
mkdir -p "$TMP/drive"
eq '' "$(FSS_NB_DRIVE="$TMP/drive" nb_store_problem colab "$TMP/drive/frappe-notebook")" "mounted Drive"
[[ "$(nb_store_problem generic /nonexistent/a/b)" == *"does not exist"* ]] && ok || bad "missing parent"

t "notebook: snapshots"
NBS="$TMP/nbstore"; mkdir -p "$NBS" "$TMP/kin/my-dataset"
for s in 20261101-100000 20261102-100000 20261103-100000; do : >"$NBS/$(nb_snapshot_name frappe-bench "$s")"; done
: >"$NBS/frappe-other-20261109-100000.tar.gz"
: >"$TMP/kin/my-dataset/frappe-frappe-bench-20261105-100000.tar.gz"
eq frappe-frappe-bench-20261103-100000.tar.gz "$(basename "$(nb_snapshot_candidates generic "$NBS" frappe-bench | head -1)")" "newest first, other benches ignored"
eq 3 "$(nb_snapshot_candidates generic "$NBS" frappe-bench | grep -c .)" "only this bench"
eq "$TMP/kin/my-dataset/frappe-frappe-bench-20261105-100000.tar.gz" "$(FSS_NB_KAGGLE_INPUT="$TMP/kin" nb_snapshot_candidates kaggle "$NBS" frappe-bench | head -1)" "Kaggle datasets count"
nb_prune_snapshots "$NBS" frappe-bench 2 2>/dev/null
eq "frappe-frappe-bench-20261102-100000.tar.gz frappe-frappe-bench-20261103-100000.tar.gz" "$(cd "$NBS" && ls frappe-frappe-bench-* | tr '\n' ' ' | sed 's/ $//')" "keeps the newest two"
[[ -f "$NBS/frappe-other-20261109-100000.tar.gz" ]] && ok || bad "prune leaves other benches alone"
eq 2 "$(nb_manifest_value $'a=1\nb=2\nbench=/x' b)" "manifest value"

t "notebook: git tokens"
eq github.com "$(nb_git_host https://github.com/me/app.git)"
eq gitlab.example.com "$(nb_git_host https://user:t@GitLab.example.com:8443/g/app)"
nb_git_host git@github.com:me/app.git >/dev/null && bad "ssh URLs have no https host" || ok
eq x-access-token "$(nb_token_user github.com)"
eq oauth2 "$(nb_token_user gitlab.com)"
eq x-token-auth "$(nb_token_user bitbucket.org)"
eq git "$(nb_token_user git.example.com)"
eq me "$(GIT_TOKEN_USER=me nb_token_user github.com)"
eq 'https://x-access-token:ghp_a%2Fb%40c@github.com' "$(nb_credential_line https://github.com/me/app ghp_a/b@c)" "token is URL-encoded"
eq https://github.com/me/app "$(nb_strip_url_credentials https://x-access-token:tok@github.com/me/app)"
eq https://github.com/me/app "$(nb_strip_url_credentials https://github.com/me/app)"
eq tok "$(nb_url_token https://x-access-token:tok@github.com/me/app)"
eq tok "$(nb_url_token https://tok@github.com/me/app)"
nb_url_token https://github.com/me/app >/dev/null && bad "no token in a plain URL" || ok
CREDS="$TMP/nb-git-credentials"
printf 'https://u:old@github.com\nhttps://u:keep@gitlab.com\n' >"$CREDS"
nb_store_credential "$CREDS" https://github.com/me/app new 2>/dev/null
eq $'https://u:keep@gitlab.com\nhttps://x-access-token:new@github.com' "$(cat "$CREDS")" "replaces the host's line, keeps the others"
eq 600 "$(stat -c %a "$CREDS")" "credentials file is private"
fails nb_store_credential "$CREDS" git@github.com:me/app.git tok

t "notebook: Procfile, tunnel address, settings"
printf '%s\n' 'redis_cache: redis-server config/redis_cache.conf' 'redis_queue: redis-server config/redis_queue.conf' \
	'web: bench serve  --port 8001' 'socketio: /usr/bin/node apps/frappe/socketio.js' 'watch: bench watch' \
	'schedule: bench schedule' 'worker: bench worker 1>> logs/worker.log 2>> logs/worker.error.log' >"$TMP/Procfile"
eq $'web: bench --site dev.localhost serve  --port 8001\nsocketio: /usr/bin/node apps/frappe/socketio.js\nwatch: bench watch\nschedule: bench schedule\nworker: bench worker 1>> logs/worker.log 2>> logs/worker.error.log' \
	"$(nb_procfile "$TMP/Procfile" dev.localhost 1)" "no Redis, web pinned to the site"
nb_procfile "$TMP/Procfile" dev.localhost 0 | grep -q '^watch:' && bad "--no-watch drops bench watch" || ok
printf '%s\n' 'INF Requesting new quick Tunnel on trycloudflare.com...' \
	'INF |  https://fancy-words-here-1234.trycloudflare.com  |' 'INF Registered tunnel connection' >"$TMP/tunnel.log"
eq https://fancy-words-here-1234.trycloudflare.com "$(nb_tunnel_url "$TMP/tunnel.log")" "address from the cloudflared log"
: >"$TMP/tunnel-empty.log"
nb_tunnel_url "$TMP/tunnel-empty.log" >/dev/null && bad "no address yet" || ok
NB_USER=frappe NB_BENCH=/home/frappe/b NB_SITE=s.localhost NB_STORE=/x NB_WATCH=0 nb_save_conf "$TMP/nb.conf"
eq 600 "$(stat -c %a "$TMP/nb.conf")" "settings file is private"
eq "frappe|/home/frappe/b|other.localhost|0" "$(NB_USER='' NB_BENCH='' NB_SITE=other.localhost NB_STORE='' NB_WATCH=''; nb_load_conf "$TMP/nb.conf"; echo "$NB_USER|$NB_BENCH|$NB_SITE|$NB_WATCH|$NB_STORE" | sed 's/|[^|]*$//')" "loaded, the environment wins"

t "notebook: generated install passwords"
(
	NB_HOME="$TMP/pwhome" NB_USER=$(id -un) NB_SITE=dev.localhost BENCH_NAME=frappe-bench
	unset DB_ROOT_PASSWORD ADMIN_PASSWORD
	# notebook.sh runs with errexit and pipefail; so must this (no password file yet).
	# (A separate shell: errexit does not apply inside a "cmd && ok || bad" list.)
	NB_HOME=$NB_HOME NB_USER=$NB_USER NB_SITE=$NB_SITE BENCH_NAME=$BENCH_NAME bash -c 'set -eo pipefail
		. "$1/lib/common.sh"; . "$1/lib/notebook.sh"; ensure_install_passwords; echo ok' _ "$ROOT" 2>/dev/null | grep -qx ok \
		&& ok || bad "fails under set -e with no password file"
	rm -rf "$NB_HOME"
	ensure_install_passwords 2>/dev/null
	pwf=$(nb_password_file)
	[[ ${#DB_ROOT_PASSWORD} -ge 16 && ${#ADMIN_PASSWORD} -ge 16 ]] && ok || bad "generated and exported"
	eq "$DB_ROOT_PASSWORD" "$(sed -n 's/^DB_ROOT_PASSWORD=//p' "$pwf")" "saved"
	eq 600 "$(stat -c %a "$pwf")" "password file is private"
	first=$ADMIN_PASSWORD
	unset DB_ROOT_PASSWORD ADMIN_PASSWORD
	ensure_install_passwords 2>/dev/null
	eq "$first" "$ADMIN_PASSWORD" "a re-run reuses the saved password"
	ADMIN_PASSWORD=from-secret DB_ROOT_PASSWORD=db-secret ensure_install_passwords 2>/dev/null
	eq "$first" "$(sed -n 's/^ADMIN_PASSWORD=//p' "$pwf")" "secrets win and the file is left alone"
	echo "PASS=$PASS FAIL=$FAIL" >"$TMP/pw-counts"
)
eval "$(cat "$TMP/pw-counts")"

t "notebook.sh argument handling"
fails bash "$ROOT/notebook.sh" bogus
fails bash "$ROOT/notebook.sh" app
fails bash "$ROOT/notebook.sh" up --app-url not-a-url
fails bash "$ROOT/notebook.sh" up --site 'bad site'
fails bash "$ROOT/notebook.sh" up --bench ../x
fails bash "$ROOT/notebook.sh" save --keep 0
fails bash "$ROOT/notebook.sh" up --app-url https://a/b --app-url https://a/c --app-branch main
out=$(bash "$ROOT/notebook.sh" --help); [[ "$out" == *autosave* && "$out" == *GIT_TOKEN* ]] && ok || bad "--help lists commands and secrets"

# The notebook itself: valid JSON, Python that compiles, and only commands notebook.sh knows.
t "notebooks/frappe-dev.ipynb"
python3 -I - "$ROOT/notebooks/frappe-dev.ipynb" "$ROOT/notebook.sh" <<'PY' && ok || bad "notebook check failed"
import ast, json, re, sys
nb = json.load(open(sys.argv[1]))
assert nb["nbformat"] == 4, "nbformat 4"
script = open(sys.argv[2]).read()
known = set(re.search(r'\n\tup\|install\|[^)]*\)', script).group(0).strip().rstrip(")").split("|"))
cmds = set()
for cell in nb["cells"]:
    src = "".join(cell["source"])
    assert cell["cell_type"] in ("markdown", "code"), cell["cell_type"]
    if cell["cell_type"] != "code":
        continue
    assert not cell.get("outputs"), "outputs are stripped"
    code = "\n".join(l for l in src.splitlines() if not l.lstrip().startswith(("!", "%")))
    ast.parse(code)
    cmds.update(re.findall(r'\bnb\(\s*"([a-z]+)"', src))
    cmds.update(re.findall(r'\bargs = \["([a-z]+)"', src))
unknown = cmds - known
assert not unknown, f"unknown notebook.sh commands: {unknown}"
assert {"up", "save", "app"} <= cmds, cmds
PY

# End-to-end against a fake bench: start/stop in the background, tunnel, app, save. The stub bench
# serves HTTP for `bench start`; cloudflared is a stub too. Normal user only (the scripts refuse root).
t "notebook.sh on a fake bench"
if [[ "$(id -u)" -eq 0 ]]; then
	echo "SKIP [$CURRENT] run as a normal user to test this (the scripts refuse root)" >&2
else
	mkdir -p "$TMP/nbbin"
	cat >"$TMP/nbbin/bench" <<'STUB'
#!/usr/bin/env bash
echo "bench $*" >>"$STUB_LOG"
# Like the development server exiting while an app is installed.
if [[ -n "${NB_KILL_ON_INSTALL:-}" && -f "$NB_KILL_ON_INSTALL" && "$1" != start ]]; then
	pid=$(cat "$NB_KILL_ON_INSTALL")
	{ kill -TERM -- "-$pid" || kill -TERM "$pid"; } 2>/dev/null && sleep 1
fi
case "$1" in
	start)
		# Serve something on the web port, like `bench serve` would.
		port=$(python3 -c 'import json; print(json.load(open("sites/common_site_config.json"))["webserver_port"])')
		exec python3 -m http.server --bind 127.0.0.1 "$port" ;;
	setup) [[ "$2" == procfile ]] && printf 'web: bench serve --port 8000\nwatch: bench watch\n' >Procfile; exit 0 ;;
esac
exec "$STUB_INNER" "$@"
STUB
	printf '#!/usr/bin/env bash\necho "INF |  https://stub-tunnel-1.trycloudflare.com  |"\nexec sleep 300\n' >"$TMP/nbbin/cloudflared"
	printf '#!/bin/sh\nexit 0\n' >"$TMP/nbbin/mariadb-admin"
	chmod +x "$TMP/nbbin"/*
	NBB="$TMP/nbhome/frappe-bench"
	mkbench "$NBB" dev.localhost
	NBPORT=$((20000 + RANDOM % 20000))
	echo "{\"webserver_port\": $NBPORT}" >"$NBB/sites/common_site_config.json"
	printf 'redis_cache: redis-server config/redis_cache.conf\nweb: bench serve --port %s\nwatch: bench watch\n' "$NBPORT" >"$NBB/Procfile"
	nbs() { PATH="$TMP/nbbin:$TMP/bin:$PATH" STUB_LOG="$TMP/nb-bench.log" STUB_INNER="$TMP/bench-sites-stub" FSS_GUARD=0 \
		FSS_NB_HOME="$TMP/nbhome" FSS_NB_PLATFORM=generic FSS_NB_STORE="$TMP/nb-snaps" FSS_NB_DB_SNAPSHOT=0 \
		FSS_NB_START_TIMEOUT=20 bash "$ROOT/notebook.sh" "$@" </dev/null 2>&1; }
	mkdir -p "$TMP/nb-snaps"
	: >"$TMP/nb-bench.log"

	out=$(nbs start --no-watch); rc=$?
	eq 0 "$rc" "start: exit status ($out)"
	[[ "$out" == *"answers at http://127.0.0.1:$NBPORT"* ]] && ok || bad "start waits for the site: $out"
	grep -q "^bench start --procfile $NBB/.notebook/Procfile" "$TMP/nb-bench.log" && ok || bad "bench start with the notebook Procfile: $(cat "$TMP/nb-bench.log")"
	eq "web: bench --site dev.localhost serve --port $NBPORT" "$(cat "$NBB/.notebook/Procfile")" "Procfile: no Redis, no watch, site pinned"
	out=$(nbs start); [[ "$out" == *"already running"* ]] && ok || bad "second start: $out"

	out=$(nbs tunnel); rc=$?
	eq 0 "$rc" "tunnel: exit status ($out)"
	[[ "$out" == *"https://stub-tunnel-1.trycloudflare.com"* ]] && ok || bad "tunnel prints the address: $out"
	grep -qx 'bench --site dev.localhost set-config host_name https://stub-tunnel-1.trycloudflare.com' "$TMP/nb-bench.log" && ok || bad "host_name set to the tunnel"
	out=$(nbs status)
	[[ "$out" == *"Running"*"yes"* && "$out" == *"stub-tunnel-1"* ]] && ok || bad "status: $out"

	: >"$TMP/nb-bench.log"
	out=$(nbs app --app-url "$APPREPO" --app-branch main); rc=$?
	eq 0 "$rc" "app: exit status ($out)"
	grep -qx "bench get-app --branch main $APPREPO" "$TMP/nb-bench.log" && ok || bad "app: get-app through manage-sites.sh: $(cat "$TMP/nb-bench.log")"
	grep -qx 'bench --site dev.localhost install-app my_app' "$TMP/nb-bench.log" && ok || bad "app: installed on the site"
	eq 1 "$(grep -c '^bench start' "$TMP/nb-bench.log")" "app: the running bench was restarted"
	: >"$TMP/nb-bench.log"
	out=$(NB_KILL_ON_INSTALL="$NBB/.notebook/bench.pid" nbs app --app-url "$APPREPO" --app-branch main); rc=$?
	eq 0 "$rc" "app, server died meanwhile: exit status ($out)"
	[[ "$out" == *"stopped while the app was installed"* ]] && ok || bad "app: says the bench had stopped: $out"
	eq 1 "$(grep -c '^bench start' "$TMP/nb-bench.log")" "app: a bench that died during the install is started again"
	out=$(nbs status); [[ "$out" == *"Running"*"yes"* ]] && ok || bad "app: running again afterwards: $out"

	# A token (in the URL or GIT_TOKEN) goes to git's credential store and never into a log.
	out=$(GIT_TOKEN=nb-secret-tok nbs app --app-url https://127.0.0.1:9/owner/private_app); rc=$?
	[[ $rc -ne 0 ]] && ok || bad "unreachable private repo fails"
	grep -qx 'https://git:nb-secret-tok@127.0.0.1' "$TMP/nbhome/.git-credentials" && ok || bad "token stored: $(cat "$TMP/nbhome/.git-credentials" 2>&1)"
	grep -rq nb-secret-tok "$FSS_LOG_DIR" "$TMP/nbhome/frappe-setup-logs" 2>/dev/null && bad "token leaked into a log" || ok
	[[ "$out" == *nb-secret-tok* ]] && bad "token printed" || ok
	out=$(nbs app --app-url https://x-access-token:url-tok-2@127.0.0.1:9/owner/other_app); rc=$?
	grep -q 'url-tok-2@127.0.0.1' "$TMP/nbhome/.git-credentials" && ok || bad "token from the URL stored"
	[[ "$out" == *url-tok-2* ]] && bad "URL token printed: $out" || ok
	grep -rq url-tok-2 "$FSS_LOG_DIR" 2>/dev/null && bad "URL token in the log" || ok

	out=$(nbs save --keep 1); rc=$?
	eq 0 "$rc" "save: exit status ($out)"
	snap=$(find "$TMP/nb-snaps" -name 'frappe-frappe-bench-*.tar.gz' | head -1)
	[[ -n "$snap" ]] && ok || bad "save wrote a snapshot: $out"
	grep -qx 'bench --site all backup' "$TMP/nb-bench.log" && ok || bad "save: SQL dumps first"
	listing=$(tar -tzf "$snap")
	grep -qx 'frappe-notebook.manifest' <<<"$listing" && ok || bad "snapshot has a manifest"
	grep -q 'frappe-bench/apps/my_app/' <<<"$listing" && ok || bad "snapshot has the custom app"
	grep -q '\.git-credentials\|frappe-bench/\.notebook' <<<"$listing" && bad "snapshot leaves out tokens and run files" || ok
	eq "db=none" "$(tar -xzf "$snap" -O frappe-notebook.manifest | grep '^db=')" "manifest says no database"
	sleep 1
	nbs save --keep 1 --no-sql >/dev/null
	eq 1 "$(find "$TMP/nb-snaps" -name 'frappe-frappe-bench-*.tar.gz' | grep -c .)" "--keep 1 prunes the older snapshot"
	[[ -f "$snap" ]] && bad "the older snapshot is gone" || ok
	snap=$(find "$TMP/nb-snaps" -name 'frappe-frappe-bench-*.tar.gz' | head -1)

	out=$(nbs restore --from "$snap"); rc=$?
	[[ $rc -ne 0 && "$out" == *"--force"* ]] && ok || bad "restore over an existing bench needs --force: $out"

	out=$(nbs stop); rc=$?
	eq 0 "$rc" "stop: exit status"
	[[ -e "$NBB/.notebook/bench.pid" ]] && bad "bench pid file left" || ok
	nb_http_ok "http://127.0.0.1:$NBPORT/" && bad "the web server still answers" || ok
	nbs tunnel --stop >/dev/null
	[[ -e "$NBB/.notebook/tunnel.pid" ]] && bad "tunnel pid file left" || ok
	rm -rf "$NBB"
fi

# --------------------------------------------------------------------------
t "multibench: ports and names between benches"
# Last block: it replaces a few helpers (bench, run, bc_port_in_use, bench_is_production) with stubs.
{
	# Benches under $HOME; nothing else listens; "production" is decided by a marker file.
	mkb() { # mkb <dir> <web> <socketio> <queue> <cache> [site...]
		local d=$1 w=$2 so=$3 q=$4 c=$5 s; shift 5
		mkdir -p "$d/apps/frappe" "$d/sites" "$d/config"
		printf '{"webserver_port": %s, "socketio_port": %s, "file_watcher_port": 6787, "redis_queue": "redis://127.0.0.1:%s", "redis_cache": "redis://127.0.0.1:%s"}\n' "$w" "$so" "$q" "$c" >"$d/sites/common_site_config.json"
		for s in "$@"; do mkdir -p "$d/sites/$s"; echo '{}' >"$d/sites/$s/site_config.json"; done
	}
	bench_is_production() { [[ -e "$1/.prod" ]]; }
	# Only the test's benches, not real ones in /home/*.
	find_benches() { local d; for d in "$HOME"/*; do is_bench_dir "$d" && printf '%s\n' "$d"; done; return 0; }
	LISTEN=" "
	bc_port_in_use() { [[ "$LISTEN" == *" $1 "* ]]; }
	bench() { echo "$*" >>"$TMP/mb-bench.log"; }
	run() { "$@"; }

	A=$HOME/mb-a B=$HOME/mb-b
	mkb "$A" 8000 9000 11000 13000 erp.example.com
	mkb "$B" 8000 9000 11000 13000
	ensure_free_bench_ports "$B" 2>/dev/null
	MBF=$(bc_common_file "$B")
	eq 8001 "$(bc_get "$MBF" webserver_port)" "web port moved past bench A"
	eq 9001 "$(bc_get "$MBF" socketio_port)" "socket.io port moved"
	eq 6788 "$(bc_get "$MBF" file_watcher_port)" "file watcher moved"
	eq redis://127.0.0.1:11001 "$(bc_get "$MBF" redis_queue)" "redis queue moved"
	eq redis://127.0.0.1:13001 "$(bc_get "$MBF" redis_cache)" "redis cache moved"
	grep -qx 'setup redis' "$TMP/mb-bench.log" && ok || bad "redis config regenerated"

	# Nothing to change: no bench calls.
	: >"$TMP/mb-bench.log"
	ensure_free_bench_ports "$B" 2>/dev/null
	[[ -s "$TMP/mb-bench.log" ]] && bad "second run changes nothing" || ok

	# Another program on the next port is skipped too, and a production bench's nginx port counts.
	C=$HOME/mb-c
	mkb "$C" 8001 9002 11002 13002
	LISTEN=" 8002 "
	touch "$A/.prod"; printf 'server {\n\tlisten 8003;\n\tlisten 80;\n}\n' >"$A/config/nginx.conf"
	ensure_free_bench_ports "$C" 2>/dev/null
	eq 8004 "$(bc_get "$(bc_common_file "$C")" webserver_port)" "skips B (8001), a listener (8002) and A's nginx (8003)"
	eq "80 8003" "$(mb_nginx_ports "$A" | tr '\n' ' ' | sed 's/ $//')" "nginx ports of A"
	LISTEN=" "

	# Host names: a production bench's sites and custom domains are taken.
	echo '{"domains": ["shop.example.com", {"domain": "x.example.com"}]}' >"$A/sites/erp.example.com/site_config.json"
	eq "$A" "$(mb_name_owner "$B" erp.example.com)" "site name served by A"
	eq "$A" "$(mb_name_owner "$B" SHOP.example.com)" "custom domain served by A (any case)"
	eq "$A" "$(mb_name_owner "$B" x.example.com)" "domain given as an object"
	mb_name_owner "$B" new.example.com >/dev/null && bad "new name is free" || ok
	mb_name_owner "$A" erp.example.com >/dev/null && bad "a bench does not clash with itself" || ok
	fails valid_site_name_on_server erp.example.com "$B"
	valid_site_name_on_server new.example.com "$B" >/dev/null && ok || bad "free name accepted"
	rm "$A/.prod"
	mb_name_owner "$B" erp.example.com >/dev/null && bad "development benches do not serve names" || ok
	touch "$A/.prod"
	eq "$A" "$(mb_port80_owner "$B")" "A has port 80"

	# Sites served by port: a site on a port another bench uses gets a free one.
	touch "$B/.prod"
	mkdir -p "$B/sites/two.example.com"; echo '{}' >"$B/sites/two.example.com/site_config.json"
	printf 'upstream x {}\nserver {\n\tlisten 80;\n\tserver_name\n\t\tone;\n\tlocation / { proxy_set_header X-Frappe-Site-Name one; }\n}\nserver {\n\tlisten 8003;\n\tlisten [::]:8003;\n\tlocation / { proxy_set_header X-Frappe-Site-Name two.example.com; }\n}\n' >"$B/config/nginx.conf"
	eq "80 one|8003 two.example.com" "$(mb_nginx_site_ports "$B/config/nginx.conf" | paste -sd'|')" "site ports read from nginx.conf"
	fix_nginx_port_clashes "$B" 2>/dev/null && ok || bad "a clash was fixed"
	eq 8005 "$(bc_get "$(bc_site_file "$B" two.example.com)" nginx_port)" "two.example.com moved off A's 8003 (8004 is C's web port)"
	echo '{"webserver_port": 8001, "dns_multitenant": true}' >"$B/sites/common_site_config.json"
	fix_nginx_port_clashes "$B" 2>/dev/null && bad "DNS multitenant benches are left alone" || ok
}

# --------------------------------------------------------------------------
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
