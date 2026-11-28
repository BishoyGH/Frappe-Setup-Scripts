#!/usr/bin/env bash
# shellcheck shell=bash
# Helpers for manage-sites.sh: staging clones of a site and new custom apps.
# Pure functions (no bench calls), so tests/run-tests.sh can check them offline.

[[ -n "${_FSS_SITES_LOADED:-}" ]] && return 0
_FSS_SITES_LOADED=1

# json_value <file> <key>: a top-level value of a JSON file (strings unquoted, true/false as 1/0).
# Returns 1 when the file or the key is missing.
json_value() {
	local file=$1 key=$2
	[[ -f "$file" ]] || return 1
	if command -v python3 >/dev/null 2>&1; then
		python3 - "$file" "$key" <<'PY'
import json, sys
try:
    with open(sys.argv[1]) as f:
        data = json.load(f)
except Exception:
    sys.exit(1)
if not isinstance(data, dict) or sys.argv[2] not in data:
    sys.exit(1)
v = data[sys.argv[2]]
if isinstance(v, bool):
    v = int(v)
print(v if isinstance(v, (str, int, float)) else json.dumps(v))
PY
		return
	fi
	# No python: good enough for flat string and number values.
	local v
	v=$(grep -oE "\"$key\"[[:space:]]*:[[:space:]]*(\"[^\"]*\"|[0-9.]+|true|false)" "$file" | head -1 | sed -E 's/^[^:]*:[[:space:]]*//; s/^"//; s/"$//') || return 1
	[[ -n "$v" ]] || return 1
	case "$v" in true) v=1 ;; false) v=0 ;; esac
	printf '%s\n' "$v"
}

_truthy() { [[ "$1" == 1 || "${1,,}" == true ]]; }

# site_dev_mode <bench> <site>: developer mode is on for the site (its own setting, else the bench's).
site_dev_mode() {
	local v
	if v=$(json_value "$1/sites/$2/site_config.json" developer_mode); then _truthy "$v"; return; fi
	v=$(json_value "$1/sites/common_site_config.json" developer_mode) && _truthy "$v"
}

# bench_dev_mode <bench>: developer mode is on for the bench, or for at least one of its sites.
bench_dev_mode() {
	local bench=$1 v s
	v=$(json_value "$bench/sites/common_site_config.json" developer_mode) && _truthy "$v" && return 0
	for s in $(bench_sites "$bench"); do site_dev_mode "$bench" "$s" && return 0; done
	return 1
}

# staging_host_url <site> <production:0|1> <bench>: the host_name a staging copy gets by default,
# so links in its emails, prints and redirects point at the copy, never at the live site.
staging_host_url() {
	local site=$1 prod=$2 bench=$3 port
	if ((prod)); then printf 'https://%s\n' "$site"; return; fi
	port=$(json_value "$bench/sites/common_site_config.json" webserver_port 2>/dev/null) || port=8000
	printf 'http://%s:%s\n' "$site" "$port"
}

# valid_host_url <url>: http(s)://host[:port][/path]
valid_host_url() {
	[[ "$1" =~ ^https?://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?(/[^[:space:]]*)?$ ]] || {
		echo "Use a URL like https://staging.example.com or http://staging.localhost:8000."
		return 1
	}
}

# valid_clone_target <name> <source>: a site name that is not the source.
valid_clone_target() {
	valid_hostname_like "$1" || return 1
	[[ "$1" != "${2:-}" ]] || { echo "The copy needs a different name than $2."; return 1; }
}

# valid_app_name <name> [bench]: a name bench new-app accepts and that clashes with nothing.
valid_app_name() {
	local v=$1 bench=${2:-}
	[[ "$v" =~ ^[a-z][a-z0-9_]*$ ]] || {
		echo "Use lowercase letters, digits and underscores, starting with a letter (like my_app)."
		return 1
	}
	((${#v} <= 64)) || { echo "Too long (max 64 characters)."; return 1; }
	case "$v" in
		frappe|bench|apps|sites|config|logs|env|test|tests|setup|app|assets|public|node_modules)
			echo "'$v' is reserved; pick a more specific name."; return 1 ;;
	esac
	if [[ -n "$bench" ]] && { [[ -e "$bench/apps/$v" ]] || grep -qx "$v" "$bench/sites/apps.txt" 2>/dev/null; }; then
		echo "The bench already has an app named $v."; return 1
	fi
	# A name Python already knows (json, email, keyword...) would shadow it on import.
	if command -v python3 >/dev/null 2>&1 && python3 -c '
import importlib.util, keyword, sys
n = sys.argv[1]
sys.exit(0 if keyword.iskeyword(n) or n in sys.builtin_module_names or importlib.util.find_spec(n) else 1)
' "$v" 2>/dev/null; then
		echo "'$v' is already the name of a Python module or keyword; pick another name."; return 1
	fi
	return 0
}

# app_title_from_name <name>: my_app -> My App (what bench new-app suggests too)
app_title_from_name() {
	local w out=''
	for w in ${1//_/ }; do out+="${w^} "; done
	printf '%s\n' "${out% }"
}

# valid_app_title <title>: what frappe's boilerplate accepts.
valid_app_title() {
	[[ "$1" =~ ^[A-Za-z][A-Za-z0-9_\ ]*$ ]] || { echo "Start with a letter; use letters, digits, spaces and underscores."; return 1; }
}

# new_app_answers <title> <description> <publisher> <email> <license> <workflow:y|n> <branch>:
# the answers bench new-app reads, in the order Frappe asks them. Frappe 15 does not ask for the
# branch; the extra line is then left unread.
new_app_answers() {
	printf '%s\n' "$1" "$2" "$3" "$4" "$5" "$6" "$7"
}
