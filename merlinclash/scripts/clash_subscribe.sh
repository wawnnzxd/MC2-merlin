#!/bin/sh

export KSROOT=/koolshare
# Keep even the response directory and diagnostics private for a read-only run.
if [ "$2" = dryrun ]; then
    umask 077
    dry_root=/tmp/mc2-dryrun.$$
    mkdir "$dry_root" || { echo "dryrun FAIL: temporary directory"; exit 1; }
    trap 'rm -rf "$dry_root"' EXIT
    trap 'exit 1' INT TERM HUP
    export KS_RESP_DIR="$dry_root/resp"
fi
source $KSROOT/scripts/clash_base.sh
. "$KSROOT/scripts/clash_candidate.sh" || exit 1
for key in sub_upload_filename sub_useragent sub_include sub_exclude sub_type sub_rename sub_updatecycle sub_links sub_scv sub_udp sub_tfo sub_emoji set_yamlsel_start set_yamlsel_edit enable; do
    v=$(dbus get "merlinclash_$key") || exit 1
    export "merlinclash_$key=$v"
done
alias echo_date='echo 【$(date +%Y年%m月%d日\ %X)】:'
LOG_FILE=/tmp/upload/merlinclash_log.txt
if [ "$2" = dryrun ]; then LOG_FILE="$dry_root/check.log"; fi
uploadfilename=${merlinclash_sub_upload_filename}
fp=/koolshare/merlinclash/yaml_bak

UA=$(decode_url_link ${merlinclash_sub_useragent})
include=$(decode_url_link ${merlinclash_sub_include})
exclude=$(decode_url_link ${merlinclash_sub_exclude})
if [ "$2" != dryrun ]; then mkdir -p "$fp" || exit 1; fi

get_yaml_name(){
	case "${merlinclash_sub_type}" in
		MCrule)
			_name="MC_"
            rule_file="/koolshare/merlinclash/rule_configs/rule_mc.yaml"
		;;
	    MCrule_No)
			_name="MCN_"
            rule_file="/koolshare/merlinclash/rule_configs/rule_mc_noping.yaml"
		;;
        MCrule_Media)
			_name="MM_"
            rule_file="/koolshare/merlinclash/rule_configs/rule_mcmedia.yaml"
		;;
        MCrule_Media_No)
			_name="MMN_"
            rule_file="/koolshare/merlinclash/rule_configs/rule_mcmedia_noping.yaml"
		;;
        MCrule_Media_AreaU)
			_name="MMU_"
            rule_file="/koolshare/merlinclash/rule_configs/rule_mcmedia_area_urltest.yaml"
		;;
        MCrule_Media_AreaF)
			_name="MMF_"
            rule_file="/koolshare/merlinclash/rule_configs/rule_mcmedia_area_fallback.yaml"
		;;
        MCrule_Custom)
			_name="MCU_"
            rule_file="/koolshare/merlinclash/rule_configs/rule_mc_custom.yaml"
		;;
		APrule)
			_name="AP_"
		;;	
	esac
        
    if [ -z "${merlinclash_sub_rename}" ]; then
        local time=$(date "+%Y%m%d-%H%M%S")
        merlinclash_sub_rename=$(echo $time | awk -F'-' '{print $2}')
    fi
    subscribe_name="${_name}${merlinclash_sub_rename}"
    echo_date "订阅名称为$subscribe_name" >> $LOG_FILE
    
}

# Stage one profile per invocation. Do not expose partially written YAML or providers.
sub_error(){
    echo_date "订阅失败：$1，保留原配置及缓存" >> "$LOG_FILE"
    return 1
}
yaml_download(){
    case "$merlinc_link" in http://*|https://*) ;; *) sub_error "订阅地址无效"; return 1;; esac
    echo_date "开始下载 $subscribe_name" >> "$LOG_FILE"
    if [ -n "$UA" ]; then set -- --user-agent "$UA"; else set --; fi
    curl -fsSkL --connect-timeout 15 --max-time 90 "$@" \
        -o "$raw" "$merlinc_link" 2>"$stage/download.log" || { sub_error "下载失败（curl $?）"; return 1; }
    [ -s "$raw" ] || sub_error "下载结果为空"
}

