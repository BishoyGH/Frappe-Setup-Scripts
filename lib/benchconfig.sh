#!/usr/bin/env bash
# shellcheck shell=bash
# Bench settings (sites/common_site_config.json and sites/<site>/site_config.json):
# the catalog of settings bench-config.sh knows, reading and writing the JSON files, value validation,
# and what has to happen (cache clear, restart, nginx/supervisor reload) after a change.

[[ -n "${_FSS_BENCHCONFIG_LOADED:-}" ]] && return 0
_FSS_BENCHCONFIG_LOADED=1

# Settings bench-config.sh knows, grouped for the menu. A "#Title" entry starts a group.
# key|type|apply|scope|default|description
#   type   flag (stored as 1/0), bool (stored as true/false), int:MIN:MAX, port, redis, url, host,
#          email, path, enum:A/B/.., list (comma separated or a JSON array), json (object or array),
#          secret (typed hidden, never shown), text
#   apply  none, cache (clear cache + restart), restart, procfile (dev Procfile + production reload),
#          reload (production nginx + supervisor regenerated)
#   scope  bench (common_site_config.json only), site (site_config.json only) or any
# Source: https://docs.frappe.io/framework/user/en/basics/site_config, plus http_timeout, which bench
# uses for gunicorn.
BENCH_CONFIG_CATALOG=(
	"#General"
	"developer_mode|flag|cache|any|0|Developer mode: edit DocTypes, full tracebacks (keep off on live servers)"
	"maintenance_mode|flag|none|any|0|Maintenance mode: only Administrator can use the site"
	"pause_scheduler|flag|none|any|0|Pause scheduled jobs (they resume when turned off)"
	"disable_scheduler|flag|none|any|0|Turn the scheduler off"
	"server_script_enabled|flag|none|any|0|Allow Server Scripts and API scripts"
	"host_name|url|none|any||Public URL used in emails, prints and background jobs (https://erp.example.com)"
	"skip_setup_wizard|flag|none|any|0|Skip the setup wizard on new sites"
	"allow_tests|flag|none|any|0|Allow bench run-tests on this site"
	"install_apps|list|none|any||Apps installed on new sites and on reinstall and restore"
	"admin_password|secret|none|any||Administrator password used for new sites"
	"#Outgoing email"
	"mute_emails|flag|none|any|0|Do not send any email (test and staging sites)"
	"mail_server|host|restart|any||SMTP server (smtp.example.com)"
	"mail_port|int:1:65535|restart|any||SMTP port (587 for TLS, 465 for SSL)"
	"use_tls|flag|restart|any|0|Connect to the SMTP server with STARTTLS"
	"use_ssl|flag|restart|any|0|Connect to the SMTP server with SSL"
	"mail_login|text|restart|any||SMTP login"
	"mail_password|secret|restart|any||SMTP password"
	"auto_email_id|email|none|any||Default sender address"
	"email_sender_name|text|none|any||Default sender name"
	"always_use_account_email_id_as_sender|flag|none|any|0|Always send from the Email Account's address"
	"always_use_account_name_as_sender_name|flag|none|any|0|Always use the Email Account's name as sender name"
	"error_report_email|email|none|any||Where error reports are sent"
	"pop_timeout|int:1:600|none|any||Seconds before a POP/IMAP connection times out"
	"#Security and sessions"
	"deny_multiple_sessions|flag|none|any|0|Log a user out of other sessions when they log in again"
	"deny_multiple_logins|flag|none|any|0|Refuse a second login while a session is open"
	"allow_cors|list|restart|any||Origins allowed to call the API from a browser (* for any; avoid on live servers)"
	"allowed_referrers|list|restart|any||Domains whose requests may skip the CSRF check"
	"ignore_csrf|flag|restart|any|0|Turn off CSRF protection (unsafe, for tests only)"
	"rate_limit|json|restart|any||Request rate limit, as JSON: {\"limit\": 600, \"window\": 3600}"
	"encryption_key|secret|restart|site||Key that encrypts stored passwords (changing it makes them unreadable)"
	"backup_encryption_key|secret|none|any||Key that encrypts backups"
	"#Website, uploads and data"
	"disable_website_cache|flag|none|any|0|Do not cache website pages"
	"disable_global_search|flag|none|any|0|Turn off global search indexing"
	"disable_session_cache|flag|none|any|0|Do not cache sessions"
	"disable_async|flag|none|any|0|Turn off realtime updates in the browser (socket.io)"
	"max_file_size|int:1:10737418240|restart|any|10485760|Largest upload in bytes (default 10 MiB)"
	"max_reports_per_user|int:1:1000|none|any|3|Auto Email Reports each user may have"
	"data_import_batch_size|int:1:100000|none|any||Rows per batch in Data Import"
	"keep_backups_for_hours|int:1:8760|none|any|24|Hours before downloadable backup files are deleted"
	"robots_txt|path|none|any||robots.txt file served at /robots.txt"
	"app_include_js|list|cache|any||Extra JavaScript URLs loaded in the desk (/app)"
	"app_include_css|list|cache|any||Extra stylesheet URLs loaded in the desk (/app)"
	"google_analytics_id|text|none|any||Google Analytics ID for the website"
	"disable_transaction_log|flag|none|any|0|ERPNext: skip Transaction Log entries for invoices and payments"
	"#Workers and performance"
	"background_workers|int:1:32|reload|bench|1|Background worker processes per queue (production)"
	"gunicorn_workers|int:1:64|reload|bench||Web worker processes (production; bench picks 2 x CPUs + 1)"
	"gunicorn_max_requests|int:0:1000000|reload|bench|5000|Requests before a web worker is replaced (0 = never)"
	"http_timeout|int:30:3600|reload|bench|120|Seconds before a web request is stopped (production)"
	"workers|json|reload|bench||Extra worker queues, as JSON: {\"long_reports\": {\"timeout\": 3000, \"background_workers\": 2}}"
	"scheduler_tick_interval|int:1:3600|restart|bench|60|Seconds between scheduler runs"
	"#Ports and web server"
	"webserver_port|port|procfile|bench|8000|Port of the web server (bench serve / gunicorn)"
	"socketio_port|port|procfile|bench|9000|Port of the realtime (socket.io) server"
	"file_watcher_port|port|procfile|bench|6787|Port of the asset file watcher (development)"
	"http_port|int:1:65535|none|any||Public HTTP port when it is not 80 (used in links)"
	"socketio_backend|enum:node/python|reload|bench|node|Realtime server: node, or python (newer Frappe)"
	"serve_default_site|bool|reload|bench|true|nginx serves the default site for unknown host names"
	"dns_multitenant|bool|reload|bench|false|Serve sites by domain name (needed for several sites and HTTPS)"
	"#Redis"
	"redis_cache|redis|restart|bench||Redis used for the cache"
	"redis_queue|redis|restart|bench||Redis used for background jobs"
	"redis_socketio|redis|restart|bench||Redis used for realtime events (older benches)"
	"redis_cache_sentinel_enabled|flag|restart|bench|0|Reach the cache Redis through Sentinel"
	"redis_cache_sentinels|list|restart|bench||Sentinels for the cache, host:port, comma separated"
	"redis_cache_sentinel_password|secret|restart|bench||Password of the cache Sentinels"
	"redis_cache_master_service|text|restart|bench||Sentinel master name for the cache"
	"redis_cache_master_password|secret|restart|bench||Password of the cache Redis master"
	"redis_queue_sentinel_enabled|flag|restart|bench|0|Reach the queue Redis through Sentinel"
	"redis_queue_sentinels|list|restart|bench||Sentinels for the queue, host:port, comma separated"
	"redis_queue_sentinel_password|secret|restart|bench||Password of the queue Sentinels"
	"redis_queue_master_service|text|restart|bench||Sentinel master name for the queue"
	"redis_queue_master_password|secret|restart|bench||Password of the queue Redis master"
	"#Database"
	"db_host|host|restart|any||Database server when it is not on this machine"
	"db_port|int:1:65535|restart|any||Database port (MariaDB 3306, PostgreSQL 5432)"
	"db_socket|path|restart|any||Database Unix socket instead of host and port"
	"db_type|enum:mariadb/postgres|restart|site|mariadb|Database engine (set when the site is created)"
	"db_name|text|restart|site||Database name (set when the site is created)"
	"db_user|text|restart|site||Database user, when it differs from db_name (Frappe 16+)"
	"db_password|secret|restart|site||Database password of the site"
	"db_ssl_ca|path|restart|any||CA file for TLS to the database (set all three db_ssl_ keys)"
	"db_ssl_cert|path|restart|any||Client certificate for TLS to the database"
	"db_ssl_key|path|restart|any||Client key for TLS to the database"
	"rds_db|flag|none|any|0|Database server is managed (RDS): grant limited privileges to new sites"
	"local_infile|flag|restart|any|0|Allow LOAD DATA LOCAL INFILE"
	"root_login|text|none|any|root|Database admin user used to create sites"
	"root_password|secret|none|any||Database admin password used to create sites"
	"#Read replica"
	"read_from_replica|flag|restart|any|0|Send read-only queries (reports) to a replica"
	"replica_host|host|restart|any||Replica database server"
	"different_credentials_for_replica|flag|restart|any|0|The replica uses its own database name and password"
	"replica_db_name|text|restart|any||Replica database name"
	"replica_db_password|secret|restart|any||Replica database password"
	"#Logging and debugging"
	"logging|int:0:2|restart|any|0|Debug logging: 1 = basic, 2 = every query"
	"enable_frappe_logger|flag|restart|any|0|Log every request to sites/<site>/logs/frappe.web.log"
	"monitor|flag|restart|any|0|Log every request and job to logs/monitor.json.log"
	"disable_error_snapshot|flag|none|any|0|Do not save error snapshots"
	"#Bench"
	"restart_supervisor_on_update|flag|none|bench|0|Restart supervisor after bench update"
	"restart_systemd_on_update|flag|none|bench|0|Restart systemd services after bench update"
	"release_bench|flag|none|bench|0|This bench only builds releases"
	"live_reload|flag|none|bench|0|Reload the desk when assets are rebuilt (development)"
	"frappe_user|text|none|bench||Linux user that owns the bench"
	"extra_config|list|restart|any||Python hooks whose result is merged into the config (app.module.function)"
)

