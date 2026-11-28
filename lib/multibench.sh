#!/usr/bin/env bash
# shellcheck shell=bash
# Several benches on one machine: ports and host names that must not clash between them.
#
# `bench init` already gives a new bench the next ports after the benches in the same folder. It does
# not look at benches of other users (/home/<other>/...), at nginx ports of production benches, or at
# other programs listening on a port. A production bench also serves its sites by name, and nginx can
# serve one name from one bench only. The helpers below cover those gaps.
# Requires lib/common.sh; uses lib/benchconfig.sh for reading and writing the config JSON.

[[ -n "${_FSS_MULTIBENCH_LOADED:-}" ]] && return 0
_FSS_MULTIBENCH_LOADED=1

# shellcheck source=lib/benchconfig.sh
. "$(dirname "${BASH_SOURCE[0]}")/benchconfig.sh"

# Bench settings that hold a port, in the order they are checked.
MB_PORT_KEYS=(webserver_port socketio_port file_watcher_port redis_cache redis_queue redis_socketio)

_mb_real() { (cd "$1" 2>/dev/null && pwd -P) || printf '%s\n' "$1"; }

# mb_other_benches <bench>: every other bench on this machine. MB_IGNORE_BENCH names one more bench to
# leave out (a bench that is being replaced, during a blue/green switch).
mb_other_benches() {
	local me other other_real skip=''
	me=$(_mb_real "$1")
	[[ -n "${MB_IGNORE_BENCH:-}" ]] && skip=$(_mb_real "$MB_IGNORE_BENCH")
	while IFS= read -r other; do
		[[ -n "$other" ]] || continue
		other_real=$(_mb_real "$other")
		[[ "$other_real" == "$me" || "$other_real" == "$skip" ]] && continue
		printf '%s\n' "$other"
	done < <(find_benches)
	return 0
}

# mb_nginx_ports <bench>: ports the bench's nginx config listens on (production benches only).
mb_nginx_ports() {
	local conf=$1/config/nginx.conf
	bench_is_production "$1" || return 0
	[[ -r "$conf" ]] || return 0
	grep -oE '^[[:space:]]*listen[[:space:]]+[0-9]+' "$conf" | grep -oE '[0-9]+$' | sort -un
}

# mb_port_owner <bench> <port> <key>: who else uses <port>: another setting of this bench, another
# bench (its services or its nginx), or another program. Prints the reason; 1 when the port is free.
# The key's own current value does not count, so an unchanged setting is never reported.
mb_port_owner() {
	local bench=$1 p=$2 key=$3 port what other
	while IFS=$'\t' read -r port what; do
		[[ "$what" == "$key" ]] && continue
		# redis_socketio may share the cache's port (older benches use one Redis for both).
		[[ "$key:$what" == redis_socketio:redis_cache || "$key:$what" == redis_cache:redis_socketio ]] && continue
		[[ "$port" == "$p" ]] && { echo "$what of this bench"; return 0; }
	done < <(bc_bench_ports "$bench")
	while IFS= read -r other; do
		while IFS=$'\t' read -r port what; do
			[[ "$port" == "$p" ]] && { echo "$what of the bench in $other"; return 0; }
		done < <(bc_bench_ports "$other")
		while IFS= read -r port; do
			[[ "$port" == "$p" ]] && { echo "nginx of the bench in $other"; return 0; }
		done < <(mb_nginx_ports "$other")
	done < <(mb_other_benches "$bench")
	bc_port_in_use "$p" && { echo "another program listening on it"; return 0; }
	return 1
}

# mb_next_free_port <bench> <key> <start>: the first port from <start> up that nobody uses.
mb_next_free_port() {
	local bench=$1 key=$2 p=$3 limit=$(($3 + 500))
	while ((p < limit && p <= 65535)); do
		mb_port_owner "$bench" "$p" "$key" >/dev/null || { echo "$p"; return 0; }
		p=$((p + 1))
	done
	return 1
}