# Keep MC2's six keys. Never use provider names/URLs as yq program text.
yaml_editpath(){
    local url sum
    yq eval 'explode(.) | pick(["proxies","proxy-providers","proxy-groups","rule-providers","rules","sub-rules"])' "$raw" > "$stage/profile.yaml" 2>"$stage/parse.log" || { sub_error "YAML 解析失败"; return 1; }
    yq eval 'documentIndex' "$stage/profile.yaml" > "$stage/docs" || return 1
    [ "$(wc -l < "$stage/docs")" -eq 1 ] && grep -qx 0 "$stage/docs" || { sub_error "需要单份 YAML 映射"; return 1; }
    yq eval -r '.[] | select(key == "proxy-providers" or key == "rule-providers") | .[] | select(.url != null and .url != "") | .url' "$stage/profile.yaml" > "$stage/urls" || return 1
    : > "$stage/paths" || return 1
    while IFS= read -r url; do
        [ "${#url}" -le 16384 ] || return 1
        sum=$(printf '%s' "$url" | md5sum) || return 1
        jq -cn --arg u "$url" --arg p "./yaml_bak/$subscribe_name/${sum%% *}" '{($u):$p}' >> "$stage/paths" || return 1
    done < "$stage/urls"
    # Walk existing map entries only. Assigning through .missing[]? creates [].
    if [ -s "$stage/paths" ]; then
        jq -s 'add' "$stage/paths" > "$stage/map.yaml" || return 1
        MC_PATHS="$stage/map.yaml" yq eval '
          load(strenv(MC_PATHS)) as $paths |
          (.[] | select(key == "proxy-providers" or key == "rule-providers") | .[] | select(.url != null and .url != "")) |= (.path = $paths[.url])
        ' "$stage/profile.yaml" > "$yaml_tmp" || return 1
    else
        mv -f "$stage/profile.yaml" "$yaml_tmp" || return 1
        return 0
    fi
    # Do not let a path rewrite add or drop any of the six MC2 fields.
    yq eval 'keys | sort | .[]' "$stage/profile.yaml" > "$stage/keys.in" &&
    yq eval 'keys | sort | .[]' "$yaml_tmp" > "$stage/keys.out" &&
    cmp -s "$stage/keys.in" "$stage/keys.out" || { sub_error "路径改写改变了配置字段"; return 1; }
}

