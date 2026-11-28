#!/usr/bin/env bash
# shellcheck shell=bash
# Bench settings (sites/common_site_config.json and sites/<site>/site_config.json):
# the catalog of settings bench-config.sh knows, reading and writing the JSON files, value validation,
# and what has to happen (cache clear, restart, nginx/supervisor reload) after a change.

[[ -n "${_FSS_BENCHCONFIG_LOADED:-}" ]] && return 0
_FSS_BENCHCONFIG_LOADED=1

# key|type|apply|scope|default|description
#   type   flag (stored as 1/0), bool (stored as true/false), int:MIN:MAX, port, redis, url, text
#   apply  none, cache (clear cache + restart), restart, procfile (dev Procfile + production reload),
#          reload (production nginx + supervisor regenerated)
#   scope  bench (common_site_config.json only) or any (also per site, in site_config.json)
BENCH_CONFIG_CATALOG=(
	"developer_mode|flag|cache|any|0|Developer mode: edit DocTypes, full tracebacks (keep off on live servers)"
	"maintenance_mode|flag|none|any|0|Maintenance mode: only Administrator can use the site"
	"pause_scheduler|flag|none|any|0|Pause scheduled jobs"
	"server_script_enabled|flag|none|any|0|Allow Server Scripts and API scripts"
	"disable_website_cache|flag|none|any|0|Do not cache website pages"
	"allow_tests|flag|none|any|0|Allow bench run-tests on this site"
	"host_name|url|none|any||Public URL used in emails and links (https://erp.example.com)"
	"background_workers|int:1:32|reload|bench|1|Background worker processes per queue (production)"
	"gunicorn_workers|int:1:64|reload|bench||Web worker processes (production; bench picks 2 x CPUs + 1)"
	"http_timeout|int:30:3600|reload|bench|120|Seconds before a web request is stopped (production)"
	"webserver_port|port|procfile|bench|8000|Port of the web server (bench serve / gunicorn)"
	"socketio_port|port|procfile|bench|9000|Port of the realtime (socket.io) server"
	"serve_default_site|bool|reload|bench|true|nginx serves the default site for unknown host names"
	"dns_multitenant|bool|reload|bench|false|Serve sites by domain name (needed for several sites and HTTPS)"
	"redis_cache|redis|restart|bench||Redis used for the cache"
	"redis_queue|redis|restart|bench||Redis used for background jobs"
	"redis_socketio|redis|restart|bench||Redis used for realtime events (older benches)"
	"restart_supervisor_on_update|flag|none|bench|0|Restart supervisor after bench update"
	"live_reload|flag|none|bench|0|Reload the browser when files change (development)"
)

_bc_field() { # _bc_field <key> <index 1-6>
	local e
	for e in "${BENCH_CONFIG_CATALOG[@]}"; do
		if [[ "${e%%|*}" == "$1" ]]; then cut -d'|' -f"$2" <<<"$e"; return 0; fi
	done
	return 1
}
bc_known()   { _bc_field "$1" 1 >/dev/null; }
bc_type()    { _bc_field "$1" 2 || bc_guess_type "${2:-}"; }
bc_apply()   { _bc_field "$1" 3 || echo restart; }
bc_scope()   { _bc_field "$1" 4 || echo any; }
bc_default() { _bc_field "$1" 5 || true; }
bc_desc()    { _bc_field "$1" 6 || echo "(not a setting this script knows)"; }
bc_keys()    { local e; for e in "${BENCH_CONFIG_CATALOG[@]}"; do echo "${e%%|*}"; done; }

# bc_guess_type <value>: type for a key that is not in the catalog.
bc_guess_type() {
	if [[ "$1" =~ ^-?[0-9]+$ ]]; then echo int
	elif [[ "${1,,}" == true || "${1,,}" == false ]]; then echo bool
	else echo text
	fi
}

bc_common_file() { printf '%s/sites/common_site_config.json\n' "$1"; }
bc_site_file() { printf '%s/sites/%s/site_config.json\n' "$1" "$2"; }

# Keys whose values are never printed.
bc_is_secret() { [[ "${1,,}" =~ (pass|secret|token|encryption_key|api_key|private) ]]; }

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

# bc_get <file> <key>: the value as bc_read prints it; returns 1 when the key is not set.
bc_get() {
	local k v
	while IFS=$'\t' read -r k v; do
		[[ "$k" == "$2" ]] && { printf '%s\n' "$v"; return 0; }
	done < <(bc_read "$1")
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
}

# bc_to_json <key> <value>: the JSON stored for a validated value (flags 1/0, bools true/false).
bc_to_json() {
	local key=$1 v=$2 type
	type=$(bc_type "$key" "$v")
	case "$type" in
		flag) case "${v,,}" in 1|on|true|yes|y) echo 1 ;; *) echo 0 ;; esac ;;
		bool) case "${v,,}" in 1|on|true|yes|y) echo true ;; *) echo false ;; esac ;;
		int*|port) echo "$((10#$v))" ;;
		*) python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$v" ;;
	esac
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
		*) [[ -n "$v" ]] || { echo "A value is required (use unset to remove a setting)."; return 1; } ;;
	esac
}