# Index the catalog once: BC_INFO[key]="type|apply|scope|default|description".
declare -gA BC_INFO=() BC_GROUP_OF=()
BC_KEYS=() BC_GROUPS=()
_bc_index() {
	local e g='' k
	for e in "${BENCH_CONFIG_CATALOG[@]}"; do
		if [[ "$e" == '#'* ]]; then g=${e#\#}; BC_GROUPS+=("$g"); continue; fi
		k=${e%%|*}
		BC_INFO[$k]=${e#*|}
		BC_GROUP_OF[$k]=$g
		BC_KEYS+=("$k")
	done
}
_bc_index

_bc_field() { # _bc_field <key> <index 2-6>
	[[ -n "${BC_INFO[$1]+set}" ]] || return 1
	local -a f=()
	IFS='|' read -r -a f <<<"${BC_INFO[$1]}"
	printf '%s\n' "${f[$(($2 - 2))]:-}"
}
bc_known()   { [[ -n "${BC_INFO[$1]+set}" ]]; }
bc_type()    { _bc_field "$1" 2 || bc_guess_type "${2:-}"; }
bc_apply()   { _bc_field "$1" 3 || echo restart; }
bc_scope()   { _bc_field "$1" 4 || echo any; }
bc_default() { _bc_field "$1" 5 || true; }
bc_desc()    { _bc_field "$1" 6 || echo "(not a setting this script knows)"; }
bc_group()   { printf '%s\n' "${BC_GROUP_OF[$1]:-Other}"; }
bc_keys()    { printf '%s\n' "${BC_KEYS[@]}"; }
bc_groups()  { printf '%s\n' "${BC_GROUPS[@]}"; }
bc_group_keys() { local k; for k in "${BC_KEYS[@]}"; do [[ "${BC_GROUP_OF[$k]}" == "$1" ]] && echo "$k"; done; return 0; }
# bc_in_scope <key> <site-or-empty>: whether the key can be set in that file.
bc_in_scope() {
	case "$(bc_scope "$1")" in
		bench) [[ -z "$2" ]] ;;
		site) [[ -n "$2" ]] ;;
		*) return 0 ;;
	esac
}