# Each destination is replaced within its own filesystem. Restore side files on error.
sub_publish(){
    local rel target
    for rel in "$@"; do
        target="$MC_HOME/$rel"
        [ ! -d "$target" ] || return 1
        if [ -e "$target" ]; then
            cp -p "$target" "$stage/old.$(basename "$rel").${rel%%/*}" || return 1
        fi
    done
    for rel in "$@"; do
        target="$MC_HOME/$rel"
        published="$rel
$published"
        mv -f "$stage/out/$rel" "$target" || return 1
    done
    published=
    created_cache=
}
sub_cleanup(){
    local rel old
    if [ -n "$published" ]; then
        while IFS= read -r rel; do
            [ -n "$rel" ] || continue
            old="$stage/old.$(basename "$rel").${rel%%/*}"
            if [ -f "$old" ]; then
                mv -f "$old" "$MC_HOME/$rel" || { echo_date "回退失败，备份在 $stage" >> "$LOG_FILE"; return 1; }
            else
                rm -f "$MC_HOME/$rel" || return 1
            fi
        done <<ROLLBACK
$published
ROLLBACK
    fi
    [ -z "$created_cache" ] || rmdir "$created_cache" 2>/dev/null || :
    rm -rf "$stage"
}
yaml_prepare(){
    local sandbox="$stage/test" out="$stage/out" name="$subscribe_name.yaml"
    [ -s "$yaml_tmp" ] && yq eval -e '((.proxies | length)>0) or ((.proxy-providers | length)>0)' "$yaml_tmp" >/dev/null 2>&1 || { sub_error "YAML 无效或缺少节点及节点提供者"; return 1; }
    mc_sandbox "$sandbox" "$subscribe_name" || { sub_error "准备隔离校验目录失败"; return 1; }
    if [ -f "$stage/custom/Custom.yaml" ]; then
        cp "$stage/custom/Custom.yaml" "$sandbox/yaml_bak/$subscribe_name/Custom.yaml" || return 1
    fi
    cp "$yaml_tmp" "$sandbox/config.yaml" || return 1
    mc_test "$sandbox/config.yaml" "$sandbox" 30 || { sub_error "clash -t 校验失败或超时"; return 1; }
    if [ "$1" = dryrun ]; then
        sub_dry_report
        return $?
    fi
    mkdir -p "$out/yaml_bak" "$out/yaml_use" || return 1
    cp "$yaml_tmp" "$out/yaml_bak/$name" || return 1
    set -- yaml_bak/yamls.txt
    # Keep a running profile assembled. Only seed the download view for inactive profiles.
    if [ "$subscribe_name" != "$merlinclash_set_yamlsel_start" ] || [ "$merlinclash_enable" != 1 ]; then
        cp "$yaml_tmp" "$out/yaml_use/$name" || return 1
        set -- "$@" "yaml_use/$name"
    fi
    if [ "$_name" = AP_ ]; then
        printf '%s,%s,%s\n' "$merlinclash_sub_updatecycle" "$subscribe_name" "$merlinc_link" > "$out/yaml_bak/$subscribe_name.dlinks" || return 1
        set -- "$@" "yaml_bak/$subscribe_name.dlinks"
    fi
    if [ -f "$stage/custom/Custom.yaml" ]; then
        mkdir -p "$out/yaml_bak/$subscribe_name" || return 1
        cp "$stage/custom/Custom.yaml" "$out/yaml_bak/$subscribe_name/Custom.yaml" || return 1
        set -- "$@" "yaml_bak/$subscribe_name/Custom.yaml"
    fi
    (
        for f in "$fp"/*.yaml; do
            [ -f "$f" ] || continue
            f=${f##*/}
            [ "$f" = "$name" ] || printf '%s\n' "${f%.yaml}" || exit 1
        done
        printf '%s\n' "$subscribe_name"
    ) > "$out/yaml_bak/yamls.txt" || return 1
    if [ ! -d "$fp/$subscribe_name" ]; then
        mkdir "$fp/$subscribe_name" || return 1
        created_cache="$fp/$subscribe_name"
    fi
    sub_publish "$@" "yaml_bak/$name" || { sub_error "提交失败，正在回退"; return 1; }
    ln -sf "$fp/yamls.txt" /tmp/upload/yamls.txt || echo_date "列表链接更新失败，请刷新页面" >> "$LOG_FILE"
    echo_date "订阅成功：$subscribe_name 已通过 YAML 和内核校验" >> "$LOG_FILE"
    return 0
}

