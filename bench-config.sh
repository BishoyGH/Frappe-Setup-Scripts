#!/usr/bin/env bash
# View and change a bench's settings (common_site_config.json, or one site's site_config.json):
# developer mode, workers, ports, Redis, nginx behaviour, maintenance mode and any other key.
# Values are checked before they are saved, and the bench is restarted (production) when needed.
#
# Usage: ./bench-config.sh [--plain] [bench-path]                 (menu)
#        ./bench-config.sh show  [--bench PATH] [--site NAME] [--all]
#        ./bench-config.sh set   KEY=VALUE... [--bench PATH] [--site NAME] [--no-restart] [--yes]
#        ./bench-config.sh unset KEY...      [--bench PATH] [--site NAME] [--no-restart] [--yes]
# Run ./bench-config.sh --help for the settings it knows.

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/prereqs.sh
. "$SCRIPT_DIR/lib/prereqs.sh"
# shellcheck source=lib/benchconfig.sh
. "$SCRIPT_DIR/lib/benchconfig.sh"
strict_mode
ui_parse_flags "$@"; set -- "${FSS_REST_ARGS[@]}"

usage() {
	sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
	cat <<'EOF'

Options for show, set and unset:
      --bench PATH     the bench (asked when there are several; required with --yes then)
      --site NAME      read or change one site's site_config.json instead of the bench-wide file
      --all            show: also list keys this script does not know (secrets stay hidden)
      --no-restart     set/unset: do not restart or reload a production bench afterwards
  -y, --yes, --non-interactive   do not ask anything

Settings it knows (others can be set too; numbers and true/false are stored as such):
EOF
	local k
	while IFS= read -r k; do
		printf '  %-30s %-11s %s\n' "$k" "$(bc_type "$k" | sed 's/^int:\([0-9]*\):\([0-9]*\)$/\1-\2/')" "$(bc_desc "$k")"
	done < <(bc_keys)
	cat <<'EOF'

Examples:
  ./bench-config.sh show --bench ~/frappe-bench
  ./bench-config.sh set background_workers=2 gunicorn_workers=9 --bench ~/frappe-bench --yes
  ./bench-config.sh set developer_mode=on --site dev.localhost
  ./bench-config.sh unset http_timeout --yes
EOF
	echo; ui_flags_help
}