# bc_guess_type <value>: type for a key that is not in the catalog.
bc_guess_type() {
	if [[ "$1" =~ ^-?[0-9]+$ ]]; then echo int
	elif [[ "${1,,}" == true || "${1,,}" == false ]]; then echo bool
	elif [[ "$1" == '['* || "$1" == '{'* ]]; then echo json
	else echo text
	fi
}

bc_common_file() { printf '%s/sites/common_site_config.json\n' "$1"; }
bc_site_file() { printf '%s/sites/%s/site_config.json\n' "$1" "$2"; }

# Keys whose values are never printed.
bc_is_secret() {
	local type
	type=$(bc_type "$1" x)
	[[ "$type" == secret ]] || { [[ "$type" != path && "${1,,}" =~ (pass|secret|token|_key$|private|signature) ]]; }
}

# bc_read <file>: "key<TAB>value" for every top-level key. Strings are printed as they are, other
# values as JSON (1, true, [..]); newlines and tabs in values are escaped.
bc_read() {
	[[ -f "$1" ]] || return 0
	python3 -I - "$1" <<'PY'
import json, sys
try:
    with open(sys.argv[1]) as f:
        data = json.load(f)
except ValueError as e:
    sys.exit("cannot parse %s: %s" % (sys.argv[1], e))
for k, v in data.items():
    s = v if isinstance(v, str) else json.dumps(v)
    print("%s\t%s" % (k, s.replace("\\", "\\\\").replace("\t", "\\t").replace("\n", "\\n")))
PY
}

