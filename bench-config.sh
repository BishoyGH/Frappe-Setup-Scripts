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

Settings it knows ("bench": only bench-wide, "site": only per site). Any other key can be set too:
numbers, true/false and JSON ([..] or {..}) are stored as such, anything else as text.
EOF
	local k g t
	while IFS= read -r g; do
		printf '\n %s\n' "$g"
		while IFS= read -r k; do
			t=$(bc_type "$k" | sed -e 's/^int:\([0-9]*\):\([0-9]*\)$/\1-\2/' -e 's/^enum://' -e 's/^flag$/on|off/' -e 's/^bool$/on|off/')
			case "$(bc_scope "$k")" in bench) t+=', bench' ;; site) t+=', site' ;; esac
			printf '  %-38s %-20s %s\n' "$k" "$t" "$(bc_desc "$k")"
		done < <(bc_group_keys "$g")
	done < <(bc_groups)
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
			if ! bc_in_scope "$_k" "$SITE_ARG"; then
				if [[ -n "$SITE_ARG" ]]; then die "$_k is a bench-wide setting; leave out --site."
				else die "$_k is a setting of one site; add --site NAME."
				fi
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
bc_cache "$COMMON"
[[ -z "$SITE" ]] || bc_cache "$(bc_site_file "$BENCH" "$SITE")"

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
	local k g out='' v lines
	while IFS= read -r g; do
		lines=''
		while IFS= read -r k; do
			bc_in_scope "$k" "$SITE" || continue
			lines+=$(printf '   %-38s %s' "$k" "$(setting_line "$k")")$'\n'
		done < <(bc_group_keys "$g")
		[[ -n "$lines" ]] && out+=" $g"$'\n'"$lines"
	done < <(bc_groups)
	if ((SHOW_ALL)); then
		local extra=''
		while IFS=$'\t' read -r k v; do
			bc_known "$k" && continue
			extra+=$(printf '   %-38s %s' "$k" "$(bc_display "$k" "$v")")$'\n'
		done < <(bc_read "$(target_file)")
		[[ -n "$extra" ]] && out+=" Other keys in $(basename "$(target_file)")"$'\n'"$extra"
	fi
	ui_details "Settings of $BENCH ($(where_label)$( ((PROD)) && echo ', production' || echo ', development')):"$'\n'"${out%$'\n'}"
}

# show_changed: only the settings that differ from the default (what the menu starts with).
show_changed() {
	local k v out=''
	while IFS=$'\t' read -r k v; do
		bc_known "$k" && ! bc_in_scope "$k" "$SITE" && continue
		out+=$(printf '   %-38s %s' "$k" "$(bc_display "$k" "$v")")$'\n'
	done < <(bc_read "$(target_file)")
	ui_details "Set in $(target_file) ($(where_label)$( ((PROD)) && echo ', production' || echo ', development')):"$'\n'"${out:-   (nothing)}"
}

# --------------------------------------------------------------------------
# Changing settings
# --------------------------------------------------------------------------
PENDING=()   # apply kinds of the changes made so far
CHANGED=()   # keys changed, for the summary

# change_setting <key> <value|--delete>: validate, save, remember what has to be reloaded.
change_setting() {
	local key=$1 value=$2 file old new_json msg risk
	file=$(target_file)
	if ! bc_in_scope "$key" "$SITE"; then
		if [[ -n "$SITE" ]]; then warn "$key is a bench-wide setting; it cannot be set for one site."
		else warn "$key is a setting of one site; pick a site first (--site NAME)."
		fi
		return 1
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
		risk=$(bc_risk "$key") && warn "$risk"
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
		enum:*)
			local -a vals=()
			local i def=1
			IFS='/' read -r -a vals <<<"${type#enum:}"
			for i in "${!vals[@]}"; do [[ "${vals[$i]}" == "${cur:-$(bc_default "$key")}" ]] && def=$((i + 1)); done
			choose new "$key ($(where_label))" "$def" "${vals[@]}"
			;;
		secret)
			ask_secret new "New $key ($(where_label))" yes
			;;
		*)
			v=$cur
			[[ "$where" == default ]] && v=$(bc_default "$key")
			case "$type" in list|json) ui_details "Type values separated by commas, or JSON." ;; esac
			ask_valid new "New value of $key ($(where_label))" "$v" _prompt_valid "$key"
			;;
	esac
	local risk
	if risk=$(bc_risk "$key"); then
		warn "$risk"
		ask_yes_no "Change $key anyway?" n || return 0
	fi
	change_setting "$key" "$new"
}

