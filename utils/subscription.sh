#!/usr/bin/env bash
# subscription.sh - 订阅与节点分享链接生成

_SUB_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
declare -F print_info >/dev/null 2>&1 || source "$_SUB_DIR/../lib/ui.sh"
declare -F get_ipv4 >/dev/null 2>&1 || source "$_SUB_DIR/../lib/system.sh"
declare -F generate_random_port >/dev/null 2>&1 || source "$_SUB_DIR/../lib/common.sh"
declare -F get_all_nodes >/dev/null 2>&1 || source "$_SUB_DIR/../lib/config.sh"
declare -F open_port >/dev/null 2>&1 || source "$_SUB_DIR/../utils/firewall.sh"
declare -F get_self_signed_cert_sha256 >/dev/null 2>&1 || source "$_SUB_DIR/../utils/cert.sh"
unset _SUB_DIR

ARGO_ISP_ENTRIES=(
    "电信优化:ct.386638.xyz"
    "移动优化:cm.386638.xyz"
    "联通优化:cu.386638.xyz"
)

# 构造单个 VMess-Argo URI
build_vmess_uri() {
    local ps=$1
    local add=$2
    local uuid=$3
    local domain=$4
    local path=$5
    local json_str="{\"v\":\"2\",\"ps\":\"${ps}\",\"add\":\"${add}\",\"port\":\"443\",\"id\":\"${uuid}\",\"aid\":\"0\",\"scy\":\"auto\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"${domain}\",\"path\":\"${path}\",\"tls\":\"tls\",\"sni\":\"${domain}\",\"alpn\":\"http/1.1\",\"fp\":\"chrome\"}"
    local b64
    b64=$(echo -n "$json_str" | base64 -w 0 2>/dev/null || echo -n "$json_str" | base64 | tr -d '\r\n')
    echo "vmess://${b64}"
}

# 构造单条 Argo 节点 URI（按运营商优选入口输出）
build_argo_uri_for_entry() {
    local sub_type=$1
    local uuid=$2
    local domain=$3
    local path=$4
    local label=$5
    local cdn_host=$6

    if [[ "$sub_type" == "vmess" ]]; then
        build_vmess_uri "VMESS-Argo-${label}" "$cdn_host" "$uuid" "$domain" "$path"
    else
        echo "vless://${uuid}@${cdn_host}:443?encryption=none&security=tls&sni=${domain}&fp=chrome&alpn=http%2F1.1&type=ws&host=${domain}&path=${path}#VLESS-Argo-${label}"
    fi
}

# 解析 Hysteria2 / TUIC 节点的连接地址、SNI 与信任证书状态
resolve_udp_node_endpoint() {
    local node_json=$1
    local default_ip=$2
    local node_domain node_cert use_dom_host

    node_domain=$(echo "$node_json" | jq -r '.domain // empty')
    node_cert=$(echo "$node_json" | jq -r '.cert // empty')
    use_dom_host=$(echo "$node_json" | jq -r 'if .use_domain_host == false then "false" else "true" end')

    local active_domain_cert="${DOMAIN_CERT_DIR:-/etc/node-manager/certs/domain}/cert.pem"
    if [[ -n "$node_domain" && "$node_cert" == "$active_domain_cert" && -s "$node_cert" ]]; then
        UDP_EP_TRUSTED=1
        UDP_EP_SNI="$node_domain"
        if [[ "$use_dom_host" == "true" ]]; then
            UDP_EP_HOST="$node_domain"
        else
            UDP_EP_HOST="$default_ip"
        fi
    else
        UDP_EP_TRUSTED=0
        UDP_EP_HOST="$default_ip"
        UDP_EP_SNI="bing.com"
    fi
}

# 解析订阅服务可用的 HTTPS 证书与对外访问地址
resolve_subscription_tls_endpoint() {
    local ip
    ip=$(get_ipv4)
    if [[ -z "$ip" ]]; then
        ip=$(get_ipv6)
    fi

    SUB_PROTO="http"
    SUB_HOST="$ip"
    SUB_CERT_ARG=""

    if declare -F is_domain_cert_ready >/dev/null 2>&1 && is_domain_cert_ready; then
        local bdom
        bdom=$(get_bound_domain)
        if [[ -n "$bdom" ]] && domain_resolves_to_local_ip "$bdom"; then
            SUB_PROTO="https"
            SUB_HOST="$bdom"
            SUB_CERT_ARG="$DOMAIN_CERT_DIR/cert.pem $DOMAIN_CERT_DIR/key.pem"
            return 0
        fi
    fi

    local cert_dir="/etc/node-manager/certs/zerossl_ip"
    if [[ -f "$cert_dir/cert.pem" && -f "$cert_dir/key.pem" ]]; then
        SUB_PROTO="https"
        if [[ -f "$cert_dir/domain.txt" ]]; then
            SUB_HOST=$(cat "$cert_dir/domain.txt")
        fi
        SUB_CERT_ARG="$cert_dir/cert.pem $cert_dir/key.pem"
    fi
}