CMD=menu SITE_ARG='' SHOW_ALL=0 DO_RESTART=1
declare -a PAIRS=()
_need_value() { [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || die "$1 needs a value (see --help)."; }
case "${1:-}" in
	-h|--help) usage; exit 0 ;;
	show|get|list|set|unset|remove|reset)
		case "$1" in show|get|list) CMD=show ;; set) CMD='set' ;; *) CMD='unset' ;; esac
		shift
		while (($#)); do
			case "$1" in
				--bench) _need_value "$@"; BENCH_PATH=$2; shift ;;
				--site) _need_value "$@"; SITE_ARG=$2; shift ;;
				--all) SHOW_ALL=1 ;;
				--no-restart) DO_RESTART=0 ;;
				-y|--yes|--non-interactive) export ASSUME_DEFAULTS=1 ;;
				-h|--help) usage; exit 0 ;;
				-*) die "Unknown option for $CMD: $1 (see --help)" ;;
				*) PAIRS+=("$1") ;;
			esac
			shift
		done
		case "$CMD" in
			show) ((${#PAIRS[@]} == 0)) || die "show takes no settings; use set KEY=VALUE to change one." ;;
			set) ((${#PAIRS[@]})) || die "Say what to change: set KEY=VALUE (see --help)." ;;
			unset) ((${#PAIRS[@]})) || die "Say which settings to remove: unset KEY (see --help)." ;;
		esac
		for _p in "${PAIRS[@]}"; do
			_k=$_p
			if [[ "$CMD" == set ]]; then
				[[ "$_p" == *=* ]] || die "Use KEY=VALUE, not '$_p'."
				_k=${_p%%=*}
			fi
			_msg=$(valid_config_key "$_k") || die "$_k: $_msg"
			if [[ -n "$SITE_ARG" && "$(bc_scope "$_k")" == bench ]]; then
				die "$_k is a bench-wide setting; leave out --site."
			fi
		done
		if [[ "${ASSUME_DEFAULTS:-0}" == 1 && -z "${BENCH_PATH:-}" ]] && (( $(find_benches | grep -c . || true) > 1 )); then
			die "There are several benches on this machine; pick one with --bench PATH."
		fi
		;;
	-*) die "Unknown option: $1 (see --help)" ;;
	'') ;;
	*) BENCH_PATH=$1 ;;
esac

[[ "$CMD" == show ]] || setup_logging bench-config
ui_set_title "Frappe Setup Scripts · Bench settings"
is_root && die "Run this script as the user that owns the bench, not as root."
command -v python3 >/dev/null 2>&1 || die "python3 is needed to read the bench's configuration."
detect_os
select_bench BENCH
PROD=0; bench_is_production "$BENCH" && PROD=1
COMMON=$(bc_common_file "$BENCH")
[[ -f "$COMMON" ]] || die "$COMMON is missing; is $BENCH a complete bench?"
bc_read "$COMMON" >/dev/null || die "$COMMON is not valid JSON. Fix it by hand first."
if [[ -n "$SITE_ARG" ]]; then
	[[ -f "$(bc_site_file "$BENCH" "$SITE_ARG")" ]] || die "No site named $SITE_ARG in $BENCH. Sites: $(bench_sites "$BENCH" | tr '\n' ' ')"
fi
SITE=$SITE_ARG

b() { with_bench "$BENCH" "$@"; }
target_file() { if [[ -n "$SITE" ]]; then bc_site_file "$BENCH" "$SITE"; else printf '%s\n' "$COMMON"; fi; }
where_label() { if [[ -n "$SITE" ]]; then echo "site $SITE"; else echo "bench-wide"; fi; }

# --------------------------------------------------------------------------
# Showing settings
# --------------------------------------------------------------------------
# setting_line <key>: "value (where)" for the current scope.
setting_line() {
	local key=$1 v where
	IFS=$'\t' read -r where v < <(bc_effective "$BENCH" "$key" "$SITE")
	case "$where" in
		default) if [[ -n "$v" ]]; then printf '%s (default)' "$(bc_display "$key" "$v")"; else printf '(not set)'; fi ;;
		bench) if [[ -n "$SITE" ]]; then printf '%s (bench-wide)' "$(bc_display "$key" "$v")"; else bc_display "$key" "$v"; fi ;;
		site) printf '%s (this site)' "$(bc_display "$key" "$v")" ;;
	esac
}

show_settings() {
	local k out='' v
	local -a keys=()
	mapfile -t keys < <(bc_keys)
	for k in "${keys[@]}"; do
		[[ -n "$SITE" && "$(bc_scope "$k")" == bench ]] && continue
		out+=$(printf '   %-30s %s' "$k" "$(setting_line "$k")")$'\n'
	done
	if ((SHOW_ALL)); then
		local extra=''
		while IFS=$'\t' read -r k v; do
			bc_known "$k" && continue
			extra+=$(printf '   %-30s %s' "$k" "$(bc_display "$k" "$v")")$'\n'
		done < <(bc_read "$(target_file)")
		[[ -n "$extra" ]] && out+=$'\n'"   Other keys in $(basename "$(target_file)"):"$'\n'"$extra"
	fi
	ui_details "Settings of $BENCH ($(where_label)$( ((PROD)) && echo ', production' || echo ', development')):"$'\n'"${out%$'\n'}"
}

# --------------------------------------------------------------------------
# Changing settings
# --------------------------------------------------------------------------
PENDING=()   # apply kinds of the changes made so far
CHANGED=()   # keys changed, for the summary

# change_setting <key> <value|--delete>: validate, save, remember what has to be reloaded.
change_setting() {
	local key=$1 value=$2 file old new_json msg
	file=$(target_file)
	if [[ -n "$SITE" && "$(bc_scope "$key")" == bench ]]; then
		warn "$key is a bench-wide setting; it cannot be set for one site."; return 1
	fi
	old=$(bc_get "$file" "$key" || true)
	if [[ "$value" == --delete ]]; then
		bc_get "$file" "$key" >/dev/null || { info "$key is not set ($(where_label)); nothing to remove."; return 0; }
		bc_write "$file" "$key" --delete || { warn "Could not write $file."; return 1; }
		success "$key removed ($(where_label)); it is back to $(setting_line "$key")."
	else
		if ! msg=$(bc_validate "$BENCH" "$key" "$value"); then warn "$key: $msg"; return 1; fi
		new_json=$(bc_to_json "$key" "$value")
		if bc_get "$file" "$key" >/dev/null && [[ "$old" == "$(bc_read_json_text "$new_json")" ]]; then
			info "$key is already $(bc_display "$key" "$old") ($(where_label))."; return 0
		fi
		bc_known "$key" || warn "$key is not a setting this script knows; saving it as given."
		if [[ "$key" == developer_mode && "$new_json" == 1 ]] && ((PROD)); then
			warn "Developer mode is meant for development; on a live server it shows tracebacks and allows DocType edits."
		fi
		bc_write "$file" "$key" "$new_json" || { warn "Could not write $file."; return 1; }
		success "$key: $(bc_display "$key" "$old") -> $(bc_display "$key" "$(bc_get "$file" "$key")") ($(where_label))"
	fi
	local kind
	kind=$(bc_apply "$key")
	[[ "$kind" == none ]] || PENDING+=("$kind")
	CHANGED+=("$key")
}

# bc_read_json_text <json>: the JSON value as bc_read would print it (strings unquoted).
bc_read_json_text() { python3 -I -c 'import json,sys; v=json.loads(sys.argv[1]); print(v if isinstance(v,str) else json.dumps(v))' "$1"; }

# _prompt_valid <value> <key>: validator for ask_valid.
_prompt_valid() { bc_validate "$BENCH" "$2" "$1"; }

# edit_setting <key>: ask for a new value and save it.
edit_setting() {
	local key=$1 type v cur where new
	IFS=$'\t' read -r where cur < <(bc_effective "$BENCH" "$key" "$SITE")
	type=$(bc_type "$key" "$cur")
	ui_details "$key: $(bc_desc "$key")"$'\n'"Now: $(setting_line "$key")"
	case "$type" in
		flag|bool)
			local def=1
			[[ "$(bc_display "$key" "$cur")" == on ]] && def=2
			choose new "$key ($(where_label))" "$def" "on|turn on" "off|turn off"
			if [[ "$key" == developer_mode && "$new" == on ]] && ((PROD)); then
				warn "Developer mode on a production bench shows tracebacks to visitors and allows DocType edits."
				ask_yes_no "Turn it on anyway?" n || return 0
			fi
			if [[ "$key" == dns_multitenant && "$new" == off && $(bench_sites "$BENCH" | grep -c . || true) -gt 1 ]]; then
				warn "This bench has several sites; without DNS multitenancy nginx serves only the default site."
				ask_yes_no "Turn it off anyway?" n || return 0
			fi
			;;
		*)
			v=$cur
			[[ "$where" == default ]] && v=$(bc_default "$key")
			bc_is_secret "$key" && v=''
			ask_valid new "New value of $key ($(where_label))" "$v" _prompt_valid "$key"
			;;
	esac
	change_setting "$key" "$new"
}

