#!/usr/bin/env bash
# config.sh - 基于 jq 的 JSON 配置读写库

DB_FILE="/etc/node-manager/database/nodes.json"
SETTINGS_FILE="/etc/node-manager/database/settings.json"

init_db() {
    if [[ ! -f "$DB_FILE" ]]; then
        mkdir -p "$(dirname "$DB_FILE")"
        echo '{"nodes": []}' > "$DB_FILE"
    fi
    if [[ ! -f "$SETTINGS_FILE" ]]; then
        mkdir -p "$(dirname "$SETTINGS_FILE")"
        echo '{"version": "1.1.3"}' > "$SETTINGS_FILE"
    fi
    if [[ ! -d "/etc/node-manager/logs" ]]; then
        mkdir -p "/etc/node-manager/logs"
    fi
}

# 读取设置
get_setting() {
    local key=$1
    if [[ -f "$SETTINGS_FILE" ]]; then
        jq -r ".$key" "$SETTINGS_FILE" 2>/dev/null | grep -v "^null$"
    fi
}

# 写入设置
set_setting() {
    local key=$1
    local value=$2
    if [[ -f "$SETTINGS_FILE" ]]; then
        local temp=$(mktemp -p "$(dirname "$SETTINGS_FILE")")
        # 区分数字/布尔值和字符串，使用 --arg 避免特殊字符破坏 jq
        if [[ "$value" == "true" || "$value" == "false" || "$value" =~ ^[0-9]+$ ]]; then
            jq --arg k "$key" --argjson v "$value" '.[$k] = $v' "$SETTINGS_FILE" > "$temp" || { rm -f "$temp"; return 1; }
        else
            jq --arg k "$key" --arg v "$value" '.[$k] = $v' "$SETTINGS_FILE" > "$temp" || { rm -f "$temp"; return 1; }
        fi
        mv "$temp" "$SETTINGS_FILE"
    fi
}

# 删除设置键
delete_setting() {
    local key=$1
    if [[ -f "$SETTINGS_FILE" ]]; then
        local temp=$(mktemp -p "$(dirname "$SETTINGS_FILE")")
        jq --arg k "$key" 'del(.[$k])' "$SETTINGS_FILE" > "$temp" || { rm -f "$temp"; return 1; }
        mv "$temp" "$SETTINGS_FILE"
    fi
}

# 添加节点到数据库
add_node() {
    local node_json=$1
    if [[ -f "$DB_FILE" ]]; then
        local temp=$(mktemp -p "$(dirname "$DB_FILE")")
        jq ".nodes += [$node_json]" "$DB_FILE" > "$temp" || { rm -f "$temp"; return 1; }
        mv "$temp" "$DB_FILE"
    fi
}

# 删除节点
delete_node() {
    local uuid=$1
    if [[ -f "$DB_FILE" ]]; then
        local temp=$(mktemp -p "$(dirname "$DB_FILE")")
        jq "del(.nodes[] | select(.id == \"$uuid\"))" "$DB_FILE" > "$temp" || { rm -f "$temp"; return 1; }
        mv "$temp" "$DB_FILE"
    fi
}

# 查找节点列表
get_all_nodes() {
    if [[ -f "$DB_FILE" ]]; then
        jq -c '.nodes[]' "$DB_FILE" 2>/dev/null
    fi
}