# bc_cache <file>: read a file once so that bc_get (also in subshells) does not start python each time.
# bc_write refreshes it.
declare -gA _BC_CACHE=()
bc_cache() { _BC_CACHE[$1]=$(bc_read "$1"); }

# bc_get <file> <key>: the value as bc_read prints it; returns 1 when the key is not set.
bc_get() {
	local k v data
	if [[ -n "${_BC_CACHE[$1]+set}" ]]; then data=${_BC_CACHE[$1]}; else data=$(bc_read "$1"); fi
	while IFS=$'\t' read -r k v; do
		[[ "$k" == "$2" ]] && { printf '%s\n' "$v"; return 0; }
	done <<<"$data"
	return 1
}

# bc_effective <bench> <key> [site]: "<where><TAB><value>", where is site, bench or default.
bc_effective() {
	local bench=$1 key=$2 site=${3:-} v
	if [[ -n "$site" ]] && v=$(bc_get "$(bc_site_file "$bench" "$site")" "$key"); then printf 'site\t%s\n' "$v"; return; fi
	if v=$(bc_get "$(bc_common_file "$bench")" "$key"); then printf 'bench\t%s\n' "$v"; return; fi
	printf 'default\t%s\n' "$(bc_default "$key")"
}

# bc_display <key> <value>: how a value is shown to people.
bc_display() {
	local key=$1 v=$2 type
	bc_is_secret "$key" && [[ -n "$v" ]] && { echo '(hidden)'; return; }
	type=$(bc_type "$key" "$v")
	case "$type" in
		flag|bool)
			case "${v,,}" in 1|true) echo on ;; ''|0|false|null) echo off ;; *) echo "$v" ;; esac ;;
		*) echo "${v:-(not set)}" ;;
	esac
}