# bc_risk <key>: a warning for settings that can break a site when changed.
bc_risk() {
	case "$1" in
		db_name|db_user|db_password|db_type|db_host|db_port|db_socket)
			echo "$1 must match the database server; a wrong value makes the site unreachable." ;;
		encryption_key) echo "Passwords stored with the old encryption key can no longer be read." ;;
		ignore_csrf) echo "Turning off CSRF protection lets other websites act as logged-in users." ;;
		frappe_user) echo "frappe_user must be the Linux user that owns the bench; bench setup uses it." ;;
		allow_cors) echo "Allowing other origins lets their pages call this site's API with users' sessions." ;;
		*) return 1 ;;
	esac
}

# other_key: set or remove a key that is not in the list.
other_key() {
	local key new
	ask_valid key "Setting name (as in $(basename "$(target_file)"))" "" valid_config_key
	if bc_known "$key"; then edit_setting "$key"; return; fi
	ask_optional new "Value of $key (numbers, true/false and JSON are stored as such; empty removes it)" "$(bc_get "$(target_file)" "$key" || true)"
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
# group_menu <group>: the settings of one group, until "back".
group_menu() {
	local g=$1 k pick
	local -a gopts=()
	while true; do
		gopts=()
		while IFS= read -r k; do
			bc_in_scope "$k" "$SITE" && gopts+=("$k|$(setting_line "$k")")
		done < <(bc_group_keys "$g")
		gopts+=("back|Back to the groups")
		echo >&2
		choose pick "$g: which setting? ($(where_label))" 1 "${gopts[@]}"
		[[ "$pick" == back ]] && return 0
		edit_setting "$pick" || true
		[[ "${ASSUME_DEFAULTS:-0}" == 1 ]] && return 0
	done
}

# group_summary <group>: "N settings, M set here" for the group menu line.
group_summary() {
	local k n=0 set=0 file
	file=$(target_file)
	while IFS= read -r k; do
		bc_in_scope "$k" "$SITE" || continue
		n=$((n + 1))
		bc_get "$file" "$k" >/dev/null && set=$((set + 1))
	done < <(bc_group_keys "$1")
	((n)) || return 1
	if ((set)); then printf '%d settings, %d set' "$n" "$set"; else printf '%d settings' "$n"; fi
}

header "Bench settings"
show_changed
while true; do
	echo >&2
	opts=() groups=()
	while IFS= read -r g; do
		if sum=$(group_summary "$g"); then groups+=("$g"); opts+=("g${#groups[@]}|$g ($sum)"); fi
	done < <(bc_groups)
	opts+=("other|Another setting (any key)" "reset|Remove a setting (back to its default)" "show|Show every setting with its value")
	if [[ -n "$SITE" ]]; then opts+=("scope|Switch to bench-wide settings")
	else opts+=("scope|Switch to one site's settings (overrides the bench-wide ones)")
	fi
	((${#PENDING[@]})) && opts+=("apply|Apply the changes now (${CHANGED[*]})")
	opts+=("quit|Exit")
	choose ACTION "What do you want to change? ($(where_label), bench: $BENCH)" 1 "${opts[@]}"
	case "$ACTION" in
		quit) break ;;
		apply) apply_pending; CHANGED=() ;;
		show) SHOW_ALL=1 show_settings ;;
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
				[[ -z "$SITE" ]] || bc_cache "$(bc_site_file "$BENCH" "$SITE")"
			fi
			show_changed ;;
		g[0-9]*) group_menu "${groups[$((${ACTION#g} - 1))]}" ;;
	esac
	[[ "${ASSUME_DEFAULTS:-0}" == 1 ]] && break
done
finish
success "Bye."