parse_and_process_urls() {
    local input_text="$1"
    local config_file="$2"
    local ap_dir="$3"
    local file_name="${4:-""}"
    # 只处理临时目录，禁用链接中的通配符展开
    set -f
    # 计数器
    local count=1
    local url name ua_tmp
    
    # 临时保存IFS
    local OLDIFS="$IFS"
    IFS='|'
    
    # 处理每个链接
    for item in $input_text; do
        # 清理和提取
        item=$(echo "$item" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        local file_name="AP${count}"
        # 初始化 ua_tmp
        ua_tmp=""
        # 提取 <xxx> 中的内容到 ua_tmp
        if echo "$item" | grep -q '<'; then
            ua_tmp=$(echo "$item" | sed 's/.*<\([^>]*\)>.*/\1/')
        fi
        if echo "$item" | grep -q '('; then
            url=$(echo "$item" | sed 's/<[^>]*>//g;s/(.*)$//;s/[[:space:]]*$//')
            name=$(echo "$item" | sed 's/.*(\([^)]*\)).*/\1/;s/^[[:space:]]*//')
        else
            url=$(echo "$item" | sed 's/<[^>]*>//g')
            name="AP${count}"
        fi
        
        # 根据协议处理
        case "$url" in
            http://*|https://*)
                # HTTP/HTTPS处理
                echo_date "🟠识别到链接${count}为订阅链接，处理中~" >> $LOG_FILE
                process_http_link "$url" "$name" "$ap_dir" "$file_name" "$ua_tmp" || return 1
                ;;
            [a-zA-Z0-9]*://*)
                # 其他协议处理
                echo_date "🟠识别到链接${count}为节点链接，处理中~" >> $LOG_FILE
                mkdir -p "$ap_dir"
                process_other_link "$url" "$name" "$config_file" || return 1
                ;;
            *)
                sub_error "第 $count 个订阅链接无效"; return 1
                ;;
        esac
        
        count=$((count + 1))
    done
    
    IFS="$OLDIFS"
    
    local total=$((count - 1))
    echo_date "🟢处理完成，共处理$total 个订阅" >> $LOG_FILE
    set +f
    [ "$total" -gt 0 ]
}

# HTTP链接处理函数
process_http_link() {
    local url="$1"
    local name="$2"
    local ap_dir="$3"
    local file_name="$4"
    local ua_tmp="$5"
    local yamltmp_file="$stage/merged.yaml"
    local path="./yaml_bak/${subscribe_name}/${file_name}.yaml"

    [ -s "$yamltmp_file" ] || echo '{}' > "$yamltmp_file" || return 1
    local ua="$UA"
    [ -z "$ua_tmp" ] || ua=$ua_tmp
    MC_NAME=$name MC_URL=$url MC_PATH=$path MC_RATE=$merlinclash_sub_updatecycle \
    MC_UA=$ua MC_IN=$include MC_OUT=$exclude MC_SCV=$merlinclash_sub_scv \
    MC_UDP=$merlinclash_sub_udp MC_TFO=$merlinclash_sub_tfo \
    yq eval -i '
      .proxy-providers[strenv(MC_NAME)] = {
        "type":"http","url":strenv(MC_URL),"path":strenv(MC_PATH),
        "interval":strenv(MC_RATE),"proxy":"DIRECT",
        "override":{"additional-suffix":(" ["+strenv(MC_NAME)+"]")}
      } |
      (.proxy-providers[strenv(MC_NAME)] | select(strenv(MC_UA)!="")).header.User-Agent = [strenv(MC_UA)] |
      (.proxy-providers[strenv(MC_NAME)] | select(strenv(MC_IN)!="")).filter = strenv(MC_IN) |
      (.proxy-providers[strenv(MC_NAME)] | select(strenv(MC_OUT)!="")).exclude-filter = strenv(MC_OUT) |
      (.proxy-providers[strenv(MC_NAME)] | select(strenv(MC_SCV)=="1")).override.skip-cert-verify = true |
      (.proxy-providers[strenv(MC_NAME)] | select(strenv(MC_UDP)=="1")).override.udp = true |
      (.proxy-providers[strenv(MC_NAME)] | select(strenv(MC_TFO)=="1")).override.tfo = true
    ' "$yamltmp_file" || return 1
    echo_date "🟢写入完成" >> $LOG_FILE
}

# 其他协议链接处理函数
process_other_link() {
    local url="$1"
    local name="$2"
    local config_file="$3"
    echo_date "节点名称：$name" >> $LOG_FILE

    echo_date "🟢节点写入完成" >> $LOG_FILE
    
    # 写入链接
    printf '%s\n' "$url" >> "$config_file"
}

