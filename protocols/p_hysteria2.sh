#!/usr/bin/env bash
# p_hysteria2.sh - Hysteria2 协议模块


add_hysteria2() {
    print_separator
    print_info "添加 Hysteria2 节点"
    
    local default_port=$(generate_random_port)
    local password=$(generate_random_string 12)
    
    prompt_input "请输入监听端口 (UDP)" "$default_port" "port"
    if ! check_port "$port"; then
        print_err "端口 $port 被占用，请更换。"
        return 1
    fi
    
    prepare_udp_node_tls_context
    
    # 构建 inbound JSON
    local inbound_json=$(cat <<EOF
{
  "type": "hysteria2",
  "tag": "hy2-in-$port",
  "listen": "::",
  "listen_port": $port,
  "sniff": true,
  "sniff_override_destination": true,
  "users": [
    {
      "password": "$password"
    }
  ],
  "tls": {
    "enabled": true,
    "alpn": ["h3"],
    "certificate_path": "$UDP_TLS_CERT_FILE",
    "key_path": "$UDP_TLS_KEY_FILE"
  }
}
EOF
)

    # 存入 nodes.json
    local node_id=$(generate_uuid)
    local domain_fields=""
    if [[ -n "$UDP_TLS_DOMAIN" ]]; then
        domain_fields=$(cat <<EOF
  "domain": "$UDP_TLS_DOMAIN",
  "use_domain_host": $UDP_TLS_USE_DOMAIN_HOST,
EOF
)
    fi
    local node_data=$(cat <<EOF
{
  "id": "$node_id",
  "type": "hysteria2",
  "port": $port,
  "password": "$password",
${domain_fields}
  "cert": "$UDP_TLS_CERT_FILE",
  "inbound": $inbound_json
}
EOF
)
    
    add_node "$node_data"
    open_port "$port" "udp"
    
    print_ok "Hysteria2 节点添加成功！"
    rebuild_config
    
    print_separator
    print_info "节点信息："
    echo -e "端口: ${YELLOW}$port${PLAIN}"
    echo -e "密码: ${YELLOW}$password${PLAIN}"
    if [[ -n "$UDP_TLS_DOMAIN" ]]; then
        echo -e "域名 / SNI: ${CYAN}$UDP_TLS_DOMAIN${PLAIN} (真实信任证书)"
    else
        local cert_pin=$(get_self_signed_cert_sha256)
        if [[ -n "$cert_pin" ]]; then
            echo -e "证书指纹 (SHA-256): ${CYAN}$cert_pin${PLAIN}"
        fi
    fi
    print_separator
}
