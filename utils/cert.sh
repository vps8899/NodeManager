#!/usr/bin/env bash
# cert.sh - 证书生成与域名管理 (自签名 / Let's Encrypt IP / 域名 HTTP-01 & Cloudflare DNS-01)

DOMAIN_CERT_DIR="/etc/node-manager/certs/domain"

generate_self_signed_cert() {
    local cert_dir="/etc/node-manager/certs/self_signed"
    mkdir -p "$cert_dir"
    
    if [[ ! -s "$cert_dir/cert.pem" || ! -s "$cert_dir/key.pem" ]]; then
        print_info "正在生成自签名证书..." >&2
        openssl ecparam -name prime256v1 -genkey -noout -out "$cert_dir/key.pem" >/dev/null 2>&1
        openssl req -new -x509 -nodes -days 3650 -key "$cert_dir/key.pem" -out "$cert_dir/cert.pem" \
            -subj "/C=US/ST=California/L=Los Angeles/O=Bing/CN=bing.com" >/dev/null 2>&1
    fi
    echo "$cert_dir"
}

get_self_signed_cert_sha256() {
    local cert_file="/etc/node-manager/certs/self_signed/cert.pem"
    if [[ ! -s "$cert_file" ]]; then
        generate_self_signed_cert >/dev/null 2>&1
    fi
    if [[ -s "$cert_file" ]]; then
        openssl x509 -in "$cert_file" -noout -fingerprint -sha256 2>/dev/null | cut -d'=' -f2 | tr -d ':' | tr '[:upper:]' '[:lower:]'
    fi
}

# 初始化 acme.sh 并注册 Let's Encrypt 账户
ensure_acme_ready() {
    local acme_bin="$HOME/.acme.sh/acme.sh"
    if [[ ! -x "$acme_bin" ]]; then
        print_info "正在安装 acme.sh..."
        if ! curl -fsSL https://get.acme.sh | sh >/dev/null 2>&1; then
            print_err "acme.sh 安装失败，请检查网络连接。"
            return 1
        fi
    fi

    "$acme_bin" --set-default-ca --server letsencrypt >/dev/null 2>&1 || true

    local le_ca_dir="$HOME/.acme.sh/ca/acme-v02.api.letsencrypt.org/directory"
    if [[ ! -f "$le_ca_dir/account.json" ]]; then
        local email="node-manager-$(generate_random_string 8)@gmail.com"
        print_info "注册 Let's Encrypt 账户: $email"
        "$acme_bin" --register-account -m "$email" --server letsencrypt >/dev/null 2>&1 || true
    fi
    return 0
}