# 机场规则链接处理
aprule_links() {
    merlinc_link=""
    local input="$1"
    local count=1
    local links=""
    
    # 清理输入
    input=$(echo "$input" | tr -d '\r\n')

    if echo "$input" | grep -q '|'; then
        echo_date "🔺当使用机场规则时，合并订阅不可用，准备取第一个可用订阅链接" >> "$LOG_FILE"
    fi
    
    # 使用IFS分割字符串，避免子shell问题
    OLDIFS="$IFS"
    IFS='|'
    
    for item in $input; do
        # 提取URL（移除 <xxx> 和 (xxx) 部分）
        url=$(echo "$item" | sed 's/<[^>]*>//g;s/(.*//;s/[[:space:]]*$//')
        
        # 输出结果
        if [ -n "$url" ]; then
            # 检查是否为第一个HTTP/HTTPS链接
            if [ -z "$links" ] && echo "$url" | grep -q '^https\?://'; then
                links="$url"
            fi
            
            count=$((count + 1))
        fi
    done
    
    IFS="$OLDIFS"
    
    # 输出links和总数
    if [ -n "$links" ]; then
        merlinc_link="$links"
    else
        echo_date "❌未能解析到可用订阅链接" >> "$LOG_FILE"
        echo_date "使用机场规则只支持http(s)://开头的订阅地址，不支持vmess://等开头的节点订阅" >> "$LOG_FILE"
        echo_date "❌请确认您的订阅地址正确，退出！！" >> "$LOG_FILE"
        return 1
    fi
    
    return 0
}

# 合并配置文件
yaml_merge(){
    echo_date ------------------------ 📌合并配置 ------------------------ >> $LOG_FILE
    local yamltmp_file="$stage/merged.yaml"
    local yaml_file="$yaml_tmp"
    local custom_file="$stage/custom/Custom.yaml"
    local custom_path="./yaml_bak/${subscribe_name}/Custom.yaml"

    if [ ! -f "$yamltmp_file" ]; then
        echo "" > "$yamltmp_file" || return 1
    fi

    #写入自定节点provider
    if [ -f "$custom_file" ]; then
        echo_date "🟠检测到节点链接文件，写入Custom Provider信息" >> $LOG_FILE
        yq eval ".proxy-providers.Custom.type = \"file\"" -i "$yamltmp_file" || return 1
        MC_PATH=$custom_path yq eval '.proxy-providers.Custom.path = strenv(MC_PATH)' -i "$yamltmp_file" || return 1
        # yq eval ".proxy-providers.Custom.health-check.enable = false" -i "$yamltmp_file"
        yq eval ".proxy-providers.Custom.override.additional-suffix = \" [Custom]\"" -i "$yamltmp_file" || return 1
            # 复写部分
        if [ "${merlinclash_sub_scv}" == "1" ]; then
            yq eval ".proxy-providers.Custom.override.skip-cert-verify = true" -i "$yamltmp_file" || return 1
        fi
        if [ "${merlinclash_sub_udp}" == "1" ]; then
            yq eval ".proxy-providers.Custom.override.udp = true" -i "$yamltmp_file" || return 1
        fi
        if [ "${merlinclash_sub_tfo}" == "1" ]; then
            yq eval ".proxy-providers.Custom.override.tfo = true" -i "$yamltmp_file" || return 1
        fi
    fi
    if [ "$merlinclash_sub_emoji" = 1 ] && [ -s "$yamltmp_file" ]; then
        yq eval 'has("proxy-providers")' "$yamltmp_file" > "$stage/has-provider" || return 1
    fi
    if [ -f "$stage/has-provider" ] && grep -qx true "$stage/has-provider"; then
        yq eval '(.[] | select(key == "proxy-providers") | .[]).override.<< alias = "emoji_rename"' -i "$yamltmp_file" || return 1
        cat /koolshare/merlinclash/rule_configs/emoji.yaml $yamltmp_file >> ${yamltmp_file}.tmp && mv ${yamltmp_file}.tmp $yamltmp_file || return 1
    fi
    # 合并文件 
    sed -i '$a' $yamltmp_file || return 1
    cat $rule_file >> $yamltmp_file || return 1
    mv -f "$yamltmp_file" "$yaml_file" || return 1
    # yq -n 'load("$yamltmp_file") * load("$rule_file")' > "$yaml_file"

    echo_date "配置文件合并完成" >> $LOG_FILE
}