# other_key: set or remove a key that is not in the list.
other_key() {
	local key new
	ask_valid key "Setting name (as in $(basename "$(target_file)"))" "" valid_config_key
	if bc_known "$key"; then edit_setting "$key"; return; fi
	ask_optional new "Value of $key (numbers and true/false are stored as such; empty removes it)" "$(bc_get "$(target_file)" "$key" || true)"
	if [[ -z "$new" ]]; then change_setting "$key" --delete; else change_setting "$key" "$new"; fi
}

reset_setting() {
	local key k
	local -a set_keys=()
	while IFS=$'\t' read -r k _; do set_keys+=("$k|$(bc_display "$k" "$(bc_get "$(target_file)" "$k")")"); done < <(bc_read "$(target_file)")
	((${#set_keys[@]})) || { info "Nothing is set in $(target_file)."; return 0; }
	choose key "Remove which setting from $(basename "$(target_file)")? It goes back to the default (or the bench-wide value for a site)." 1 "${set_keys[@]}"
	case "$key" in
		db_name|db_password|db_type|db_host|encryption_key)
			warn "$key is needed by the site; removing it breaks the site."
			ask_yes_no "Remove it anyway?" n || return 0 ;;
	esac
	change_setting "$key" --delete
}

# --------------------------------------------------------------------------
# Applying changes
# --------------------------------------------------------------------------
apply_pending() {
	((${#PENDING[@]})) || return 0
	local k cache=0 restart=0 reload=0 procfile=0
	for k in "${PENDING[@]}"; do
		case "$k" in cache) cache=1 ;; restart) restart=1 ;; reload) reload=1 ;; procfile) procfile=1 ;; esac
	done
	if ((cache)); then
		ensure_bench_redis "$BENCH"
		b --site "${SITE:-all}" clear-cache || warn "bench clear-cache failed; run it yourself."
	fi
	if ((PROD)); then
		if ((reload + procfile + restart + cache == 0)); then :
		elif ((!DO_RESTART)); then
			if ((reload || procfile)); then
				warn "Not reloading (--no-restart). To apply it later: cd $BENCH && bench setup supervisor --yes && bench setup nginx --yes && sudo supervisorctl reread && sudo supervisorctl update && sudo nginx -s reload && bench restart"
			else
				warn "Not restarting (--no-restart). Run: cd $BENCH && bench restart"
			fi
		elif ((reload || procfile)); then
			info "Regenerating the supervisor and nginx configuration and restarting the bench."
			reload_production "$BENCH"
		else
			info "Restarting the bench so the web and background workers read the new settings."
			b restart || as_root supervisorctl restart all || warn "Restart failed; run: cd $BENCH && bench restart"
		fi
	else
		((procfile)) && b setup procfile
		if ((procfile + restart + cache)); then
			info "If 'bench start' is running, stop it (Ctrl+C) and start it again to use the new settings."
		elif ((reload)); then
			info "That setting is used by nginx and supervisor, so it only matters once the bench runs in production."
		fi
	fi
	PENDING=()
}

# finish: apply what is pending (asks first unless --yes) and print a summary.
finish() {
	if ((${#PENDING[@]})); then
		local what='Apply them now?'
		((PROD && DO_RESTART)) && what='Apply them now? This restarts the bench.'
		if ((PROD && !DO_RESTART)) || ask_yes_no "Changed: ${CHANGED[*]}. $what" y; then
			apply_pending
		else
			warn "Saved, but the bench still runs with the old values until it is restarted (production: bench restart; ports and workers also need bench setup supervisor and nginx)."
		fi
	fi
}

# --------------------------------------------------------------------------
# Command line
# --------------------------------------------------------------------------
case "$CMD" in
	show)
		show_settings
		exit 0 ;;
	set|unset)
		header "Bench settings: $CMD"
		fails=0
		for p in "${PAIRS[@]}"; do
			if [[ "$CMD" == set ]]; then change_setting "${p%%=*}" "${p#*=}" || fails=1
			else change_setting "$p" --delete || fails=1
			fi
		done
		finish
		((fails == 0)) || die "Some settings were not changed (see above)."
		exit 0 ;;
esac

# --------------------------------------------------------------------------
# Menu
# --------------------------------------------------------------------------
header "Bench settings"
show_settings
while true; do
	echo >&2
	opts=()
	while IFS= read -r k; do
		[[ -n "$SITE" && "$(bc_scope "$k")" == bench ]] && continue
		opts+=("$k|$(setting_line "$k")")
	done < <(bc_keys)
	opts+=("other|Another setting (any key)" "reset|Remove a setting (back to its default)" "showall|Show every key in $(basename "$(target_file)")")
	if [[ -n "$SITE" ]]; then opts+=("scope|Switch to bench-wide settings")
	else opts+=("scope|Switch to one site's settings (overrides the bench-wide ones)")
	fi
	((${#PENDING[@]})) && opts+=("apply|Apply the changes now (${CHANGED[*]})")
	opts+=("quit|Exit")
	choose ACTION "Which setting? ($(where_label), bench: $BENCH)" 1 "${opts[@]}"
	case "$ACTION" in
		quit) break ;;
		apply) apply_pending; CHANGED=() ;;
		showall) SHOW_ALL=1 show_settings ;;
		reset) reset_setting || true ;;
		other) other_key || true ;;
		scope)
			if [[ -n "$SITE" ]]; then SITE=''
			else
				mapfile -t _sites < <(bench_sites "$BENCH")
				if ((${#_sites[@]} == 0)); then warn "This bench has no sites yet."
				elif ((${#_sites[@]} == 1)); then SITE=${_sites[0]}
				else choose SITE "Which site?" 1 "${_sites[@]}"
				fi
			fi
			show_settings ;;
		*) edit_setting "$ACTION" || true ;;
	esac
	[[ "${ASSUME_DEFAULTS:-0}" == 1 ]] && break
done
finish
success "Bye."