# 规范化域名输入（去除协议头、路径、端口与空白）
normalize_domain_input() {
    local raw="$1"
    raw=$(printf '%s' "$raw" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')
    raw="${raw#http://}"
    raw="${raw#https://}"
    raw="${raw%%/*}"
    raw="${raw%%:*}"
    raw="${raw%.}"
    echo "$raw"
}

validate_domain_format() {
    local domain="$1"
    [[ "$domain" =~ ^(\*\.)?([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]]
}

# 获取已生效的连接域名（仅当证书和私钥同时存在时返回）
get_bound_domain() {
    local domain_file="$DOMAIN_CERT_DIR/domain.txt"
    if [[ -s "$DOMAIN_CERT_DIR/cert.pem" && -s "$DOMAIN_CERT_DIR/key.pem" && -s "$domain_file" ]]; then
        tr -d '[:space:]' < "$domain_file"
    fi
}

# 获取向 acme.sh 申请/续期证书时使用的主域名
get_bound_cert_domain() {
    local cert_domain_file="$DOMAIN_CERT_DIR/cert_domain.txt"
    if [[ -s "$cert_domain_file" ]]; then
        tr -d '[:space:]' < "$cert_domain_file"
    else
        get_bound_domain
    fi
}

is_domain_cert_ready() {
    [[ -n "$(get_bound_domain)" && -s "$DOMAIN_CERT_DIR/cert.pem" && -s "$DOMAIN_CERT_DIR/key.pem" ]]
}

_get_python_bin() {
    if command -v python3 >/dev/null 2>&1 && python3 -c "import sys" >/dev/null 2>&1; then
        echo "python3"
    elif command -v python >/dev/null 2>&1 && python -c "import sys" >/dev/null 2>&1; then
        echo "python"
    fi
}

# 检查域名是否直接解析到本机公网 IPv4 / IPv6
# 返回值: 0=匹配本机 IP, 1=解析到了其他 IP (如开了 Cloudflare 小黄云), 2=无法解析
domain_resolves_to_local_ip() {
    local domain="$1"
    local local_v4="" local_v6=""
    local_v4=$(get_ipv4 2>/dev/null || true)
    if [[ -s "/etc/node-manager/database/ipv6.txt" ]] || ip -6 addr show scope global 2>/dev/null | grep -q "inet6"; then
        local_v6=$(get_ipv6 2>/dev/null || true)
    fi

    local py_bin
    py_bin=$(_get_python_bin)
    [[ -z "$py_bin" ]] && return 2

    "$py_bin" - "$domain" "$local_v4" "$local_v6" 2>/dev/null <<'PY'
import socket
import sys

domain, local_v4, local_v6 = sys.argv[1], sys.argv[2], sys.argv[3]
locals_set = {x for x in (local_v4.strip(), local_v6.strip()) if x}
try:
    infos = socket.getaddrinfo(domain, None, type=socket.SOCK_STREAM)
    resolved = {item[4][0] for item in infos}
except Exception:
    sys.exit(2)

if not resolved:
    sys.exit(2)
if resolved & locals_set:
    sys.exit(0)
sys.exit(1)
PY
}

get_domain_resolved_ips() {
    local domain="$1"
    local py_bin
    py_bin=$(_get_python_bin)
    [[ -z "$py_bin" ]] && return 0
    "$py_bin" - "$domain" 2>/dev/null <<'PY'
import socket
import sys

try:
    infos = socket.getaddrinfo(sys.argv[1], None, type=socket.SOCK_STREAM)
    ips = []
    for item in infos:
        ip = item[4][0]
        if ip not in ips:
            ips.append(ip)
    print(", ".join(ips))
except Exception:
    pass
PY
}

is_port_80_busy() {
    if command -v lsof >/dev/null 2>&1 && lsof -i :80 >/dev/null 2>&1; then
        return 0
    elif command -v ss >/dev/null 2>&1 && ss -tuln | grep -q ":80 "; then
        return 0
    elif command -v netstat >/dev/null 2>&1 && netstat -tuln | grep -q ":80 "; then
        return 0
    fi
    return 1
}

issue_zerossl_ip_cert() {
    print_separator
    print_info "开始为本机申请 Let's Encrypt IP 证书..."
    
    local ip=$(get_ipv4)
    if [[ -z "$ip" ]]; then
        print_err "无法获取本机的公网 IPv4，申请失败。"
        return 1
    fi
    
    print_info "本机公网 IP: $ip"
    
    # 强制释放 80 端口
    if command -v fuser >/dev/null 2>&1; then
        fuser -k 80/tcp >/dev/null 2>&1 || true
    fi
    killall socat >/dev/null 2>&1 || true
    
    # 检查 80 端口是否依然被占用
    if is_port_80_busy; then
        print_err "您的 80 端口正在被占用，且无法自动释放。acme.sh 需要 80 端口。"
        print_warn "请手动停止占用 80 端口的程序 (如 nginx, apache2) 后再重试。"
        return 1
    fi
    
    open_port 80 tcp
    ensure_acme_ready || return 1
    
    local acme_bin="$HOME/.acme.sh/acme.sh"
    local cert_dir="/etc/node-manager/certs/zerossl_ip"
    mkdir -p "$cert_dir"
    
    print_info "正在通过 HTTP-01 验证申请 Let's Encrypt IP 证书，请耐心等待 (约 1-3 分钟)..."
    if "$acme_bin" --issue -d "$ip" --standalone --server letsencrypt --cert-profile shortlived --force; then
        print_info "证书申请成功！正在安装证书到 $cert_dir..."
        "$acme_bin" --install-cert -d "$ip" \
            --key-file "$cert_dir/key.pem" \
            --fullchain-file "$cert_dir/cert.pem" \
            --reloadcmd "systemctl restart node-manager-sub" >/dev/null 2>&1
        
        print_ok "Let's Encrypt IP 证书部署成功！(有效期约 6 天，acme.sh 将自动续期)"
        # 删除之前的 domain.txt 确保使用 IP 订阅
        rm -f "$cert_dir/domain.txt"
        
        # 刷新订阅链接
        if declare -F show_all_nodes >/dev/null 2>&1; then
            show_all_nodes >/dev/null 2>&1
        fi
        print_info "可以通过主菜单按 6 查看全新的 HTTPS 订阅链接。"
    else
        print_info "使用 Let's Encrypt 申请 IP 证书受阻。自动回退：可以正常使用自签名证书，节点不受影响。"
        return 1
    fi
}

# 申请并部署域名 SSL 证书 (支持 HTTP-01 与 Cloudflare API DNS-01)
issue_domain_cert() {
    local raw_domain="${1:-}"
    if [[ -z "$raw_domain" ]]; then
        read -p "$(echo -e "${YELLOW}请输入要绑定的域名 (例如 node.example.com 或泛域名 *.example.com): ${PLAIN}")" raw_domain
    fi

    local domain
    domain=$(normalize_domain_input "$raw_domain")
    if ! validate_domain_format "$domain"; then
        print_err "域名格式无效: ${raw_domain}"
        return 1
    fi

    local cert_primary_domain="$domain"
    local connect_domain="$domain"
    local san_args=(-d "$domain")
    local force_dns_cf=0

    if [[ "$domain" == \*.* ]]; then
        local base_domain="${domain#\*.}"
        force_dns_cf=1
        print_info "检测到泛域名证书请求 (${domain})，Let's Encrypt 要求必须使用 Cloudflare DNS-01 验证。"
        local sub_input=""
        while true; do
            read -p "$(echo -e "${YELLOW}请输入节点实际使用的具体子域名 (必须以 .${base_domain} 结尾) [默认: node.${base_domain}]: ${PLAIN}")" sub_input
            [[ -z "$sub_input" ]] && sub_input="node.${base_domain}"
            sub_input=$(normalize_domain_input "$sub_input")
            if validate_domain_format "$sub_input" && [[ "$sub_input" != \*.* ]] && [[ "$sub_input" == *".${base_domain}" ]]; then
                connect_domain="$sub_input"
                break
            fi
            print_err "子域名无效，请输入类似 node.${base_domain} 的完整二级/三级域名。"
        done
        cert_primary_domain="$base_domain"
        san_args=(-d "$base_domain" -d "*.${base_domain}")
    fi

    local verify_mode="2"
    if [[ $force_dns_cf -eq 0 ]]; then
        echo ""
        echo -e "${CYAN}请选择域名证书验证方式：${PLAIN}"
        echo -e " ${GREEN}1.${PLAIN} HTTP-01 验证 (需要 80 端口空闲、域名直接解析到本机且未开小黄云)"
        echo -e " ${GREEN}2.${PLAIN} Cloudflare API DNS-01 验证 (支持泛域名、不占 80 端口、支持开小黄云)"
        read -p "$(echo -e "${YELLOW}请输入选择 [1-2，默认 1]: ${PLAIN}")" verify_mode
        [[ -z "$verify_mode" ]] && verify_mode="1"
    fi

    ensure_acme_ready || return 1
    local acme_bin="$HOME/.acme.sh/acme.sh"

    local issue_rc=1
    if [[ "$verify_mode" == "1" ]]; then
        local resolve_rc=0
        domain_resolves_to_local_ip "$connect_domain" || resolve_rc=$?
        if [[ $resolve_rc -eq 1 ]]; then
            local resolved_ips
            resolved_ips=$(get_domain_resolved_ips "$connect_domain")
            print_warn "检测到 ${connect_domain} 当前解析 IP (${resolved_ips}) 与本机公网 IP 不一致（可能开启了 Cloudflare 小黄云）。"
            print_warn "若开启了小黄云且强制跳转 HTTPS，HTTP-01 可能会失败，建议改用 Cloudflare DNS-01。"
            if ! prompt_confirm "是否仍尝试使用 HTTP-01 申请？(选 n 将中止以便改用 DNS-01)" "N"; then
                return 1
            fi
        elif [[ $resolve_rc -eq 2 ]]; then
            print_warn "当前未能查询到 ${connect_domain} 的 DNS 解析记录，HTTP-01 很可能会验证失败。"
            if ! prompt_confirm "是否仍尝试继续 HTTP-01 申请？" "N"; then
                return 1
            fi
        fi

        if is_port_80_busy; then
            print_warn "检测到本机 80 端口当前已被占用（例如 nginx/caddy/apache）。"
            if prompt_confirm "是否尝试结束当前占用 80 端口的进程以继续 HTTP-01？(选 n 可改用不占 80 端口的 DNS-01)" "N"; then
                if command -v fuser >/dev/null 2>&1; then
                    fuser -k 80/tcp >/dev/null 2>&1 || true
                fi
                killall socat >/dev/null 2>&1 || true
                sleep 1
            else
                return 1
            fi
        fi

        if is_port_80_busy; then
            print_err "80 端口仍处于占用状态，无法执行 HTTP-01 验证。"
            return 1
        fi

        open_port 80 tcp
        local http_args=("${san_args[@]}" --standalone --server letsencrypt --force)
        if [[ -z "$(get_ipv4 2>/dev/null || true)" && -n "$(get_ipv6 2>/dev/null || true)" ]]; then
            http_args+=(--listen-v6)
        fi
        print_info "正在通过 HTTP-01 申请 Let's Encrypt 域名证书 (${cert_primary_domain})..."
        "$acme_bin" --issue "${http_args[@]}" && issue_rc=0 || issue_rc=1

    elif [[ "$verify_mode" == "2" ]]; then
        local account_conf="$HOME/.acme.sh/account.conf"
        local reuse_saved=0
        if [[ -f "$account_conf" ]] && grep -qE "^SAVED_CF_Token=|^SAVED_CF_Key=" "$account_conf" 2>/dev/null; then
            if prompt_confirm "检测到本机已保存历史 Cloudflare API 凭证，是否直接复用？" "Y"; then
                reuse_saved=1
            fi
        fi

        local cf_auth_type=""
        local cf_token="" cf_zone_id="" cf_account_id="" cf_email="" cf_key=""
        if [[ $reuse_saved -eq 0 ]]; then
            echo ""
            echo -e "${CYAN}请选择 Cloudflare 认证方式：${PLAIN}"
            echo -e " ${GREEN}1.${PLAIN} API Token (推荐，权限需包含 Zone:Read 与 DNS:Edit)"
            echo -e " ${GREEN}2.${PLAIN} Global API Key + 邮箱"
            read -p "$(echo -e "${YELLOW}请输入选择 [1-2，默认 1]: ${PLAIN}")" cf_auth_type
            [[ -z "$cf_auth_type" ]] && cf_auth_type="1"

            if [[ "$cf_auth_type" == "2" ]]; then
                read -p "$(echo -e "${YELLOW}请输入 Cloudflare 登录邮箱 (CF_Email): ${PLAIN}")" cf_email
                read -p "$(echo -e "${YELLOW}请输入 Cloudflare Global API Key (CF_Key): ${PLAIN}")" cf_key
                cf_email=$(printf '%s' "$cf_email" | tr -d '[:space:]')
                cf_key=$(printf '%s' "$cf_key" | tr -d '[:space:]')
                if [[ -z "$cf_email" || -z "$cf_key" ]]; then
                    print_err "CF_Email 与 CF_Key 不能为空。"
                    return 1
                fi
            else
                read -p "$(echo -e "${YELLOW}请输入 Cloudflare API Token (CF_Token): ${PLAIN}")" cf_token
                cf_token=$(printf '%s' "$cf_token" | tr -d '[:space:]')
                if [[ -z "$cf_token" ]]; then
                    print_err "CF_Token 不能为空。"
                    return 1
                fi
                read -p "$(echo -e "${YELLOW}可选：输入 Zone ID (若 Token 仅授权单域名且无 Account 读取权限可填写，直接回车跳过): ${PLAIN}")" cf_zone_id
                cf_zone_id=$(printf '%s' "$cf_zone_id" | tr -d '[:space:]')
                if [[ -z "$cf_zone_id" ]]; then
                    read -p "$(echo -e "${YELLOW}可选：输入 Account ID (一般直接回车跳过): ${PLAIN}")" cf_account_id
                    cf_account_id=$(printf '%s' "$cf_account_id" | tr -d '[:space:]')
                fi
            fi
        fi

        print_info "正在通过 Cloudflare DNS-01 申请 Let's Encrypt 域名证书 (${cert_primary_domain})..."
        (
            if [[ $reuse_saved -eq 0 ]]; then
                if [[ "$cf_auth_type" == "2" ]]; then
                    export CF_Email="$cf_email"
                    export CF_Key="$cf_key"
                else
                    export CF_Token="$cf_token"
                    [[ -n "$cf_zone_id" ]] && export CF_Zone_ID="$cf_zone_id"
                    [[ -n "$cf_account_id" ]] && export CF_Account_ID="$cf_account_id"
                fi
            fi
            "$acme_bin" --issue --server letsencrypt --dns dns_cf "${san_args[@]}" --force
        ) && issue_rc=0 || issue_rc=1
    else
        print_err "无效的验证方式选项。"
        return 1
    fi

    if [[ $issue_rc -ne 0 ]]; then
        print_err "域名证书申请失败，原有证书与节点配置均保持未改动。"
        return 1
    fi

    mkdir -p "$DOMAIN_CERT_DIR"
    local tmp_cert="$DOMAIN_CERT_DIR/cert.pem.new"
    local tmp_key="$DOMAIN_CERT_DIR/key.pem.new"
    rm -f "$tmp_cert" "$tmp_key"

    if ! "$acme_bin" --install-cert -d "$cert_primary_domain" \
        --key-file "$tmp_key" \
        --fullchain-file "$tmp_cert" \
        --reloadcmd "systemctl restart sing-box >/dev/null 2>&1 || true; systemctl restart node-manager-sub >/dev/null 2>&1 || true" >/dev/null 2>&1; then
        rm -f "$tmp_cert" "$tmp_key"
        print_err "证书安装写入失败，请检查 acme.sh 日志。"
        return 1
    fi

    # 再次绑定规范路径，确保续期覆盖目标文件并自动重载服务
    mv -f "$tmp_key" "$DOMAIN_CERT_DIR/key.pem"
    mv -f "$tmp_cert" "$DOMAIN_CERT_DIR/cert.pem"
    "$acme_bin" --install-cert -d "$cert_primary_domain" \
        --key-file "$DOMAIN_CERT_DIR/key.pem" \
        --fullchain-file "$DOMAIN_CERT_DIR/cert.pem" \
        --reloadcmd "systemctl restart sing-box >/dev/null 2>&1 || true; systemctl restart node-manager-sub >/dev/null 2>&1 || true" >/dev/null 2>&1 || true
    chmod 600 "$DOMAIN_CERT_DIR/key.pem" 2>/dev/null || true

    printf '%s\n' "$connect_domain" > "$DOMAIN_CERT_DIR/domain.txt"
    printf '%s\n' "$cert_primary_domain" > "$DOMAIN_CERT_DIR/cert_domain.txt"

    if declare -F set_setting >/dev/null 2>&1; then
        set_setting "domain" "$connect_domain"
        set_setting "cert_domain" "$cert_primary_domain"
        set_setting "domain_cert_mode" "$([[ "$verify_mode" == "2" ]] && echo "cf_dns" || echo "http01")"
        declare -F delete_setting >/dev/null 2>&1 && delete_setting "domain_use_host"
    fi

    local end_date
    end_date=$(openssl x509 -enddate -noout -in "$DOMAIN_CERT_DIR/cert.pem" 2>/dev/null | cut -d'=' -f2)
    print_ok "域名证书申请并部署成功！"
    echo -e "使用域名: ${CYAN}${connect_domain}${PLAIN} (证书主域名: ${cert_primary_domain})"
    [[ -n "$end_date" ]] && echo -e "到期时间: ${GREEN}${end_date}${PLAIN} (acme.sh 将自动续期)"
    return 0
}

# 判断 Hysteria2 / TUIC 客户端连接地址是否直接用域名 (UDP 不可走小黄云)
determine_udp_use_domain_host() {
    local domain="$1"
    local interactive="${2:-true}"
    local rc=0
    domain_resolves_to_local_ip "$domain" || rc=$?
    if [[ $rc -eq 0 ]]; then
        echo "true"
        return 0
    fi

    local resolved_ips
    resolved_ips=$(get_domain_resolved_ips "$domain")
    print_warn "注意：域名 ${domain} 当前解析 (${resolved_ips:-未解析}) 未直接指向本机公网 IP（可能开启了 Cloudflare 小黄云 CDN 代理）。" >&2
    print_warn "Hysteria2 与 TUIC 基于 UDP/QUIC，无法通过 Cloudflare 小黄云转发！" >&2
    if [[ "$interactive" != "true" || "$AUTO_INSTALL" == "true" ]]; then
        print_info "已自动采取安全兼容模式：节点连接地址保留本机 IP，TLS/SNI 与证书切换为 ${domain}（依然无需 insecure=1）。" >&2
        echo "false"
        return 0
    fi

    echo -e " ${GREEN}1.${PLAIN} 节点连接地址保留本机 IP、仅用 ${domain} 做真证书/SNI 验证 (小黄云/CDN 下立即可用，推荐)" >&2
    echo -e " ${GREEN}2.${PLAIN} 节点连接地址直接写 ${domain} (仅当你会在 Cloudflare DNS 关掉小黄云设为灰云“仅 DNS”时选此项)" >&2
    local opt=""
    read -p "$(echo -e "${YELLOW}请选择 Hysteria2/TUIC 连接地址模式 [1-2，默认 1]: ${PLAIN}")" opt
    if [[ "$opt" == "2" ]]; then
        echo "true"
    else
        echo "false"
    fi
}

# 将现有 Hysteria2 / TUIC 节点批量升级为已绑定的域名 + 真证书，并刷新配置与订阅
upgrade_nodes_to_domain_cert() {
    local interactive="${1:-true}"
    if ! is_domain_cert_ready; then
        print_err "当前尚未成功申请并绑定域名证书，无法升级节点。"
        return 1
    fi

    local domain
    domain=$(get_bound_domain)
    local cert_file="$DOMAIN_CERT_DIR/cert.pem"
    local key_file="$DOMAIN_CERT_DIR/key.pem"

    local udp_count=0
    if [[ -f "$DB_FILE" ]]; then
        udp_count=$(jq '[.nodes[] | select(.type == "hysteria2" or .type == "tuic")] | length' "$DB_FILE" 2>/dev/null || echo 0)
    fi

    if [[ "$udp_count" -gt 0 ]]; then
        local use_domain_host
        use_domain_host=$(determine_udp_use_domain_host "$domain" "$interactive")

        local temp
        temp=$(mktemp -p "$(dirname "$DB_FILE")")
        if jq \
            --arg dom "$domain" \
            --arg use_host "$use_domain_host" \
            --arg cert "$cert_file" \
            --arg key "$key_file" \
            '(.nodes[] | select(.type == "hysteria2" or .type == "tuic")) |= (
                .domain = $dom
                | .use_domain_host = ($use_host == "true")
                | .cert = $cert
                | .inbound.tls.certificate_path = $cert
                | .inbound.tls.key_path = $key
            )' "$DB_FILE" > "$temp"; then
            mv "$temp" "$DB_FILE"
            if declare -F set_setting >/dev/null 2>&1; then
                set_setting "domain_use_host" "$use_domain_host"
            fi
            print_ok "已将 ${udp_count} 个现有 Hysteria2 / TUIC 节点升级为域名 ${domain} + 真实信任证书！"
            if declare -F rebuild_config >/dev/null 2>&1; then
                rebuild_config
            fi
        else
            rm -f "$temp"
            print_err "更新节点数据库失败。"
            return 1
        fi
    else
        print_info "已保存域名与证书设置；当前暂无已建立的 Hysteria2 / TUIC 节点，之后新建将自动应用该域名证书。"
    fi

    if declare -F show_all_nodes >/dev/null 2>&1; then
        show_all_nodes >/dev/null 2>&1 || true
    fi
    return 0
}

# 手动立即续期已绑定的域名证书
renew_domain_cert() {
    local cert_domain
    cert_domain=$(get_bound_cert_domain)
    if [[ -z "$cert_domain" ]]; then
        print_err "当前未绑定任何域名。"
        return 1
    fi

    local acme_bin="$HOME/.acme.sh/acme.sh"
    if [[ ! -x "$acme_bin" ]]; then
        print_err "未找到 acme.sh，请先重新绑定域名并申请证书。"
        return 1
    fi

    local mode=""
    declare -F get_setting >/dev/null 2>&1 && mode=$(get_setting "domain_cert_mode")
    if [[ "$mode" == "http01" ]] && is_port_80_busy; then
        print_err "80 端口当前被占用，HTTP-01 续期前请先释放 80 端口。"
        return 1
    fi

    print_info "正在强制续期域名证书 (${cert_domain})..."
    if "$acme_bin" --renew -d "$cert_domain" --force; then
        "$acme_bin" --install-cert -d "$cert_domain" \
            --key-file "$DOMAIN_CERT_DIR/key.pem" \
            --fullchain-file "$DOMAIN_CERT_DIR/cert.pem" \
            --reloadcmd "systemctl restart sing-box >/dev/null 2>&1 || true; systemctl restart node-manager-sub >/dev/null 2>&1 || true" >/dev/null 2>&1 || true
        print_ok "域名证书续期并重载完成！"
    else
        print_err "域名证书续期失败。"
        return 1
    fi
}

# 解绑域名并平滑回退回自签名证书
revert_nodes_to_self_signed_cert() {
    local cert_dir
    cert_dir=$(generate_self_signed_cert)
    local cert_file="$cert_dir/cert.pem"
    local key_file="$cert_dir/key.pem"

    rm -rf "$DOMAIN_CERT_DIR"
    if declare -F delete_setting >/dev/null 2>&1; then
        delete_setting "domain"
        delete_setting "cert_domain"
        delete_setting "domain_cert_mode"
        delete_setting "domain_use_host"
    fi

    if [[ -f "$DB_FILE" ]]; then
        local udp_count
        udp_count=$(jq '[.nodes[] | select(.type == "hysteria2" or .type == "tuic")] | length' "$DB_FILE" 2>/dev/null || echo 0)
        if [[ "$udp_count" -gt 0 ]]; then
            local temp
            temp=$(mktemp -p "$(dirname "$DB_FILE")")
            if jq \
                --arg cert "$cert_file" \
                --arg key "$key_file" \
                '(.nodes[] | select(.type == "hysteria2" or .type == "tuic")) |= (
                    del(.domain, .use_domain_host)
                    | .cert = $cert
                    | .inbound.tls.certificate_path = $cert
                    | .inbound.tls.key_path = $key
                )' "$DB_FILE" > "$temp"; then
                mv "$temp" "$DB_FILE"
                if declare -F rebuild_config >/dev/null 2>&1; then
                    rebuild_config
                fi
            else
                rm -f "$temp"
            fi
        fi
    fi

    if declare -F show_all_nodes >/dev/null 2>&1; then
        show_all_nodes >/dev/null 2>&1 || true
    fi
    print_ok "已解绑域名，Hysteria2 / TUIC 与订阅已安全回退为默认配置。"
}

# 一步绑定域名 + 申请证书 + 自动升级现有 Hy2/TUIC
bind_domain_and_upgrade_flow() {
    local preset_domain="${1:-}"
    local interactive="${2:-true}"
    if issue_domain_cert "$preset_domain"; then
        upgrade_nodes_to_domain_cert "$interactive"
        return $?
    fi
    return 1
}

# 为新建的 Hysteria2 / TUIC 节点准备 TLS 证书与域名信息
# 输出变量: UDP_TLS_CERT_FILE, UDP_TLS_KEY_FILE, UDP_TLS_DOMAIN, UDP_TLS_USE_DOMAIN_HOST
prepare_udp_node_tls_context() {
    UDP_TLS_CERT_FILE=""
    UDP_TLS_KEY_FILE=""
    UDP_TLS_DOMAIN=""
    UDP_TLS_USE_DOMAIN_HOST="false"

    if ! is_domain_cert_ready && [[ "$AUTO_INSTALL" != "true" ]]; then
        local opt_domain=""
        read -p "$(echo -e "${YELLOW}可选：绑定域名并自动申请真证书以去掉 insecure=1 [直接回车跳过，使用自签名证书]: ${PLAIN}")" opt_domain
        if [[ -n "$(printf '%s' "$opt_domain" | tr -d '[:space:]')" ]]; then
            if ! issue_domain_cert "$opt_domain"; then
                print_warn "域名证书申请未成功，本次节点将回退使用自签名证书（之后可在菜单 11 随时补绑升级）。"
            fi
        fi
    fi

    if is_domain_cert_ready; then
        UDP_TLS_DOMAIN=$(get_bound_domain)
        UDP_TLS_CERT_FILE="$DOMAIN_CERT_DIR/cert.pem"
        UDP_TLS_KEY_FILE="$DOMAIN_CERT_DIR/key.pem"

        local saved_use_host=""
        declare -F get_setting >/dev/null 2>&1 && saved_use_host=$(get_setting "domain_use_host")
        if [[ "$saved_use_host" == "true" || "$saved_use_host" == "false" ]]; then
            UDP_TLS_USE_DOMAIN_HOST="$saved_use_host"
        else
            local interactive="true"
            [[ "$AUTO_INSTALL" == "true" ]] && interactive="false"
            UDP_TLS_USE_DOMAIN_HOST=$(determine_udp_use_domain_host "$UDP_TLS_DOMAIN" "$interactive")
            declare -F set_setting >/dev/null 2>&1 && set_setting "domain_use_host" "$UDP_TLS_USE_DOMAIN_HOST"
        fi
        print_info "检测到已绑定域名证书: ${CYAN}${UDP_TLS_DOMAIN}${PLAIN} (将直接使用真实信任证书)"
    else
        local cert_dir
        cert_dir=$(generate_self_signed_cert)
        UDP_TLS_CERT_FILE="$cert_dir/cert.pem"
        UDP_TLS_KEY_FILE="$cert_dir/key.pem"
    fi
}

# 域名搭建与证书管理独立子菜单
domain_menu() {
    while true; do
        clear
        print_separator
        echo -e "${CYAN}         域名搭建与证书管理 (Hy2 / TUIC / 订阅)${PLAIN}"
        print_separator

        if is_domain_cert_ready; then
            local bdom cdom cmode end_date
            bdom=$(get_bound_domain)
            cdom=$(get_bound_cert_domain)
            cmode=$(get_setting "domain_cert_mode")
            end_date=$(openssl x509 -enddate -noout -in "$DOMAIN_CERT_DIR/cert.pem" 2>/dev/null | cut -d'=' -f2)
            echo -e "当前绑定域名: ${GREEN}${bdom}${PLAIN} (证书: ${cdom})"
            echo -e "验证方式: ${CYAN}${cmode:-unknown}${PLAIN} | 到期: ${GREEN}${end_date:-未知}${PLAIN}"
        else
            echo -e "当前绑定域名: ${YELLOW}未绑定 (Hy2/TUIC 当前使用自签名证书)${PLAIN}"
        fi

        if [[ -f "$DB_FILE" ]]; then
            local total_udp upgraded_udp
            total_udp=$(jq '[.nodes[] | select(.type == "hysteria2" or .type == "tuic")] | length' "$DB_FILE" 2>/dev/null || echo 0)
            upgraded_udp=$(jq '[.nodes[] | select((.type == "hysteria2" or .type == "tuic") and (.domain != null and .domain != ""))] | length' "$DB_FILE" 2>/dev/null || echo 0)
            echo -e "UDP 节点状态: 共 ${total_udp} 个 (Hysteria2/TUIC)，其中 ${GREEN}${upgraded_udp}${PLAIN} 个已升级真证书"
        fi
        print_separator

        echo -e " ${GREEN}1.${PLAIN} 绑定/更换域名并自动申请证书 (同步升级现有 Hy2/TUIC 与订阅)"
        echo -e " ${GREEN}2.${PLAIN} 将现有 Hysteria2 / TUIC 节点同步应用当前域名证书"
        echo -e " ${GREEN}3.${PLAIN} 立即手动续期当前域名证书"
        echo -e " ${RED}4.${PLAIN} 解绑域名并回退回自签名证书"
        echo -e " ${GREEN}0.${PLAIN} 返回主菜单"
        print_separator

        local d_choice=""
        read -p "请输入选项 [0-4]: " d_choice
        case "$d_choice" in
            1)
                if bind_domain_and_upgrade_flow "" "true"; then
                    if declare -F show_all_nodes >/dev/null 2>&1; then
                        show_all_nodes
                    fi
                fi
                read -p "按回车键继续..."
                ;;
            2)
                if upgrade_nodes_to_domain_cert "true"; then
                    if declare -F show_all_nodes >/dev/null 2>&1; then
                        show_all_nodes
                    fi
                fi
                read -p "按回车键继续..."
                ;;
            3)
                renew_domain_cert
                read -p "按回车键继续..."
                ;;
            4)
                if prompt_confirm "确定要解绑域名并将 Hy2/TUIC 回退到自签名证书吗？" "N"; then
                    revert_nodes_to_self_signed_cert
                fi
                read -p "按回车键继续..."
                ;;
            0)
                return 0
                ;;
            *)
                print_err "无效的选项，请重新输入"
                sleep 1
                ;;
        esac
    done
}