# Compare files without printing any subscription data or URLs.
# Count added and removed lines separately; a replacement contributes two lines.
sub_diff_count(){
    local rc=0
    diff -U 0 "$1" "$2" > "$stage/delta" || rc=$?
    [ "$rc" -le 1 ] || return 1
    awk 'NR>2 && /^-/ {minus++} NR>2 && /^\+/ {plus++}
         END {print "added=" plus+0 " removed=" minus+0 " diff_lines=" plus+minus}' "$stage/delta"
}

sub_dry_report(){
    local old="$fp/$subscribe_name.yaml" key src side result=0
    echo "dryrun profile=$subscribe_name clash -t PASS"
    [ -s "$old" ] || { echo "no baseline: yaml_bak missing"; return 1; }
    sub_diff_count "$old" "$yaml_tmp" || return 1
    # Normalise each present value separately. A missing key is not a null value.
    for key in proxies proxy-providers proxy-groups rule-providers rules sub-rules; do
        for src in "$old" "$yaml_tmp"; do
            if [ "$src" = "$old" ]; then side=old; else side=new; fi
            MC_FIELD="$key" yq eval 'has(strenv(MC_FIELD))' "$src" > "$stage/$side.has" || return 1
            if grep -qx true "$stage/$side.has"; then
                MC_FIELD="$key" yq eval '.[strenv(MC_FIELD)] | ... style="" | sort_keys(..)' "$src" > "$stage/$side.value" || return 1
            fi
        done
        if ! cmp -s "$stage/old.has" "$stage/new.has"; then
            echo "$key presence differs"
            result=1
        elif grep -qx false "$stage/old.has"; then
            echo "$key absent-both"
        elif cmp -s "$stage/old.value" "$stage/new.value"; then
            echo "$key same"
        else
            echo "$key differs"
            result=1
        fi
    done
    yq eval 'keys | sort | .[]' "$old" > "$stage/old.keys" || return 1
    yq eval 'keys | sort | .[]' "$yaml_tmp" > "$stage/new.keys" || return 1
    cmp -s "$stage/old.keys" "$stage/new.keys" || result=1
    if [ "$result" = 0 ]; then echo "normalized_equal=yes"; else echo "normalized_equal=no"; fi
    return 0
}