get_node_uri() {
    local node_json=$1
    local type=$(echo "$node_json" | jq -r '.type')
    
    local ip=$(get_ipv4)
    if [[ -z "$ip" ]]; then
        ip=$(get_ipv6)
    fi
    
    local uri=""
    
    if [[ "$type" == "vless-reality" ]]; then
        local uuid=$(echo "$node_json" | jq -r '.uuid')
        local port=$(echo "$node_json" | jq -r '.port')
        local server_name=$(echo "$node_json" | jq -r '.server_names[0]')
        local public_key=$(echo "$node_json" | jq -r '.public_key')
        local short_id=$(echo "$node_json" | jq -r '.short_id')
        
        uri="vless://${uuid}@${ip}:${port}?security=reality&encryption=none&pbk=${public_key}&fp=ios&type=tcp&flow=xtls-rprx-vision&sni=${server_name}&sid=${short_id}#VLESS-Reality-仅限优化线路"
    
    elif [[ "$type" == "hysteria2" ]]; then
        local password=$(echo "$node_json" | jq -r '.password')
        local port=$(echo "$node_json" | jq -r '.port')
        resolve_udp_node_endpoint "$node_json" "$ip"
        if [[ "$UDP_EP_TRUSTED" -eq 1 ]]; then
            uri="hysteria2://${password}@${UDP_EP_HOST}:${port}/?sni=${UDP_EP_SNI}#Hysteria2"
        else
            local cert_pin=$(get_self_signed_cert_sha256)
            local pin_arg=""
            if [[ -n "$cert_pin" ]]; then
                pin_arg="&pinSHA256=${cert_pin}&pinnedPeerCertSha256=${cert_pin}"
            fi
            uri="hysteria2://${password}@${UDP_EP_HOST}:${port}/?insecure=1${pin_arg}&sni=${UDP_EP_SNI}#Hysteria2"
        fi
    
    elif [[ "$type" == "tuic" ]]; then
        local uuid=$(echo "$node_json" | jq -r '.uuid')
        local password=$(echo "$node_json" | jq -r '.password')
        local port=$(echo "$node_json" | jq -r '.port')
        resolve_udp_node_endpoint "$node_json" "$ip"
        if [[ "$UDP_EP_TRUSTED" -eq 1 ]]; then
            uri="tuic://${uuid}:${password}@${UDP_EP_HOST}:${port}/?sni=${UDP_EP_SNI}&alpn=h3#TUIC"
        else
            local cert_pin=$(get_self_signed_cert_sha256)
            local pin_arg=""
            if [[ -n "$cert_pin" ]]; then
                pin_arg="&pinSHA256=${cert_pin}&pinnedPeerCertSha256=${cert_pin}"
            fi
            uri="tuic://${uuid}:${password}@${UDP_EP_HOST}:${port}/?sni=${UDP_EP_SNI}&alpn=h3&allow_insecure=1${pin_arg}#TUIC"
        fi
        
    elif [[ "$type" == "argo" ]]; then
        local uuid=$(echo "$node_json" | jq -r '.uuid')
        local domain=$(echo "$node_json" | jq -r '.domain')
        local path=$(echo "$node_json" | jq -r '.path')
        local sub_type=$(echo "$node_json" | jq -r '.sub_type // "vless"')
        
        local lines=""
        for entry in "${ARGO_ISP_ENTRIES[@]}"; do
            local label="${entry%%:*}"
            local cdn_host="${entry#*:}"
            local line_uri
            line_uri=$(build_argo_uri_for_entry "$sub_type" "$uuid" "$domain" "$path" "$label" "$cdn_host")
            if [[ -z "$lines" ]]; then
                lines="$line_uri"
            else
                lines="${lines}"$'\n'"${line_uri}"
            fi
        done
        uri="$lines"
    fi
    
    echo "$uri"
}

