#!/usr/bin/env bash
# menu.sh - 交互式菜单入口

# 获取当前脚本所在根目录 (解决软链接路径问题)
ROOT_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
SCRIPT_DIR="$ROOT_DIR"

# 引入基础库
source "$ROOT_DIR/lib/ui.sh"
source "$ROOT_DIR/lib/system.sh"
source "$ROOT_DIR/lib/common.sh"
source "$ROOT_DIR/lib/config.sh"

# 引入功能模块
source "$ROOT_DIR/utils/firewall.sh"
source "$ROOT_DIR/utils/cert.sh"
source "$ROOT_DIR/utils/subscription.sh"
source "$ROOT_DIR/utils/warp.sh"

# 引入协议模块
source "$ROOT_DIR/protocols/core_singbox.sh"
source "$ROOT_DIR/protocols/p_vless_reality.sh"
source "$ROOT_DIR/protocols/p_hysteria2.sh"
source "$ROOT_DIR/protocols/p_tuic.sh"
source "$ROOT_DIR/protocols/p_argo.sh"

add_all_nodes() {
    print_separator
    print_info "开始一键自动搭建节点组合 (VLESS+HY2+TUIC+双引擎Argo)..."
    if is_domain_cert_ready; then
        print_info "检测到已绑定域名证书: ${CYAN}$(get_bound_domain)${PLAIN}，本次 Hysteria2 / TUIC 将自动使用真实信任证书。"
    else
        local init_domain=""
        read -p "$(echo -e "${YELLOW}可选：绑定域名并自动申请真证书升级 Hy2/TUIC (支持之后在菜单 11 补加，直接回车跳过): ${PLAIN}")" init_domain
        if [[ -n "$(printf '%s' "$init_domain" | tr -d '[:space:]')" ]]; then
            if issue_domain_cert "$init_domain"; then
                local bdom uhost
                bdom=$(get_bound_domain)
                uhost=$(determine_udp_use_domain_host "$bdom" "true")
                set_setting "domain_use_host" "$uhost"
            else
                print_warn "域名证书申请未成功，本次将自动使用自签名证书继续搭建（之后可在菜单 11 随时补绑升级）。"
            fi
        fi
    fi

    export AUTO_INSTALL="true"
    add_vless_reality
    add_hysteria2
    add_tuic
    add_argo
    export AUTO_INSTALL="false"
    
    print_separator
    print_ok "推荐节点已全部搭建完成！"
    show_all_nodes
}

show_menu() {
    clear
    print_separator
    echo -e "${CYAN}       Node Manager - 多协议节点一键管理工具${PLAIN}"
    print_separator
    echo -e " ${GREEN}1.${PLAIN} 一键创建推荐节点组合 (VLESS+HY2+TUIC+双协议Argo)"
    echo -e " ${GREEN}2.${PLAIN} 添加 VLESS + Reality 节点 (优化线路)"
    echo -e " ${GREEN}3.${PLAIN} 添加 Hysteria2 节点 (普通线路)"
    echo -e " ${GREEN}4.${PLAIN} 添加 TUIC v5 节点 (普通线路)"
    echo -e " ${GREEN}5.${PLAIN} 添加 VLESS + VMess 双引擎 Argo 隧道 (免域名+防封)"
    echo -e " ${GREEN}6.${PLAIN} 查看所有节点与订阅链接"
    echo -e " ${GREEN}7.${PLAIN} 重载 Sing-box 服务"
    echo -e " ${GREEN}8.${PLAIN} 查看 Sing-box 日志"
    echo -e " ${GREEN}9.${PLAIN} 为订阅链接申请 HTTPS 证书 (Let's Encrypt IP 证书)"
    echo -e " ${GREEN}10.${PLAIN} WARP 解锁 Google / Gemini 管理 (防送中 + 自动巡检)"
    echo -e " ${GREEN}11.${PLAIN} 域名搭建与证书管理 (支持后加域名 / HTTP-01 & CF DNS-01)"
    echo -e " ${RED}12.${PLAIN} 卸载 Node Manager"
    echo -e " ${GREEN}0.${PLAIN} 退出"
    print_separator
    
    local choice
    read -p "请输入选项 [0-12]: " choice
    
    case "$choice" in
        1)
            add_all_nodes
            read -p "按回车键继续..."
            ;;
        2)
            add_vless_reality
            show_all_nodes
            read -p "按回车键继续..."
            ;;
        3)
            add_hysteria2
            show_all_nodes
            read -p "按回车键继续..."
            ;;
        4)
            add_tuic
            show_all_nodes
            read -p "按回车键继续..."
            ;;
        5)
            add_argo
            show_all_nodes
            read -p "按回车键继续..."
            ;;
        6)
            show_all_nodes
            read -p "按回车键继续..."
            ;;
        7)
            reload_singbox
            read -p "按回车键继续..."
            ;;
        8)
            journalctl -u sing-box --no-pager -n 50
            read -p "按回车键继续..."
            ;;
        9)
            issue_zerossl_ip_cert
            read -p "按回车键继续..."
            ;;
        10)
            warp_menu
            ;;
        11)
            domain_menu
            ;;
        12)
            if prompt_confirm "确定要完全卸载 Node Manager 及其所有节点数据吗？" "N"; then
                uninstall_singbox
            fi
            read -p "按回车键继续..."
            ;;
        0)
            exit 0
            ;;
        *)
            print_err "无效的选项，请重新输入"
            sleep 1
            ;;
    esac
}

main() {
    check_sys
    init_db
    # 首次运行检查 singbox 是否安装或配置缺失
    if [[ ! -f "$SB_BIN" ]] || [[ ! -f "$SB_CONF" ]]; then
        install_dependencies
        install_singbox
        
        # 首次安装完成后，自动尝试为订阅链接申请 HTTPS 证书
        print_separator
        print_info "首次安装：正在为您自动申请全网受信任的 HTTPS 订阅证书..."
        issue_zerossl_ip_cert || true
        print_separator
        sleep 2
    fi

    while true; do
        show_menu
    done
}

main "$@"
