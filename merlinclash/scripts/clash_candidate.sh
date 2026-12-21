#!/bin/sh
# Shared by subscription, ACL persistence and hot reload. Sourced only.
MC_HOME=/koolshare/merlinclash

mc_name_ok() {
    case "$1" in ''|.*|*/*|*\\*|*[[:cntrl:]]*) return 1;; esac
    [ "${#1}" -le 150 ]
}

# The firmware has no timeout applet. Bound the test process, including provider I/O.
mc_test() (
    local file="$1" sandbox="$2" limit="$3" pid watcher rc
    "$KSROOT/bin/clash" -t -d "$sandbox" -f "$file" > "$sandbox/test.log" 2>&1 &
    pid=$!
    (
        n=0
        while [ "$n" -lt "$limit" ] && kill -0 "$pid" 2>/dev/null; do
            sleep 1
            n=$((n+1))
        done
        if kill -0 "$pid" 2>/dev/null; then
            touch "$sandbox/timeout"
            kill -9 "$pid" 2>/dev/null
        fi
    ) </dev/null >/dev/null 2>&1 &
    watcher=$!
    wait "$pid"; rc=$?
    kill "$watcher" 2>/dev/null || :
    wait "$watcher" 2>/dev/null || :
    [ "$rc" = 0 ] && [ ! -e "$sandbox/timeout" ]
)

# No cache writes from clash -t can reach the live provider directory.
mc_sandbox() {
    local dest="$1" profile="$2" f
    mkdir -p "$dest/yaml_bak/$profile" || return 1
    for f in GeoIP.dat GeoSite.dat Country.mmdb ASN.mmdb rule_configs; do
        [ ! -e "$MC_HOME/$f" ] || cp -R "$MC_HOME/$f" "$dest/" || return 1
    done
    if [ -d "$MC_HOME/yaml_bak/$profile" ]; then
        cp -R "$MC_HOME/yaml_bak/$profile/." "$dest/yaml_bak/$profile/" || return 1
    fi
    return 0
}

# Emit three tab-separated fields, never shell source. Only top-level commas separate fields.
mc_parse_acl() {
    awk -v logfile="$LOG_FILE" '
    function warn(msg) { print "自定规则第 " NR " 行" msg "，已跳过" >> logfile }
    function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
    {
        sub(/\r$/, "")
        if ($0 == "none" || $0 == "") next
        if (length($0)>32000 || $0 ~ /[[:cntrl:]]/) {warn("过长或含控制字符");next}
        depth=0; a=0; b=0; bad=0
        for (i=1;i<=length($0);i++) {
            c=substr($0,i,1)
            if (c=="(") depth++
            else if (c==")") {depth--;if(depth<0) bad=1}
            else if (c=="," && depth==0) {
                if (!a) a=i
                else if (!b) b=i
                else bad=1
            }
        }
        if (depth || bad) {warn("括号或字段数量错误");next}
        t=trim(substr($0,1,a-1)); v=trim(substr($0,a+1,b-a-1)); g=trim(substr($0,b+1))
        if (!a || !b || !t || !g) {warn("缺类型或出口");next}
        if (!length(v)) {warn("缺内容");next}
        if (t !~ /^(DOMAIN|DOMAIN-SUFFIX|DOMAIN-KEYWORD|DOMAIN-WILDCARD|DOMAIN-REGEX|GEOSITE|IP-CIDR|IP-CIDR6|SRC-IP-CIDR|IP-ASN|SRC-IP-ASN|IP-SUFFIX|SRC-IP-SUFFIX|GEOIP|SRC-GEOIP|DST-PORT|SRC-PORT|IN-TYPE|IN-PORT|IN-USER|IN-NAME|NETWORK|DSCP|SUB-RULE|PROCESS-NAME|PROCESS-PATH|RULE-SET|AND|OR|NOT)$/) {warn("类型不支持");next}
        if (t ~ /^(AND|OR|NOT)$/ && v !~ /^\(.*\)$/) {warn("逻辑条件缺少外层括号");next}
        print t "\t" v "\t" g
    }' "$1"
}

mc_vpn_mark() {
    # Accept an IPv4 address, a three-octet subnet or an address pool.
    awk -F. '
    function oct(s){return s ~ /^[0-9]+$/ && length(s)<=3 && s+0<=255}
    NR==1 && (NF==3 || NF==4) && oct($1) && oct($2) && oct($3) {
        if (NF==4) {
            n=split($4,z,"-")
            if (n>2 || !oct(z[1]) || (n==2 && (!oct(z[2]) || z[1]+0>z[2]+0))) next
        }
        if ($1+0==0 || $1+0>=224) next
        mark=sprintf("0x%02x%02x%02x00/0xffffff00",$1,$2,$3)
    }
    END{if(NR==1 && mark!="") print mark}'
}

mc_mark_ok() {
    case "$1" in
        0x[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]00/0xffffff00) return 0;;
        *) return 1;;
    esac
}