setup_subscription_server() {
    local sub_info_file="/etc/node-manager/database/sub_info.json"
    local port
    local token
    
    if [[ -f "$sub_info_file" ]]; then
        port=$(jq -r '.port' "$sub_info_file")
        token=$(jq -r '.token' "$sub_info_file")
    else
        port=$(generate_random_port)
        token=$(generate_random_string 32)
        mkdir -p "$(dirname "$sub_info_file")"
        cat > "$sub_info_file" <<EOF
{
  "port": $port,
  "token": "$token"
}
EOF
        open_port "$port" "tcp"
    fi
    
    local sub_file="/etc/node-manager/output/sub.txt"
    local script_file="/usr/local/NodeManager/utils/sub_server.py"
    
    resolve_subscription_tls_endpoint
    local cert_arg="$SUB_CERT_ARG"
    
    local service_file="/etc/systemd/system/node-manager-sub.service"
    local desired_unit
    desired_unit=$(cat <<EOF
[Unit]
Description=Node Manager Subscription Server
After=network.target

[Service]
Type=simple
ExecStart=/usr/bin/python3 $script_file $port $token $sub_file $cert_arg
Restart=always
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF
)
    local need_restart=0
    if [[ ! -f "$service_file" ]] || [[ "$(cat "$service_file" 2>/dev/null)" != "$desired_unit" ]]; then
        printf '%s\n' "$desired_unit" > "$service_file"
        systemctl daemon-reload
        systemctl enable node-manager-sub >/dev/null 2>&1
        need_restart=1
    elif ! systemctl is-active node-manager-sub >/dev/null 2>&1; then
        need_restart=1
    fi
    
    if [[ $need_restart -eq 1 ]]; then
        systemctl restart node-manager-sub >/dev/null 2>&1
    fi
}