# bc_write <file> <key> <json-value|--delete>: change one key, keeping the others and the file's mode.
bc_write() {
	python3 -I - "$@" <<'PY'
import json, os, sys, tempfile
path, key, value = sys.argv[1:4]
data = {}
if os.path.exists(path):
    with open(path) as f:
        text = f.read().strip()
    data = json.loads(text) if text else {}
if value == "--delete":
    data.pop(key, None)
else:
    data[key] = json.loads(value)
d = os.path.dirname(path) or "."
fd, tmp = tempfile.mkstemp(dir=d, prefix=".config-")
with os.fdopen(fd, "w") as f:
    json.dump(data, f, indent=1, sort_keys=True)
    f.write("\n")
if os.path.exists(path):
    os.chmod(tmp, os.stat(path).st_mode & 0o7777)
else:
    os.chmod(tmp, 0o644)
os.replace(tmp, path)
PY
	local rc=$?
	if [[ -n "${_BC_CACHE[$1]+set}" ]]; then bc_cache "$1"; fi
	return "$rc"
}

# bc_to_json <key> <value>: the JSON stored for a validated value (flags 1/0, bools true/false).
bc_to_json() {
	local key=$1 v=$2 type
	type=$(bc_type "$key" "$v")
	case "$type" in
		flag) case "${v,,}" in 1|on|true|yes|y) echo 1 ;; *) echo 0 ;; esac ;;
		bool) case "${v,,}" in 1|on|true|yes|y) echo true ;; *) echo false ;; esac ;;
		int*|port) echo "$((10#$v))" ;;
		list|json) bc_json_value "$type" "$v" ;;
		*) python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$v" ;;
	esac
}

# bc_json_value <list|json> <text>: print the JSON to store, or the reason it is not valid (exit 1).
#   list: a JSON array, or values separated by commas ("*" alone stays the string "*", as allow_cors wants)
#   json: a JSON object or array
bc_json_value() {
	python3 -I - "$1" "$2" <<'PY'
import json, sys
kind, text = sys.argv[1], sys.argv[2].strip()
def fail(msg):
    print(msg)
    sys.exit(1)
if kind == "json" or text.startswith("["):
    try:
        v = json.loads(text)
    except ValueError as e:
        fail("Not valid JSON (%s)." % e)
    if kind == "json" and not isinstance(v, (dict, list)):
        fail("Use a JSON object {...} or array [...].")
    if kind == "list" and not isinstance(v, list):
        fail("Use values separated by commas, or a JSON array.")
else:
    v = [p.strip() for p in text.split(",") if p.strip()]
    if not v:
        fail("Give at least one value (remove the setting to clear it).")
    if v == ["*"]:
        v = "*"
print(json.dumps(v))
PY
}

# --------------------------------------------------------------------------
# Validation: validators print a reason and return 1 (same contract as lib/ui.sh).
# --------------------------------------------------------------------------
valid_config_key() {
	[[ "$1" =~ ^[a-z_][a-z0-9_]{0,63}$ ]] || { echo "Use lowercase letters, digits and underscores, like background_workers."; return 1; }
}

valid_flag_value() {
	case "${1,,}" in 1|0|on|off|true|false|yes|no|y|n) return 0 ;; esac
	echo "Use on or off."; return 1
}

