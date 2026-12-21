#!/bin/sh
export KSROOT=/koolshare
. "$KSROOT/scripts/clash_base.sh"
. "$KSROOT/scripts/clash_candidate.sh"
LOG_FILE=/tmp/upload/merlinclash_log.txt
yamlname=$(dbus get merlinclash_set_yamlsel_start) || exit 1
mc_name_ok "$yamlname" || exit 1
dir="$MC_HOME/rule_custom"
mkdir -p "$dir" || exit 1
rulecusfile="$dir/${yamlname}_custom_rule.yaml"
work="$dir/.acl.$$"
umask 077
mkdir "$work" || exit 1
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
exec 8> /tmp/mc2-acl.lock
flock -n 8 || exit 1
acl_nu=$(dbus list merlinclash_acl_type_ | sed -n 's/^merlinclash_acl_type_\([0-9][0-9]*\)=.*/\1/p' | sort -n)
decode_field(){
    local encoded
    encoded=$(dbus get "merlinclash_acl_${1}_$2") || return 1
    [ "${#encoded}" -le 120000 ] || return 1
    encoded=$(decode_url_link "$encoded") || return 1
    # Percent-decoding without passing user data as a printf format.
    printf '%s' "$encoded" | LC_ALL=C awk '
      BEGIN { h="0123456789abcdef" }
      {
        gsub(/\+/, " ")
        while (match($0,/%[[:xdigit:]][[:xdigit:]]/)) {
          printf "%s",substr($0,1,RSTART-1)
          hex=tolower(substr($0,RSTART+1,2))
          code=16*(index(h,substr(hex,1,1))-1)+index(h,substr(hex,2,1))-1
          if (code<32 || code==127) exit 1
          printf "%c",code
          $0=substr($0,RSTART+3)
        }
        printf "%s",$0
      }'
}
save_yaml(){
    : > "$work/input" || return 1
    for acl in $acl_nu; do
        type=$(decode_field type "$acl") || return 1
        content=$(decode_field content "$acl") || return 1
        lianjie=$(decode_field lianjie "$acl") || return 1
        if [ -z "$type" ] || [ -z "$lianjie" ]; then
            echo_date "自定规则第 $acl 条缺类型或出口，已跳过" >> "$LOG_FILE"
            continue
        fi
        printf '%s,%s,%s\n' "$type" "$content" "$lianjie" >> "$work/input" || return 1
    done
    mc_parse_acl "$work/input" > "$work/rows" || return 1
    awk -F '\t' '{print $1 "," $2 "," $3}' "$work/rows" > "$work/data" || return 1
    if [ -s "$work/data" ]; then
        mv -f "$work/data" "$rulecusfile"
    else
        rm -f "$rulecusfile"
    fi
}
push_dbus(){
    : > "$work/rows" || return 1
    if [ -f "$rulecusfile" ]; then
        mc_parse_acl "$rulecusfile" > "$work/rows" || return 1
    fi
    for acl in $acl_nu; do
        for key in type content lianjie; do
            dbus remove "merlinclash_acl_${key}_$acl" || return 1
        done
    done
    i=0
    while IFS="$(printf '\t')" read -r type content lianjie; do
        i=$((i+1))
        for key in type content lianjie; do
            case "$key" in type) v=$type;; content) v=$content;; lianjie) v=$lianjie;; esac
            v=$(urlencode "$v") || return 1
            v=$(encode_url_link "$v") || return 1
            [ -n "$v" ] && dbus set "merlinclash_acl_${key}_$i=$v" || return 1
        done
    done < "$work/rows"
    return 0
}
case "$2" in
    save|del)
        if save_yaml; then http_response "$1"; else
            echo_date "自定规则保存失败" >> "$LOG_FILE"
            http_response "ACL_ERROR"
            exit 1
        fi ;;
    use) if [ "$(dbus get merlinclash_set_yamlsel_startchange)" = 1 ]; then push_dbus; fi ;;
    push) push_dbus ;;
esac