# ensure_free_bench_ports <bench>: move any port of a new bench that another bench or program already
# uses to the next free one, then regenerate the Redis configs (and the Procfile in development).
# Meant to run once, right after bench init, before the bench's own services start.
ensure_free_bench_ports() {
	local bench=$1 f key cur new why redis=0 changed=0
	f=$(bc_common_file "$bench")
	[[ -f "$f" ]] || return 0
	bc_cache "$f"
	for key in "${MB_PORT_KEYS[@]}"; do
		cur=$(bc_get "$f" "$key" || true)
		if [[ "$key" == redis_* ]]; then
			[[ "$cur" =~ ://(127\.0\.0\.1|localhost):([0-9]+) ]] || continue
			cur=${BASH_REMATCH[2]}
		fi
		[[ "$cur" =~ ^[0-9]+$ ]] || continue
		why=$(mb_port_owner "$bench" "$cur" "$key") || continue
		# Keep redis_socketio on the cache's port when the two were shared.
		if [[ "$key" == redis_socketio ]] && [[ "$(bc_get "$f" redis_cache || true)" == *":$cur" ]]; then continue; fi
		new=$(mb_next_free_port "$bench" "$key" $((cur + 1))) || { warn "No free port found for $key after $cur; change it with ./bench-config.sh."; continue; }
		info "Port $cur ($key) is already used by $why; this bench uses $new instead."
		if [[ "$key" == redis_* ]]; then
			bc_write "$f" "$key" "\"redis://127.0.0.1:$new\""
			# A cache that shared its port with socket.io takes it along.
			if [[ "$key" == redis_cache ]] && [[ "$(bc_get "$f" redis_socketio || true)" == *":$cur" ]]; then
				bc_write "$f" redis_socketio "\"redis://127.0.0.1:$new\""
			fi
			redis=1
		else
			bc_write "$f" "$key" "$new"
		fi
		changed=1
	done
	((changed)) || return 0
	if ((redis)); then ( cd "$bench" && run bench setup redis ) || warn "bench setup redis failed; run it in $bench."; fi
	if ! bench_is_production "$bench" && [[ -f "$bench/Procfile" ]]; then
		# bench asks before overwriting the Procfile; answer for it.
		( cd "$bench" && run bench setup procfile <<<y ) || warn "bench setup procfile failed; run it in $bench."
	fi
	return 0
}

# mb_bench_names <bench>: host names the bench's nginx serves (its sites and their custom domains).
mb_bench_names() {
	local bench=$1 s
	for s in $(bench_sites "$bench"); do
		printf '%s\n' "$s"
		python3 -I - "$bench/sites/$s/site_config.json" <<'PY' 2>/dev/null || true
import json, sys
c = json.load(open(sys.argv[1]))
for d in c.get("domains", []) or []:
    print(d.get("domain", "") if isinstance(d, dict) else d)
PY
	done
	return 0
}

# mb_name_owner <bench> <name>: the other production bench that already serves <name>, if any.
mb_name_owner() {
	local bench=$1 name=${2,,} other names
	while IFS= read -r other; do
		bench_is_production "$other" || continue
		# Read the whole list first: grep -q in a pipe can stop it early (SIGPIPE fails the pipe).
		names=$(mb_bench_names "$other")
		if grep -qxF "$name" <<<"${names,,}"; then
			printf '%s\n' "$other"; return 0
		fi
	done < <(mb_other_benches "$bench")
	return 1
}

# valid_site_name_on_server <name> <bench>: valid_site_name, plus no other production bench serving it.
valid_site_name_on_server() {
	local other
	valid_site_name "$1" "$2" || return 1
	if other=$(mb_name_owner "$2" "$1"); then
		echo "$1 is already served by the bench in $other; nginx can send a name to one bench only."
		return 1
	fi
	return 0
}

# mb_port80_owner <bench>: another production bench whose nginx already listens on port 80.
mb_port80_owner() {
	local other
	while IFS= read -r other; do
		[[ $'\n'"$(mb_nginx_ports "$other")"$'\n' == *$'\n80\n'* ]] && { printf '%s\n' "$other"; return 0; }
	done < <(mb_other_benches "$1")
	return 1
}

# fix_nginx_port_clashes <bench>: for a bench that serves sites by port (no DNS multitenancy), give a
# site whose port another bench (or program) already uses its own free port (nginx_port), so the
# generated nginx config does not take a port that is in use. Port 80 may be shared: there nginx
# picks the bench by host name. Prints nothing and returns 1 when nothing changed.
fix_nginx_port_clashes() {
	local bench=$1 conf=$1/config/nginx.conf site port why new changed=1
	grep -qs '"dns_multitenant"[[:space:]]*:[[:space:]]*\(1\|true\)' "$(bc_common_file "$bench")" && return 1
	[[ -r "$conf" ]] || return 1
	while read -r port site; do
		[[ -n "$site" && "$port" != 80 && "$port" != 443 ]] || continue
		why=''
		local other p
		while IFS= read -r other; do
			while IFS=$'\t' read -r p _; do [[ "$p" == "$port" ]] && why="the bench in $other"; done < <(bc_bench_ports "$other")
			while IFS= read -r p; do [[ "$p" == "$port" ]] && why="nginx of the bench in $other"; done < <(mb_nginx_ports "$other")
		done < <(mb_other_benches "$bench")
		while IFS=$'\t' read -r p _; do [[ "$p" == "$port" ]] && why="a service of this bench"; done < <(bc_bench_ports "$bench")
		[[ -n "$why" ]] || continue
		new=$(mb_next_free_port "$bench" "nginx_port:$site" $((port + 1))) || continue
		# The bench's own nginx ports are free for mb_port_owner (nginx is this bench); skip those too.
		while grep -qE "^[[:space:]]*listen[[:space:]]+$new;" "$conf"; do
			new=$(mb_next_free_port "$bench" "nginx_port:$site" $((new + 1))) || continue 2
		done
		info "Site $site would be served on port $port, which $why uses; it gets port $new instead."
		bc_write "$(bc_site_file "$bench" "$site")" nginx_port "$new"
		changed=0
	done < <(mb_nginx_site_ports "$conf")
	return "$changed"
}

# mb_nginx_site_ports <nginx.conf>: "port site" for each server block that serves one site by port.
mb_nginx_site_ports() {
	python3 -I - "$1" <<'PY' 2>/dev/null || true
import re, sys
text = open(sys.argv[1]).read()
for block in re.split(r'\n\s*server\s*\{', text)[1:]:
    port = re.search(r'^\s*listen\s+(\d+)', block, re.M)
    site = re.search(r'X-Frappe-Site-Name\s+([^\s;$]+);', block)
    if port and site:
        print(port.group(1), site.group(1))
PY
}