show_all_nodes() {
    local nodes=$(get_all_nodes)
    if [[ -z "$nodes" ]]; then
        print_warn "当前没有任何节点，请先添加。"
        return
    fi
    
    print_separator
    print_info "所有节点分享链接："
    echo ""
    
    local sub_content=""
    local hy2_nodes=()
    local reality_nodes=()
    local other_direct_nodes=()
    local argo_vless_nodes=()
    local argo_vmess_nodes=()
    
    while read -r node; do
        [[ -z "$node" ]] && continue
        local ntype=$(echo "$node" | jq -r '.type')
        if [[ "$ntype" == "argo" ]]; then
            local sub_type=$(echo "$node" | jq -r '.sub_type // "vless"')
            if [[ "$sub_type" == "vmess" ]]; then
                argo_vmess_nodes+=("$node")
            else
                argo_vless_nodes+=("$node")
            fi
        elif [[ "$ntype" == "hysteria2" ]]; then
            hy2_nodes+=("$node")
        elif [[ "$ntype" == "vless-reality" ]]; then
            reality_nodes+=("$node")
        else
            other_direct_nodes+=("$node")
        fi
    done <<< "$nodes"
    
    # 直连节点固定输出顺序：Hysteria2 -> VLESS-Reality -> 其他 (TUIC)
    local ordered_direct_nodes=("${hy2_nodes[@]}" "${reality_nodes[@]}" "${other_direct_nodes[@]}")
    for node in "${ordered_direct_nodes[@]}"; do
        local uri=$(get_node_uri "$node")
        if [[ -n "$uri" ]]; then
            echo -e "${GREEN}${uri}${PLAIN}"
            sub_content="${sub_content}${uri}\n"
        fi
    done
    
    # Argo 按运营商分组排序（电信两个、移动两个、联通两个排在一起）
    local ordered_argo_nodes=("${argo_vless_nodes[@]}" "${argo_vmess_nodes[@]}")
    if [[ ${#ordered_argo_nodes[@]} -gt 0 ]]; then
        for entry in "${ARGO_ISP_ENTRIES[@]}"; do
            local label="${entry%%:*}"
            local cdn_host="${entry#*:}"
            for node in "${ordered_argo_nodes[@]}"; do
                local uuid=$(echo "$node" | jq -r '.uuid')
                local domain=$(echo "$node" | jq -r '.domain')
                local path=$(echo "$node" | jq -r '.path')
                local sub_type=$(echo "$node" | jq -r '.sub_type // "vless"')
                local uri
                uri=$(build_argo_uri_for_entry "$sub_type" "$uuid" "$domain" "$path" "$label" "$cdn_host")
                if [[ -n "$uri" ]]; then
                    echo -e "${GREEN}${uri}${PLAIN}"
                    sub_content="${sub_content}${uri}\n"
                fi
            done
        done
    fi
    
    # 原子写入 Clash YAML，防止读取到半成品文件
    local clash_file="/etc/node-manager/output/clash.yaml"
    mkdir -p "$(dirname "$clash_file")"
    local clash_tmp
    clash_tmp=$(mktemp -p "$(dirname "$clash_file")")
    cat > "$clash_tmp" <<EOF
port: 7890
socks-port: 7891
allow-lan: true
mode: rule
log-level: info
ipv6: false
external-controller: 127.0.0.1:9090
dns:
  enable: true
  listen: 0.0.0.0:1053
  ipv6: false
  default-nameserver:
    - 223.5.5.5
    - 114.114.114.114
  nameserver:
    - https://dns.alidns.com/dns-query
    - https://doh.pub/dns-query

proxies:
EOF
    local proxy_names=""
    local ip=$(get_ipv4)
    if [[ -z "$ip" ]]; then
        ip=$(get_ipv6)
    fi
    for node in "${ordered_direct_nodes[@]}"; do
        local type=$(echo "$node" | jq -r '.type')
        if [[ "$type" == "vless-reality" ]]; then
            local uuid=$(echo "$node" | jq -r '.uuid')
            local port=$(echo "$node" | jq -r '.port')
            local server_name=$(echo "$node" | jq -r '.server_names[0]')
            local public_key=$(echo "$node" | jq -r '.public_key')
            local short_id=$(echo "$node" | jq -r '.short_id')
            cat >> "$clash_tmp" <<EOF
  - name: "VLESS-Reality-仅限优化线路-$port"
    type: vless
    server: $ip
    port: $port
    uuid: $uuid
    network: tcp
    tls: true
    udp: true
    flow: xtls-rprx-vision
    servername: $server_name
    client-fingerprint: ios
    reality-opts:
      public-key: $public_key
      short-id: $short_id
EOF
            proxy_names="${proxy_names}\n      - \"VLESS-Reality-仅限优化线路-$port\""
        elif [[ "$type" == "hysteria2" ]]; then
            local password=$(echo "$node" | jq -r '.password')
            local port=$(echo "$node" | jq -r '.port')
            resolve_udp_node_endpoint "$node" "$ip"
            if [[ "$UDP_EP_TRUSTED" -eq 1 ]]; then
                cat >> "$clash_tmp" <<EOF
  - name: "Hysteria2-$port"
    type: hysteria2
    server: $UDP_EP_HOST
    port: $port
    password: $password
    sni: $UDP_EP_SNI
    skip-cert-verify: false
EOF
            else
                local cert_pin=$(get_self_signed_cert_sha256)
                cat >> "$clash_tmp" <<EOF
  - name: "Hysteria2-$port"
    type: hysteria2
    server: $UDP_EP_HOST
    port: $port
    password: $password
    sni: $UDP_EP_SNI
    skip-cert-verify: true
EOF
                if [[ -n "$cert_pin" ]]; then
                    echo "    ca-fingerprint: $cert_pin" >> "$clash_tmp"
                fi
            fi
            proxy_names="${proxy_names}\n      - \"Hysteria2-$port\""
        elif [[ "$type" == "tuic" ]]; then
            local uuid=$(echo "$node" | jq -r '.uuid')
            local password=$(echo "$node" | jq -r '.password')
            local port=$(echo "$node" | jq -r '.port')
            resolve_udp_node_endpoint "$node" "$ip"
            if [[ "$UDP_EP_TRUSTED" -eq 1 ]]; then
                cat >> "$clash_tmp" <<EOF
  - name: "TUIC-$port"
    type: tuic
    server: $UDP_EP_HOST
    port: $port
    uuid: $uuid
    password: $password
    sni: $UDP_EP_SNI
    alpn: [h3]
    skip-cert-verify: false
EOF
            else
                local cert_pin=$(get_self_signed_cert_sha256)
                cat >> "$clash_tmp" <<EOF
  - name: "TUIC-$port"
    type: tuic
    server: $UDP_EP_HOST
    port: $port
    uuid: $uuid
    password: $password
    sni: $UDP_EP_SNI
    alpn: [h3]
    skip-cert-verify: true
EOF
                if [[ -n "$cert_pin" ]]; then
                    echo "    ca-fingerprint: $cert_pin" >> "$clash_tmp"
                fi
            fi
            proxy_names="${proxy_names}\n      - \"TUIC-$port\""
        fi
    done
    
    # Clash YAML 同步按运营商分组输出 Argo 节点
    if [[ ${#ordered_argo_nodes[@]} -gt 0 ]]; then
        for entry in "${ARGO_ISP_ENTRIES[@]}"; do
            local label="${entry%%:*}"
            local cdn_host="${entry#*:}"
            for node in "${ordered_argo_nodes[@]}"; do
                local uuid=$(echo "$node" | jq -r '.uuid')
                local domain=$(echo "$node" | jq -r '.domain')
                local path=$(echo "$node" | jq -r '.path')
                local sub_type=$(echo "$node" | jq -r '.sub_type // "vless"')
                if [[ "$sub_type" == "vmess" ]]; then
                    local pname="VMESS-Argo-${label}"
                    cat >> "$clash_tmp" <<EOF
  - name: "$pname"
    type: vmess
    server: $cdn_host
    port: 443
    uuid: $uuid
    alterId: 0
    cipher: auto
    network: ws
    tls: true
    udp: true
    servername: $domain
    alpn:
      - http/1.1
    client-fingerprint: chrome
    ws-opts:
      path: "$path"
      headers:
        Host: $domain
EOF
                    proxy_names="${proxy_names}\n      - \"$pname\""
                else
                    local pname="VLESS-Argo-${label}"
                    cat >> "$clash_tmp" <<EOF
  - name: "$pname"
    type: vless
    server: $cdn_host
    port: 443
    uuid: $uuid
    network: ws
    tls: true
    udp: true
    servername: $domain
    alpn:
      - http/1.1
    client-fingerprint: chrome
    ws-opts:
      path: "$path"
      headers:
        Host: $domain
EOF
                    proxy_names="${proxy_names}\n      - \"$pname\""
                fi
            done
        done
    fi
    
    cat >> "$clash_tmp" <<EOF

proxy-groups:
  - name: PROXY
    type: select
    proxies:$(echo -e "$proxy_names")

rules:
  - GEOSITE,CN,DIRECT
  - GEOIP,LAN,DIRECT,no-resolve
  - GEOIP,CN,DIRECT
  - MATCH,PROXY
EOF
    mv "$clash_tmp" "$clash_file"
    
    print_separator
    
    # 原子写入 Base64 订阅
    local base64_sub
    base64_sub=$(echo -ne "$sub_content" | base64 -w 0 2>/dev/null || echo -ne "$sub_content" | base64 | tr -d '\r\n')
    local sub_file="/etc/node-manager/output/sub.txt"
    mkdir -p "$(dirname "$sub_file")"
    local sub_tmp
    sub_tmp=$(mktemp -p "$(dirname "$sub_file")")
    echo "$base64_sub" > "$sub_tmp"
    mv "$sub_tmp" "$sub_file"
    
    print_info "订阅内容已保存至: $sub_file"
    echo -e "Base64 格式订阅 (可直接导入客户端):\n${YELLOW}${base64_sub}${PLAIN}"
    print_separator
    
    # 确保订阅分发服务在线 (配置未变化时不重复重启)
    setup_subscription_server
    local sub_info_file="/etc/node-manager/database/sub_info.json"
    if [[ -f "$sub_info_file" ]]; then
        local port=$(jq -r '.port' "$sub_info_file")
        local token=$(jq -r '.token' "$sub_info_file")
        resolve_subscription_tls_endpoint
        local protocol="$SUB_PROTO"
        local host="$SUB_HOST"
        local sub_url="${protocol}://${host}:${port}/${token}"
        print_info "【全新功能】专属私密自动订阅链接："
        echo -e "${GREEN}${sub_url}${PLAIN}"
        echo -e "请将上方链接导入到 Clash / V2rayN / Shadowrocket 中，即可实现节点自动更新！"
        
        if command -v qrencode >/dev/null 2>&1; then
            echo ""
            print_info "手机客户端 (小火箭/NekoBox) 可直接扫描下方二维码导入订阅："
            qrencode -t ANSIUTF8 "$sub_url"
        fi
        
        print_separator
    fi
}