# Do not defer cleanup of local variables to a subshell EXIT trap.
# Preserve the transaction journal through a signal, including mid-publish.
sub_finish_stage(){
    [ "$stage_owned" = 1 ] || return 0
    case "$stage" in "$fp/.candidate.$$"|"/tmp/mc2-dryrun.$$/stage") ;; *) return 1;; esac
    sub_cleanup || return 1
    stage_owned=0
}
sub_exit(){
    trap '' HUP INT TERM
    sub_finish_stage || echo_date "暂存目录清理失败" >> "$LOG_FILE"
    if [ "$is_dry" = 1 ]; then
        rm -rf "/tmp/mc2-dryrun.$$"
    else
        unset_lock
    fi
}
stage_profile(){
    local raw yaml_tmp _name=""
    raw="$stage/input"
    case "$1" in
        upload)
            case "$uploadfilename" in *.yaml) ;; *) sub_error "文件名须以 .yaml 结尾"; return 1;; esac
            subscribe_name=${uploadfilename%.yaml}
            ;;
        subscribe) get_yaml_name || return 1; [ -n "$_name" ] || { sub_error "未知订阅类型"; return 1; } ;;
        update) subscribe_name=$merlinclash_set_yamlsel_edit ;;
        cron|dryrun) subscribe_name=$merlinclash_set_yamlsel_start ;;
        *) return 1 ;;
    esac
    mc_name_ok "$subscribe_name" || { sub_error "无效的配置名"; return 1; }
    yaml_tmp="$stage/candidate.yaml"
    case "$1" in
        upload)
            cp "/tmp/upload/$uploadfilename" "$raw" || { sub_error "读取上传文件失败"; return 1; }
            yaml_editpath || { sub_error "YAML 处理失败"; return 1; } ;;
        subscribe)
            subscribe_links=$(decode_url_link "$merlinclash_sub_links") || return 1
            if [ "$_name" = AP_ ]; then
                aprule_links "$subscribe_links" && yaml_download || return 1
                yaml_editpath || { sub_error "YAML 处理失败"; return 1; }
            else
                mkdir "$stage/custom" || return 1
                parse_and_process_urls "$subscribe_links" "$stage/custom/Custom.yaml" "$stage/custom" && yaml_merge || return 1
            fi ;;
        cron|update|dryrun)
            merlinc_link=$(awk -F, 'NR==1 {sub(/^[^,]*,[^,]*,/,"");print;exit}' "$fp/$subscribe_name.dlinks") || { sub_error "读取订阅字典失败"; return 1; }
            yaml_download || return 1
            yaml_editpath || { sub_error "YAML 处理失败"; return 1; } ;;
    esac
    yaml_prepare "$1" || return 1
}
stage_transaction(){
    local tx_rc=0 old_mask
    old_mask=$(umask)
    umask 077
    stage_owned=0
    published=
    created_cache=
    is_dry=0
    if [ "$1" = dryrun ]; then
        is_dry=1
        stage="$dry_root/stage"
    else
        stage="$fp/.candidate.$$"
    fi
    trap 'sub_exit' EXIT
    trap 'exit 1' HUP INT TERM
    if [ "$is_dry" = 0 ]; then
        exec 9>/tmp/mc2-candidate.lock
        flock -n 9 || { sub_error "另有订阅或重载任务"; return 1; }
    fi
    mkdir "$stage" || { sub_error "无法建立临时目录"; return 1; }
    stage_owned=1
    stage_profile "$1" || tx_rc=1
    sub_finish_stage || { sub_error "清理或回退失败"; return 1; }
    if [ "$is_dry" = 0 ]; then exec 9>&-; fi
    umask "$old_mask"
    return "$tx_rc"
}
case "$2" in
    dryrun)
        if stage_transaction dryrun 2>"$dry_root/diagnostics"; then
            exit 0
        else
            echo 'dryrun FAIL: candidate not applied'
            if [ -f "$LOG_FILE" ]; then tail -n 3 "$LOG_FILE"; fi
            exit 1
        fi ;;
    upload|subscribe|update|cron)
        if [ "$2" != cron ]; then
            : > "$LOG_FILE" || exit 1
            http_response "$1"
        fi
        set_lock
        rc=0
        if stage_transaction "$2" >> "$LOG_FILE" 2>&1; then
            if [ "$merlinclash_enable" = 1 ] && { [ "$2" = cron ] || { [ "$2" = update ] && [ "$merlinclash_set_yamlsel_edit" = "$merlinclash_set_yamlsel_start" ]; }; }; then
                echo_date "更新成功，按原流程重启应用新配置" >> "$LOG_FILE"
                sh /koolshare/scripts/clash_config.sh restart restart || rc=1
            fi
        else
            rc=1
            echo_date "订阅未应用：请检查上方的下载、校验或写入错误，未重启内核" >> "$LOG_FILE"
            [ "$2" != cron ] || logger "Magic Catling 定时订阅失败"
        fi
        unset_lock
        trap - INT TERM EXIT
        echo BBABBBBC >> "$LOG_FILE"
        exit "$rc" ;;
esac