valid_int_range() { # valid_int_range <value> <min> <max>
	[[ "$1" =~ ^[0-9]+$ ]] || { echo "Use a whole number."; return 1; }
	((10#$1 >= $2 && 10#$1 <= $3)) || { echo "Use a number from $2 to $3."; return 1; }
}

valid_redis_url() {
	[[ "$1" =~ ^rediss?://([^@/]+@)?[A-Za-z0-9._-]+(:[0-9]{1,5})?(/[0-9]{1,2})?$ ]] \
		|| { echo "Use a Redis URL like redis://127.0.0.1:13000 (or rediss://host:port/0)."; return 1; }
}

# valid_db_host <host>: a host name or an IPv4/IPv6 address.
valid_db_host() {
	[[ "$1" =~ ^[0-9a-fA-F:]+$ && "$1" == *:* ]] && return 0
	valid_hostname_like "$1"
}

valid_http_url() {
	[[ "$1" =~ ^https?://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?/?$ ]] \
		|| { echo "Use a URL like https://erp.example.com (scheme and host name, no path)."; return 1; }
}

# bc_port_in_use <port>: 0 when something listens on the port.
bc_port_in_use() {
	if command -v ss >/dev/null 2>&1; then
		[[ -n "$(ss -Hltn "sport = :$1" 2>/dev/null)" ]]
	else
		(exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null
	fi
}

# bc_bench_ports <bench>: "port<TAB>what" for the ports the bench uses (web, socket.io, its Redis).
bc_bench_ports() {
	local bench=$1 f k v
	f=$(bc_common_file "$bench")
	printf '%s\twebserver_port\n' "$(bc_get "$f" webserver_port || echo 8000)"
	printf '%s\tsocketio_port\n' "$(bc_get "$f" socketio_port || echo 9000)"
	printf '%s\tfile_watcher_port\n' "$(bc_get "$f" file_watcher_port || echo 6787)"
	for k in redis_cache redis_queue redis_socketio; do
		v=$(bc_get "$f" "$k" || true)
		[[ "$v" =~ ://(127\.0\.0\.1|localhost):([0-9]+) ]] && printf '%s\t%s\n' "${BASH_REMATCH[2]}" "$k"
	done
	return 0
}

# valid_bench_port <port> <bench> <key>: a free port that no other setting of this bench (or of the
# other benches on this machine) uses. The key's own current port counts as free.
valid_bench_port() {
	local p=$1 bench=$2 key=$3 cur other port what
	valid_int_range "$p" 1024 65535 || return 1
	p=$((10#$p))
	while IFS=$'\t' read -r port what; do
		[[ "$what" == "$key" ]] && { cur=$port; continue; }
		[[ "$port" == "$p" ]] && { echo "Port $p is already used by $what of this bench."; return 1; }
	done < <(bc_bench_ports "$bench")
	[[ "$p" == "${cur:-}" ]] && return 0
	while IFS= read -r other; do
		[[ -z "$other" || "$other" == "$bench" ]] && continue
		while IFS=$'\t' read -r port what; do
			[[ "$port" == "$p" ]] && { echo "Port $p is used by $what of the bench in $other."; return 1; }
		done < <(bc_bench_ports "$other")
	done < <(find_benches)
	if bc_port_in_use "$p"; then echo "Something is already listening on port $p."; return 1; fi
	return 0
}

# bc_validate <bench> <key> <value>: check a value for a key.
bc_validate() {
	local bench=$1 key=$2 v=$3 type
	type=$(bc_type "$key" "$v")
	case "$type" in
		flag|bool) valid_flag_value "$v" ;;
		int:*) local r=${type#int:}; valid_int_range "$v" "${r%%:*}" "${r#*:}" ;;
		int) [[ "$v" =~ ^-?[0-9]+$ ]] || { echo "Use a whole number."; return 1; } ;;
		port) valid_bench_port "$v" "$bench" "$key" ;;
		redis) valid_redis_url "$v" ;;
		url) valid_http_url "$v" ;;
		host) valid_db_host "$v" ;;
		email) valid_email "$v" ;;
		path) [[ "$v" == /* ]] || { echo "Use an absolute path, like /etc/ssl/certs/ca.pem."; return 1; }
			[[ -e "$v" ]] || warn "$v does not exist (yet)." ;;
		enum:*) [[ "/${type#enum:}/" == *"/$v/"* ]] || { echo "Use one of: ${type#enum:}" | tr '/' ' '; return 1; } ;;
		list|json) local m; m=$(bc_json_value "$type" "$v") || { echo "$m"; return 1; } ;;
		*) [[ -n "$v" ]] || { echo "A value is required (use unset to remove a setting)."; return 1; } ;;
	esac
}
