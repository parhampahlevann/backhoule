#!/usr/bin/env bash

SCRIPT_VERSION="v1.2.0-fixed-ipv6"
service_dir="/etc/systemd/system"
config_dir="/root/backhaul-core"
CERT_DIR="/root/backhaul-core/cert_files"
CERT_FILE="$CERT_DIR/cert.crt"
KEY_FILE="$CERT_DIR/cert.key"
CORE_ZIP_URL="https://github.com/user-attachments/files/37001257/backhaul-core.zip"

mkdir -p "$config_dir" "$CERT_DIR"

if [[ $EUID -ne 0 ]]; then
    echo "This script must be run as root"
    sleep 1
    exit 1
fi

colorize() {
    local color="$1"
    local text="$2"
    local style="${3:-normal}"
    local black="\033[30m" red="\033[31m" green="\033[32m" yellow="\033[33m"
    local blue="\033[34m" magenta="\033[35m" cyan="\033[36m" white="\033[37m"
    local reset="\033[0m" normal="\033[0m" bold="\033[1m" underline="\033[4m"
    local color_code
    case $color in
        black) color_code=$black ;; red) color_code=$red ;;
        green) color_code=$green ;; yellow) color_code=$yellow ;;
        blue) color_code=$blue ;; magenta) color_code=$magenta ;;
        cyan) color_code=$cyan ;; white) color_code=$white ;;
        *) color_code=$reset ;;
    esac
    local style_code
    case $style in
        bold) style_code=$bold ;; underline) style_code=$underline ;;
        normal | *) style_code=$normal ;;
    esac
    echo -e "${style_code}${color_code}${text}${reset}"
}

press_key() {
    read -r -p "Press any key to continue..."
}

trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

toml_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    printf '%s' "$s"
}

set_var() {
    local var_name="$1"
    local val="$2"
    if [[ "$var_name" =~ ^([A-Za-z_][A-Za-z0-9_]*)\[([^]]+)\]$ ]]; then
        local arr="${BASH_REMATCH[1]}"
        local key="${BASH_REMATCH[2]}"
        eval "${arr}[\"\$key\"]=\"\$val\""
    else
        printf -v "$var_name" '%s' "$val"
    fi
}

prompt_with_default() {
    local prompt="$1"
    local default="$2"
    local var_name="$3"
    local input val
    echo -ne "[-] $prompt (default: $default): "
    read -r input
    val="${input:-$default}"
    set_var "$var_name" "$val"
}

prompt_choice() {
    local title="$1"
    local default_idx="$2"   # 1-based index, or "" for no default
    local var_name="$3"
    shift 3
    local options=("$@")
    local count=${#options[@]}
    local i choice lower_choice opt

    if [[ $count -eq 0 ]]; then
        colorize red "Internal error: no options provided for '$title'."
        return 1
    fi

    echo "$title:"
    for i in "${!options[@]}"; do
        local num=$((i + 1))
        if [[ -n "$default_idx" && "$num" == "$default_idx" ]]; then
            echo -e "  \033[35m${num}\033[0m) ${options[$i]} \033[33m(default)\033[0m"
        else
            echo -e "  \033[35m${num}\033[0m) ${options[$i]}"
        fi
    done

    while true; do
        if [[ -n "$default_idx" ]]; then
            echo -ne "[-] Select [1-${count}] (default: ${default_idx} - ${options[$((default_idx - 1))]}): "
        else
            echo -ne "[-] Select [1-${count}]: "
        fi
        read -r choice
        choice="$(trim "$choice")"

        if [[ -z "$choice" && -n "$default_idx" ]]; then
            set_var "$var_name" "${options[$((default_idx - 1))]}"
            return 0
        fi

        if [[ "$choice" =~ ^[0-9]+$ ]] && (( 10#$choice >= 1 && 10#$choice <= count )); then
            set_var "$var_name" "${options[$((10#$choice - 1))]}"
            return 0
        fi

        lower_choice="${choice,,}"
        for opt in "${options[@]}"; do
            if [[ "$lower_choice" == "${opt,,}" ]]; then
                set_var "$var_name" "$opt"
                return 0
            fi
        done

        colorize red "Invalid choice. Enter a number between 1 and ${count} (or exact option name)."
    done
}

prompt_boolean() {
    local prompt="$1"
    local default="$2"
    local var_name="$3"
    local default_idx="1"
    local choice lower

    [[ "$default" == "false" ]] && default_idx="2"

    echo "$prompt:"
    if [[ "$default_idx" == "1" ]]; then
        echo -e "  \033[35m1\033[0m) true \033[33m(default)\033[0m"
        echo -e "  \033[35m2\033[0m) false"
    else
        echo -e "  \033[35m1\033[0m) true"
        echo -e "  \033[35m2\033[0m) false \033[33m(default)\033[0m"
    fi

    while true; do
        echo -ne "[-] Select [1-2] (default: ${default_idx} - ${default}): "
        read -r choice
        choice="$(trim "$choice")"
        lower="${choice,,}"
        if [[ -z "$lower" ]]; then
            set_var "$var_name" "$default"
            return 0
        elif [[ "$lower" == "1" || "$lower" == "true" || "$lower" == "y" || "$lower" == "yes" ]]; then
            set_var "$var_name" "true"
            return 0
        elif [[ "$lower" == "2" || "$lower" == "false" || "$lower" == "n" || "$lower" == "no" ]]; then
            set_var "$var_name" "false"
            return 0
        fi
        colorize red "Invalid input. Enter 1 (true) or 2 (false)."
    done
}

validate_port() {
    local port="$1"
    [[ "$port" =~ ^[0-9]+$ ]] && (( 10#$port >= 1 && 10#$port <= 65535 ))
}

validate_ipv4() {
    local ip="$1"
    if [[ ! "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        return 1
    fi
    local a b c d
    IFS='.' read -r a b c d <<< "$ip"
    if (( 10#$a < 0 || 10#$a > 255 || 10#$b < 0 || 10#$b > 255 || 10#$c < 0 || 10#$c > 255 || 10#$d < 0 || 10#$d > 255 )); then
        return 1
    fi
    return 0
}

validate_ipv6() {
    local ip="$1"
    # Strip optional zone ID (e.g. fe80::1%eth0)
    ip="${ip%%%*}"
    [[ -z "$ip" || "$ip" != *:* ]] && return 1
    if command -v python3 &> /dev/null; then
        python3 -c 'import ipaddress, sys; ipaddress.IPv6Address(sys.argv[1])' "$ip" &> /dev/null
        return $?
    fi
    # Pure bash fallback for IPv6 validation (handles :: compression and IPv4-mapped suffix)
    [[ "$ip" =~ ^[0-9a-fA-F:.]+$ ]] || return 1
    # Reject single leading/trailing colon (only "::" is allowed at edges)
    [[ "$ip" == :* && "$ip" != ::* ]] && return 1
    [[ "$ip" == *: && "$ip" != *:: ]] && return 1
    # At most one "::"
    local rest="${ip#*::}"
    if [[ "$rest" != "$ip" && "$rest" == *::* ]]; then
        return 1
    fi
    # Cannot have triple colons
    [[ "$ip" == *:::* ]] && return 1
    local left right
    local -a lparts=() rparts=()
    local groups=0 part
    if [[ "$ip" == *::* ]]; then
        left="${ip%%::*}"
        right="${ip#*::}"
        [[ -n "$left" ]] && IFS=':' read -r -a lparts <<< "$left"
        [[ -n "$right" ]] && IFS=':' read -r -a rparts <<< "$right"
    else
        IFS=':' read -r -a lparts <<< "$ip"
    fi
    for part in "${lparts[@]}"; do
        [[ "$part" =~ ^[0-9a-fA-F]{1,4}$ ]] || return 1
        ((groups++))
    done
    local rcount=${#rparts[@]} idx=0
    for part in "${rparts[@]}"; do
        ((idx++))
        if [[ $idx -eq $rcount && "$part" == *.* ]]; then
            validate_ipv4 "$part" || return 1
            ((groups += 2))
        else
            [[ "$part" =~ ^[0-9a-fA-F]{1,4}$ ]] || return 1
            ((groups++))
        fi
    done
    if [[ "$ip" != *::* && $rcount -eq 0 && ${#lparts[@]} -gt 0 ]]; then
        local last="${lparts[$((${#lparts[@]} - 1))]}"
        if [[ "$last" == *.* ]]; then
            # Recount properly for uncompressed IPv4-mapped IPv6
            groups=0
            local lcount=${#lparts[@]} li=0
            for part in "${lparts[@]}"; do
                ((li++))
                if [[ $li -eq $lcount ]]; then
                    validate_ipv4 "$part" || return 1
                    ((groups += 2))
                else
                    [[ "$part" =~ ^[0-9a-fA-F]{1,4}$ ]] || return 1
                    ((groups++))
                fi
            done
        fi
    fi
    if [[ "$ip" == *::* ]]; then
        (( groups < 8 )) && return 0 || return 1
    else
        (( groups == 8 )) && return 0 || return 1
    fi
}

validate_cidr() {
    local cidr="$1"
    if [[ ! "$cidr" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]{1,2})$ ]]; then
        echo "e.g. 10.10.10.1/24" >&2
        return 1
    fi
    local ip mask a b c d
    IFS='/' read -r ip mask <<< "$cidr"
    IFS='.' read -r a b c d <<< "$ip"
    if (( 10#$a < 0 || 10#$a > 255 || 10#$b < 0 || 10#$b > 255 || 10#$c < 0 || 10#$c > 255 || 10#$d < 0 || 10#$d > 255 )); then
        echo "IPv4 octets must be 0-255" >&2
        return 1
    fi
    if (( 10#$mask < 1 || 10#$mask > 32 )); then
        echo "prefix length must be 1-32" >&2
        return 1
    fi
    if (( 10#$mask < 31 )); then
        local ip_int=$(( (10#$a << 24) | (10#$b << 16) | (10#$c << 8) | 10#$d ))
        local mask_int=$(( (0xFFFFFFFF << (32 - 10#$mask)) & 0xFFFFFFFF ))
        local net_int=$(( ip_int & mask_int ))
        local broadcast_int=$(( net_int | (~mask_int & 0xFFFFFFFF) ))
        if (( ip_int == net_int || ip_int == broadcast_int )); then
            local host_int=$(( net_int + 1 ))
            local ha=$(( (host_int >> 24) & 0xFF ))
            local hb=$(( (host_int >> 16) & 0xFF ))
            local hc=$(( (host_int >> 8) & 0xFF ))
            local hd=$(( host_int & 0xFF ))
            echo "${ha}.${hb}.${hc}.${hd}/${mask}" >&2
            return 1
        fi
    fi
    return 0
}

prompt_int() {
    local prompt="$1"
    local default="$2"
    local var_name="$3"
    local min_val="$4"
    local max_val="$5"
    local value
    while true; do
        prompt_with_default "$prompt" "$default" "$var_name"
        value="$(trim "${!var_name}")"
        if [[ "$value" =~ ^[0-9]+$ ]] && (( 10#$value >= min_val )); then
            if [[ -z "$max_val" ]] || (( 10#$value <= max_val )); then
                value="${value#"${value%%[!0]*}"}"
                value="${value:-0}"
                set_var "$var_name" "$value"
                break
            fi
        fi
        if [[ -n "$max_val" ]]; then
            colorize red "Invalid number. Enter an integer between $min_val and $max_val."
        else
            colorize red "Invalid number. Enter an integer >= $min_val."
        fi
    done
}

detect_server_ip() {
    local ip=""
    if command -v ip &> /dev/null; then
        ip=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i=1; i<=NF; i++) if ($i=="src") {print $(i+1); exit}}')
    fi
    if [[ -z "$ip" ]] && command -v hostname &> /dev/null; then
        ip=$(hostname -I 2>/dev/null | tr ' ' '\n' | grep -E '^[0-9]{1,3}(\.[0-9]{1,3}){3}$' | head -n1)
    fi
    printf '%s' "$ip"
}

detect_server_ipv6() {
    local ip6=""
    if command -v ip &> /dev/null; then
        ip6=$(ip -6 route get 2001:4860:4860::8888 2>/dev/null | awk '{for (i=1; i<=NF; i++) if ($i=="src") {print $(i+1); exit}}')
        if [[ -z "$ip6" ]]; then
            ip6=$(ip -6 addr show scope global 2>/dev/null | awk '/inet6 / {sub(/\/.*/, "", $2); print $2; exit}')
        fi
    fi
    printf '%s' "$ip6"
}

detect_default_interface() {
    local iface=""
    if command -v ip &> /dev/null; then
        iface=$(ip -4 route show default 2>/dev/null | awk '/default/ {for (i=1; i<=NF; i++) if ($i=="dev") {print $(i+1); exit}}')
        if [[ -z "$iface" ]]; then
            iface=$(ip route show default 2>/dev/null | awk '/default/ {for (i=1; i<=NF; i++) if ($i=="dev") {print $(i+1); exit}}')
        fi
        if [[ -z "$iface" ]]; then
            iface=$(ip -o link show up 2>/dev/null | awk -F': ' '$2 != "lo" {print $2; exit}' | cut -d'@' -f1)
        fi
    fi
    printf '%s' "$iface"
}

install_dependencies() {
    local missing=()
    command -v jq &> /dev/null || missing+=("jq")
    command -v curl &> /dev/null || missing+=("curl")
    if ! command -v unzip &> /dev/null && ! command -v python3 &> /dev/null; then
        missing+=("unzip")
    fi
    [[ ${#missing[@]} -eq 0 ]] && return 0

    if command -v apt-get &> /dev/null; then
        colorize yellow "Installing required packages: ${missing[*]}..."
        apt-get update && apt-get install -y "${missing[@]}"
    elif command -v dnf &> /dev/null; then
        colorize yellow "Installing required packages: ${missing[*]}..."
        dnf install -y "${missing[@]}"
    elif command -v yum &> /dev/null; then
        colorize yellow "Installing required packages: ${missing[*]}..."
        yum install -y "${missing[@]}"
    else
        colorize red "Error: Unsupported package manager. Please install manually: ${missing[*]}"
        press_key
        exit 1
    fi
}

extract_zip() {
    local zip_file="$1"
    local dest_dir="$2"
    if command -v unzip &> /dev/null; then
        unzip -oq "$zip_file" -d "$dest_dir"
    elif command -v python3 &> /dev/null; then
        python3 -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$zip_file" "$dest_dir"
    else
        colorize red "Error: Neither unzip nor python3 is available."
        return 1
    fi
}

download_and_extract_backhaul() {
    local caller="${1:-startup}"
    if [[ "$caller" != "menu" && -f "${config_dir}/backhaul_premium" ]]; then
        [[ ! -x "${config_dir}/backhaul_premium" ]] && chmod +x "${config_dir}/backhaul_premium"
        return 0
    fi

    if [[ "$caller" == "menu" ]]; then
        colorize cyan "Downloading Backhaul Core strictly from:" bold
        echo "  $CORE_ZIP_URL"
        colorize cyan "Restart all services after updating to new core." bold
    fi

    local arch
    arch="$(uname -m)"
    if [[ "$arch" != "x86_64" ]]; then
        colorize yellow "Warning: Archive contains an x86_64 (amd64) Linux binary, detected arch: $arch."
    fi

    local download_dir zip_path extract_dir found_bin
    download_dir="$(mktemp -d)"
    zip_path="$download_dir/backhaul-core.zip"
    extract_dir="$download_dir/extracted"
    mkdir -p "$extract_dir"

    echo "Downloading Backhaul Core..."
    if ! curl -fSL --retry 2 --connect-timeout 15 --max-time 120 -o "$zip_path" "$CORE_ZIP_URL"; then
        colorize red "Download failed from $CORE_ZIP_URL"
        rm -rf "$download_dir"
        [[ "$caller" == "menu" ]] && { press_key; return 1; }
        exit 1
    fi

    if ! extract_zip "$zip_path" "$extract_dir"; then
        colorize red "Failed to extract backhaul-core.zip."
        rm -rf "$download_dir"
        [[ "$caller" == "menu" ]] && { press_key; return 1; }
        exit 1
    fi

    found_bin=""
    if [[ -f "$extract_dir/backhaul-core/backhaul_premium" ]]; then
        found_bin="$extract_dir/backhaul-core/backhaul_premium"
    else
        found_bin="$(find "$extract_dir" -type f -name "backhaul_premium" | head -n1)"
    fi

    if [[ -z "$found_bin" || ! -s "$found_bin" ]]; then
        colorize red "Error: backhaul_premium binary not found inside archive."
        rm -rf "$download_dir"
        [[ "$caller" == "menu" ]] && { press_key; return 1; }
        exit 1
    fi

    mkdir -p "$config_dir" "$CERT_DIR"
    cp -f "$found_bin" "${config_dir}/backhaul_premium.new"
    chmod +x "${config_dir}/backhaul_premium.new"
    mv -f "${config_dir}/backhaul_premium.new" "${config_dir}/backhaul_premium"
    rm -rf "$download_dir"
    colorize green "✔ Backhaul Core installed from GitHub zip."
    [[ "$caller" == "menu" ]] && press_key
    return 0
}

install_dependencies
download_and_extract_backhaul "startup"
[[ -f "${config_dir}/backhaul_premium" && ! -x "${config_dir}/backhaul_premium" ]] && chmod +x "${config_dir}/backhaul_premium"

declare -A CONFIG

reset_config() {
    CONFIG=()
}

prompt_connection_section() {
    local mode="$1"  # server or client
    colorize blue "━━━ Connection Configuration (IPv4 / IPv6) ━━━" bold
    if [[ "$mode" == "server" ]]; then
        local bind_mode bind_port bind_host custom_addr
        prompt_choice "Select Bind Address Mode" "1" bind_mode \
            "Dual-Stack (:Port — accepts IPv4 & IPv6)" \
            "IPv6 Wildcard ([::]:Port — accepts IPv6 & IPv4)" \
            "Custom (IPv4:Port or [IPv6]:Port)"
        case "$bind_mode" in
            "Dual-Stack"*)
                prompt_int "Listen Port" "8443" bind_port 1 65535
                CONFIG[bind_addr]=":${bind_port}"
                ;;
            "IPv6 Wildcard"*)
                prompt_int "Listen Port" "8443" bind_port 1 65535
                CONFIG[bind_addr]="[::]:${bind_port}"
                ;;
            *)
                while true; do
                    prompt_with_default "Bind Address (IPv4:Port or [IPv6]:Port)" "[::]:8443" custom_addr
                    custom_addr="$(trim "$custom_addr")"
                    if [[ -z "$custom_addr" ]]; then
                        colorize red "Bind address cannot be empty."
                        continue
                    fi
                    if [[ "$custom_addr" =~ ^[0-9]+$ ]]; then
                        custom_addr=":${custom_addr}"
                    fi
                    if [[ "$custom_addr" =~ ^:([0-9]{1,5})$ ]]; then
                        bind_port="${BASH_REMATCH[1]}"
                        if validate_port "$bind_port"; then
                            CONFIG[bind_addr]="$custom_addr"
                            break
                        fi
                    elif [[ "$custom_addr" =~ ^\[([^]]+)\]:([0-9]{1,5})$ ]]; then
                        bind_host="${BASH_REMATCH[1]}"
                        bind_port="${BASH_REMATCH[2]}"
                        if validate_ipv6 "$bind_host" && validate_port "$bind_port"; then
                            CONFIG[bind_addr]="$custom_addr"
                            break
                        fi
                    elif [[ "$custom_addr" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}:([0-9]{1,5})$ ]]; then
                        bind_host="${custom_addr%:*}"
                        bind_port="${BASH_REMATCH[2]}"
                        if validate_ipv4 "$bind_host" && validate_port "$bind_port"; then
                            CONFIG[bind_addr]="$custom_addr"
                            break
                        fi
                    fi
                    colorize red "Invalid format. Use :Port, IPv4:Port, or [IPv6]:Port (e.g. [2001:db8::1]:8443)."
                done
                ;;
        esac
    else
        local remote_host remote_port
        while true; do
            echo -ne "[*] IRAN Server Address [IPv4:Port], [[IPv6]:Port], or [Domain:Port]: "
            read -r CONFIG[remote_addr]
            CONFIG[remote_addr]="$(trim "${CONFIG[remote_addr]}")"
            if [[ -z "${CONFIG[remote_addr]}" ]]; then
                colorize red "Server address cannot be empty."
                continue
            fi
            if [[ "${CONFIG[remote_addr]}" =~ ^\[([^]]+)\]:([0-9]{1,5})$ ]]; then
                remote_host="${BASH_REMATCH[1]}"
                remote_port="${BASH_REMATCH[2]}"
                if validate_ipv6 "$remote_host" && validate_port "$remote_port"; then
                    break
                fi
                colorize red "Invalid IPv6 address or port (e.g. [2001:db8::1]:8443, port 1-65535)."
            elif [[ "${CONFIG[remote_addr]}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}:([0-9]{1,5})$ ]]; then
                remote_host="${CONFIG[remote_addr]%:*}"
                remote_port="${BASH_REMATCH[2]}"
                if validate_ipv4 "$remote_host" && validate_port "$remote_port"; then
                    break
                fi
                colorize red "Invalid IPv4 address or port (port 1-65535)."
            elif [[ "${CONFIG[remote_addr]}" =~ ^[a-zA-Z0-9.-]+:([0-9]{1,5})$ ]]; then
                remote_port="${BASH_REMATCH[1]}"
                if validate_port "$remote_port"; then
                    break
                fi
                colorize red "Invalid port. Must be between 1 and 65535."
            else
                colorize red "Invalid format. Use IPv4:Port, [IPv6]:Port, or Domain:Port."
            fi
        done
        if [[ "${CONFIG[transport_type]}" == "ws" || "${CONFIG[transport_type]}" == "wss" || "${CONFIG[transport_type]}" == "wsmux" || "${CONFIG[transport_type]}" == "wssmux" || "${CONFIG[transport_type]}" == "xwsmux" ]]; then
            while true; do
                echo -ne "[-] Edge IPv4 / IPv6 / Domain (optional, press Enter to skip): "
                read -r CONFIG[edge_ip]
                CONFIG[edge_ip]="$(trim "${CONFIG[edge_ip]}")"
                [[ -z "${CONFIG[edge_ip]}" ]] && break
                # Strip accidental brackets around bare IPv6 host
                if [[ "${CONFIG[edge_ip]}" =~ ^\[([^]]+)\]$ ]]; then
                    CONFIG[edge_ip]="${BASH_REMATCH[1]}"
                fi
                if validate_ipv4 "${CONFIG[edge_ip]}" || validate_ipv6 "${CONFIG[edge_ip]}" || [[ "${CONFIG[edge_ip]}" =~ ^[a-zA-Z0-9.-]+$ ]]; then
                    break
                fi
                colorize red "Invalid Edge address. Enter a valid IPv4, IPv6, or domain."
            done
        fi
        CONFIG[dial_timeout]="10"
        CONFIG[retry_interval]="3"
    fi
    echo ""
}

VALID_ALGORITHMS=("aes-256-gcm" "chacha20-poly1305" "aes-128-gcm")

prompt_security_section() {
    local is_ipx="$1"
    colorize blue "━━━ Security Configuration ━━━" bold
    if [[ "$is_ipx" == "true" ]]; then
        prompt_boolean "Enable Encryption" "true" CONFIG[enable_encryption]
        if [[ "${CONFIG[enable_encryption]}" == "true" ]]; then
            echo
            prompt_choice "Select Encryption Algorithm" "1" CONFIG[algorithm] "${VALID_ALGORITHMS[@]}"
            while true; do
                prompt_with_default "PSK (base64, must match both servers)" "pN9m6m0tH3nE3V8xKZ6Lq5yYcW2K1S7QG9u4cF0A8M4=" CONFIG[psk]
                CONFIG[psk]="$(trim "${CONFIG[psk]}")"
                [[ -n "${CONFIG[psk]}" ]] && break
                colorize red "PSK cannot be empty when encryption is enabled."
            done
            prompt_int "KDF Iterations" "100000" CONFIG[kdf_iterations] 1 ""
        fi
    else
        while true; do
            prompt_with_default "Security Token" "your_token" CONFIG[token]
            CONFIG[token]="$(trim "${CONFIG[token]}")"
            [[ -n "${CONFIG[token]}" ]] && break
            colorize red "Security token cannot be empty."
        done
        CONFIG[enable_encryption]="false"
    fi
    echo ""
}

prompt_transport_section() {
    local mode="$1"
    local is_ipx="false"
    colorize blue "━━━ Transport Configuration ━━━" bold
    local valid_transports=(tcp tcpmux xtcpmux ws wss wsmux wssmux xwsmux anytls tun)
    prompt_choice "Select transport" "" CONFIG[transport_type] "${valid_transports[@]}"

    if [[ "${CONFIG[transport_type]}" == "tun" ]]; then
        echo
        local encapsulations=(tcp ipx)
        prompt_choice "Select TUN encapsulation" "2" CONFIG[tun_encapsulation] "${encapsulations[@]}"
    fi
    echo
    if [[ "${CONFIG[tun_encapsulation]}" == "ipx" ]]; then
        is_ipx="true"
    fi
    if [[ "$is_ipx" != "true" ]]; then
        prompt_boolean "Enable TCP_NODELAY" "true" CONFIG[nodelay]
    fi
    if [[ "$mode" == "server" ]]; then
        if [[ "${CONFIG[transport_type]}" == "tcp" ]]; then
            prompt_boolean "Accept UDP over TCP" "false" CONFIG[accept_udp]
        fi
        if [[ ! "${CONFIG[transport_type]}" =~ ^(tun|ws)$ ]] && [[ "$is_ipx" != "true" ]]; then
            prompt_boolean "Enable Proxy Protocol" "false" CONFIG[proxy_protocol]
        fi
    else
        if [[ "${CONFIG[transport_type]}" != "tun" ]]; then
            prompt_int "Connection Pool" "8" CONFIG[connection_pool] 1 ""
        fi
    fi
    CONFIG[heartbeat_interval]="10"
    CONFIG[heartbeat_timeout]="25"
    if [[ "$is_ipx" != "true" ]]; then
        CONFIG[keepalive_period]="40"
    fi
    echo ""
}

prompt_mux_section() {
    local transport="$1"
    [[ ! "$transport" =~ mux$ ]] && return
    colorize blue "━━━ Mux Configuration ━━━" bold
    prompt_choice "Select Mux Version" "2" CONFIG[mux_version] "1" "2"
    prompt_int "Mux Concurrency" "8" CONFIG[mux_concurrency] 1 ""
    CONFIG[mux_framesize]="32768"
    CONFIG[mux_recievebuffer]="4194304"
    CONFIG[mux_streambuffer]="2097152"
    echo ""
}

prompt_tun_section() {
    local transport="$1"
    local mode="$2"
    local is_ipx="$3"
    [[ "$transport" != "tun" ]] && return
    colorize blue "━━━ TUN Configuration ━━━" bold
    while true; do
        prompt_with_default "TUN Device Name" "backhaul" CONFIG[tun_name]
        CONFIG[tun_name]="$(trim "${CONFIG[tun_name]}")"
        if [[ -n "${CONFIG[tun_name]}" && ${#CONFIG[tun_name]} -le 15 && "${CONFIG[tun_name]}" =~ ^[A-Za-z0-9._-]+$ ]]; then
            break
        fi
        colorize red "Invalid TUN device name (1-15 chars: letters, digits, '.', '_', '-')."
    done
    local default_local default_remote
    if [[ "$mode" == "server" ]]; then
        default_local="10.10.10.1/24"
        default_remote="10.10.10.2/24"
    else
        default_local="10.10.10.2/24"
        default_remote="10.10.10.1/24"
    fi
    local suggested
    while true; do
        prompt_with_default "TUN Local Address (CIDR)" "$default_local" CONFIG[tun_local_addr]
        CONFIG[tun_local_addr]="$(trim "${CONFIG[tun_local_addr]}")"
        if suggested=$(validate_cidr "${CONFIG[tun_local_addr]}" 2>&1); then
            break
        fi
        colorize red "Invalid CIDR. Suggested: $suggested"
    done
    local local_ip="${CONFIG[tun_local_addr]%%/*}"
    while true; do
        prompt_with_default "TUN Remote Address (CIDR)" "$default_remote" CONFIG[tun_remote_addr]
        CONFIG[tun_remote_addr]="$(trim "${CONFIG[tun_remote_addr]}")"
        if suggested=$(validate_cidr "${CONFIG[tun_remote_addr]}" 2>&1); then
            local remote_ip="${CONFIG[tun_remote_addr]%%/*}"
            if [[ "$remote_ip" == "$local_ip" ]]; then
                colorize red "Remote TUN IP cannot be the same as Local TUN IP ($local_ip)."
                continue
            fi
            break
        fi
        colorize red "Invalid CIDR format. Suggested: $suggested"
    done
    if [[ "${CONFIG[tun_local_addr]##*/}" == "32" || "${CONFIG[tun_remote_addr]##*/}" == "32" ]]; then
        colorize yellow "Warning: /32 TUN CIDRs do not create an automatic subnet route on Linux; prefer /24 or /30."
    fi
    prompt_int "Health Port" "1234" CONFIG[tun_health_port] 1 65535
    if [[ "$is_ipx" == "true" ]]; then
        prompt_int "MTU" "1320" CONFIG[tun_mtu] 128 65535
    else
        prompt_int "MTU" "1500" CONFIG[tun_mtu] 128 65535
    fi
    echo ""
}

prompt_tls_section() {
    local mode="$1"
    local transport="$2"
    [[ ! "$transport" =~ ^(anytls|wss|wssmux)$ ]] && return
    colorize blue "━━━ TLS Configuration ━━━" bold
    if [[ "$transport" == "anytls" ]]; then
        prompt_with_default "SNI" "www.digikala.com" CONFIG[tls_sni]
        CONFIG[tls_sni]="$(trim "${CONFIG[tls_sni]}")"
    fi
    if [[ "$mode" == "client" ]]; then
        echo
        return
    fi
    if [[ ! -f "$CERT_FILE" || ! -f "$KEY_FILE" ]]; then
        if ! command -v openssl &> /dev/null; then
            colorize red "Error: openssl is not installed. Please install openssl or provide cert/key paths manually."
        else
            colorize red "[*] TLS certificate or key missing, generating self-signed EC (prime256v1) cert..."
            if openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -x509 -days 365 -sha256 -keyout "$KEY_FILE" -out "$CERT_FILE" -subj "/CN=backhaul.com"; then
                colorize green "[*] Generated $CERT_FILE and $KEY_FILE"
            else
                colorize red "Error: Failed to generate TLS certificate/key."
            fi
        fi
        echo
    fi
    while true; do
        prompt_with_default "TLS Certificate Path" "$CERT_FILE" CONFIG[tls_cert]
        CONFIG[tls_cert]="$(trim "${CONFIG[tls_cert]}")"
        [[ -f "${CONFIG[tls_cert]}" ]] && break
        colorize red "Certificate file not found: ${CONFIG[tls_cert]}"
    done
    while true; do
        prompt_with_default "TLS Key Path" "$KEY_FILE" CONFIG[tls_key]
        CONFIG[tls_key]="$(trim "${CONFIG[tls_key]}")"
        [[ -f "${CONFIG[tls_key]}" ]] && break
        colorize red "Key file not found: ${CONFIG[tls_key]}"
    done
    echo ""
}

prompt_tuning_section() {
    local is_ipx="$1"
    local is_tun="$2"
    colorize blue "━━━ Tuning Configuration ━━━" bold
    prompt_boolean "Enable Auto Tuning" "true" CONFIG[auto_tuning]
    echo
    local valid_tuning_profiles=(balanced fast latency resource)
    prompt_choice "Select Kernel Tuning Profile" "1" CONFIG[tuning_profile] "${valid_tuning_profiles[@]}"
    prompt_int "Workers (0 = auto)" "0" CONFIG[workers] 0 ""
    if [[ "$is_tun" != "true" ]]; then
        prompt_int "Channel Size" "4096" CONFIG[channel_size] 0 ""
    else
        CONFIG[channel_size]="10000"
    fi
    if [[ "$is_ipx" == "true" ]]; then
        prompt_int "Batch Size" "2048" CONFIG[batch_size] 1 ""
        prompt_int "SO_SNDBUF (0 = auto)" "0" CONFIG[so_sndbuf] 0 ""
    else
        prompt_int "TCP MSS (0 = auto)" "0" CONFIG[tcp_mss] 0 ""
        prompt_int "SO_RCVBUF (0 = auto)" "0" CONFIG[so_rcvbuf] 0 ""
        prompt_int "SO_SNDBUF (0 = auto)" "0" CONFIG[so_sndbuf] 0 ""
    fi
    if [[ "$is_tun" != "true" ]] && [[ "$is_ipx" != "true" ]]; then
        echo
        local valid_buffer_profiles=(extreme_low_cpu ultra_low_cpu low_cpu balanced low_memory)
        prompt_choice "Select Buffer Profile" "4" CONFIG[buffer_profile] "${valid_buffer_profiles[@]}"
        prompt_int "Read Timeout" "120" CONFIG[read_timeout] 0 ""
    fi
    echo ""
}

prompt_logging_section() {
    colorize blue "━━━ Logging Configuration ━━━" bold
    local valid_levels=(panic fatal error warn info debug trace)
    prompt_choice "Select Log Level" "5" CONFIG[log_level] "${valid_levels[@]}"
    echo ""
}

prompt_accept_udp_section() {
    local accept_udp="$1"
    [[ "$accept_udp" != "true" ]] && return
    CONFIG[ring_size]="64"
    CONFIG[frame_size]="2048"
    CONFIG[peer_idle_timeout_s]="120"
    CONFIG[write_timeout_ms]="3"
}

prompt_ports_section() {
    local mode="$1"
    local is_tun="$2"
    [[ "$mode" != "server" ]] && return
    if [[ "$is_tun" != "true" ]]; then
        colorize blue "━━━ Port Mapping Configuration ━━━" bold
        colorize green "Supported formats:"
        echo "  1. 443           - Listen on 443, forward to 443"
        echo "  2. 443=5000      - Listen on 443, forward to 5000"
        echo "  3. 443-600       - Listen on range 443-600"
        echo "  4. 443-600:5201  - Range forwarding to 5201"
        echo ""
        echo -ne "Enter port mappings (comma-separated): "
        read -r CONFIG[ports_mapping]
        CONFIG[ports_mapping]="$(trim "${CONFIG[ports_mapping]}")"
        echo ""
    else
        colorize blue "━━━ Port Mapping Configuration (tun helper) ━━━" bold
        colorize magenta "Forwarder: 'backhaul' for TCP (IPv4+IPv6), 'iptables' for TCP+UDP (IPv4 only in core)"
        prompt_choice "Select Forwarder" "1" CONFIG[forwarder] "backhaul" "iptables"
        echo ""
        colorize green "Supported formats:"
        echo "  1. 443           - Listen on 443, forward to 443"
        echo "  2. 443=5000      - Listen on 443, forward to 5000"
        echo ""
        echo -ne "Enter port mappings (comma-separated): "
        read -r CONFIG[ports_mapping]
        CONFIG[ports_mapping]="$(trim "${CONFIG[ports_mapping]}")"
        echo ""
    fi
}

prompt_network_interface() {
    local default_iface="$1"
    local -a ifaces=()
    local line name default_idx="" i choice

    if command -v ip &> /dev/null; then
        while IFS= read -r line; do
            name="${line%%@*}"
            [[ -n "$name" && "$name" != "lo" ]] && ifaces+=("$name")
        done < <(ip -o link show up 2>/dev/null | awk -F': ' '{print $2}')
    fi

    if [[ ${#ifaces[@]} -gt 0 ]]; then
        echo "Select Network Interface:"
        for i in "${!ifaces[@]}"; do
            local num=$((i + 1))
            if [[ "${ifaces[$i]}" == "$default_iface" ]]; then
                default_idx="$num"
                echo -e "  \033[35m${num}\033[0m) ${ifaces[$i]} \033[33m(default)\033[0m"
            else
                echo -e "  \033[35m${num}\033[0m) ${ifaces[$i]}"
            fi
        done
        [[ -z "$default_idx" && -n "$default_iface" ]] && default_iface="${ifaces[0]}" && default_idx="1"
        while true; do
            if [[ -n "$default_idx" ]]; then
                echo -ne "[-] Select [1-${#ifaces[@]}] or type name (default: ${default_idx} - ${default_iface}): "
            else
                echo -ne "[-] Select [1-${#ifaces[@]}] or type name: "
            fi
            read -r choice
            choice="$(trim "$choice")"
            if [[ -z "$choice" && -n "$default_iface" ]]; then
                CONFIG[ipx_interface]="$default_iface"
            elif [[ "$choice" =~ ^[0-9]+$ ]] && (( 10#$choice >= 1 && 10#$choice <= ${#ifaces[@]} )); then
                CONFIG[ipx_interface]="${ifaces[$((10#$choice - 1))]}"
            else
                CONFIG[ipx_interface]="$choice"
            fi
            if [[ -z "${CONFIG[ipx_interface]}" ]]; then
                colorize red "Network interface cannot be empty."
                continue
            fi
            if command -v ip &> /dev/null && ! ip link show "${CONFIG[ipx_interface]}" &> /dev/null; then
                colorize red "Interface '${CONFIG[ipx_interface]}' does not exist on this system."
                continue
            fi
            return 0
        done
    else
        while true; do
            prompt_with_default "Network Interface" "$default_iface" CONFIG[ipx_interface]
            CONFIG[ipx_interface]="$(trim "${CONFIG[ipx_interface]}")"
            [[ -n "${CONFIG[ipx_interface]}" ]] && return 0
            colorize red "Network interface cannot be empty."
        done
    fi
}

check_ipx_environment() {
    local iface="${CONFIG[ipx_interface]}"
    local listen_ip="${CONFIG[ipx_listen_ip]}"
    local profile="${CONFIG[ipx_profile]}"

    if [[ -r "/sys/class/net/${iface}/type" ]]; then
        local if_type
        if_type="$(cat "/sys/class/net/${iface}/type" 2>/dev/null)"
        if [[ "$if_type" != "1" ]]; then
            colorize yellow "Warning: Interface '$iface' is not Ethernet (type=$if_type). IPX AF_PACKET RX requires an Ethernet (L2) interface."
        fi
    fi

    if command -v ip &> /dev/null && [[ -n "$listen_ip" ]]; then
        if ! ip -4 addr show 2>/dev/null | grep -Fq "inet ${listen_ip}/"; then
            colorize yellow "Warning: Listen IP '$listen_ip' is not assigned to a local interface (if behind NAT, use your private interface IP)."
        fi
    fi

    if [[ -r "/proc/sys/net/ipv4/conf/${iface}/rp_filter" ]]; then
        local rpf
        rpf="$(cat "/proc/sys/net/ipv4/conf/${iface}/rp_filter" 2>/dev/null)"
        if [[ "$rpf" == "1" ]]; then
            colorize yellow "Note: rp_filter on '$iface' is strict (1); if packets drop, test with: sysctl -w net.ipv4.conf.${iface}.rp_filter=2"
        fi
    fi

    if [[ "$profile" == "bip" ]]; then
        colorize yellow "Note for tun+ipx+bip: BIP uses raw IPv4 protocol 58 (0x3A)."
        echo "  - Ensure ISP/cloud firewall allows IP protocol 58 (-p 58) in both directions."
        if command -v iptables &> /dev/null; then
            local allow_p58="false"
            prompt_boolean "Add iptables ACCEPT rules for IP protocol 58 (INPUT/OUTPUT)?" "false" allow_p58
            if [[ "$allow_p58" == "true" ]]; then
                iptables -C INPUT -p 58 -j ACCEPT 2>/dev/null || iptables -I INPUT -p 58 -j ACCEPT
                iptables -C OUTPUT -p 58 -j ACCEPT 2>/dev/null || iptables -I OUTPUT -p 58 -j ACCEPT
                colorize green "✔ Added iptables ACCEPT rules for IP protocol 58."
            fi
        fi
    fi
}

prompt_ipx_section() {
    local is_ipx="$1"
    local mode="$2"
    [[ "$is_ipx" != "true" ]] && return
    colorize blue "━━━ IPX Configuration (IPv4 only in core) ━━━" bold
    colorize yellow "Note: backhaul_premium's IPX engine (icmp/ipip/udp/tcp/gre/bip) only supports IPv4 outer addresses. For IPv6 outer connectivity, use tun+tcp or another transport."
    CONFIG[ipx_mode]="$mode"
    local available_profiles=("icmp" "ipip" "udp" "tcp" "gre" "bip")
    prompt_choice "Select IPX Profile" "4" CONFIG[ipx_profile] "${available_profiles[@]}"

    local default_listen_ip="${SERVER_IP:-}"
    while true; do
        prompt_with_default "Listen IP" "$default_listen_ip" CONFIG[ipx_listen_ip]
        CONFIG[ipx_listen_ip]="$(trim "${CONFIG[ipx_listen_ip]}")"
        validate_ipv4 "${CONFIG[ipx_listen_ip]}" && break
        colorize red "Invalid Listen IP. Please enter a valid IPv4 address."
    done

    while true; do
        prompt_with_default "Destination IP" "" CONFIG[ipx_dst_ip]
        CONFIG[ipx_dst_ip]="$(trim "${CONFIG[ipx_dst_ip]}")"
        validate_ipv4 "${CONFIG[ipx_dst_ip]}" && break
        colorize red "Invalid Destination IP. Please enter a valid IPv4 address."
    done

    local interface
    interface="$(detect_default_interface)"
    prompt_network_interface "$interface"

    check_ipx_environment

    if [[ "${CONFIG[ipx_profile]}" == "icmp" ]]; then
        prompt_int "ICMP Type" "0" CONFIG[ipx_icmp_type] 0 255
        prompt_int "ICMP Code" "0" CONFIG[ipx_icmp_code] 0 255
    fi
    echo ""
}

generate_toml_config() {
    local mode="$1"
    local output_file="$2"
    local is_tun="$3"
    local is_ipx="$4"
    {
        if [[ "$mode" == "server" ]] && [[ "$is_ipx" == "false" ]]; then
            echo "[listener]"
            echo "bind_addr = \"$(toml_escape "${CONFIG[bind_addr]}")\""
            echo ""
        elif [[ "$is_ipx" == "false" ]]; then
            echo "[dialer]"
            echo "remote_addr = \"$(toml_escape "${CONFIG[remote_addr]}")\""
            [[ -n "${CONFIG[edge_ip]}" ]] && echo "edge_ip = \"$(toml_escape "${CONFIG[edge_ip]}")\""
            echo "dial_timeout = ${CONFIG[dial_timeout]}"
            echo "retry_interval = ${CONFIG[retry_interval]}"
            echo ""
        fi
        echo "[transport]"
        echo "type = \"$(toml_escape "${CONFIG[transport_type]}")\""
        [[ -n "${CONFIG[nodelay]}" ]] && echo "nodelay = ${CONFIG[nodelay]}"
        [[ -n "${CONFIG[keepalive_period]}" ]] && echo "keepalive_period = ${CONFIG[keepalive_period]}"
        if [[ "$mode" == "server" ]]; then
            [[ -n "${CONFIG[accept_udp]}" ]] && echo "accept_udp = ${CONFIG[accept_udp]}"
            [[ -n "${CONFIG[proxy_protocol]}" ]] && echo "proxy_protocol = ${CONFIG[proxy_protocol]}"
        else
            [[ -n "${CONFIG[connection_pool]}" ]] && [[ "${CONFIG[connection_pool]}" != "0" ]] && \
                echo "connection_pool = ${CONFIG[connection_pool]}"
        fi
        [[ -n "${CONFIG[heartbeat_interval]}" ]] && echo "heartbeat_interval = ${CONFIG[heartbeat_interval]}"
        [[ -n "${CONFIG[heartbeat_timeout]}" ]] && echo "heartbeat_timeout = ${CONFIG[heartbeat_timeout]}"
        echo ""
        if [[ "$is_tun" == "true" ]]; then
            echo "[tun]"
            echo "encapsulation = \"$(toml_escape "${CONFIG[tun_encapsulation]}")\""
            echo "name = \"$(toml_escape "${CONFIG[tun_name]}")\""
            echo "local_addr = \"$(toml_escape "${CONFIG[tun_local_addr]}")\""
            echo "remote_addr = \"$(toml_escape "${CONFIG[tun_remote_addr]}")\""
            echo "health_port = ${CONFIG[tun_health_port]}"
            echo "mtu = ${CONFIG[tun_mtu]}"
            echo ""
        fi
        if [[ "$is_ipx" == "true" ]]; then
            echo "[ipx]"
            echo "mode = \"$(toml_escape "${CONFIG[ipx_mode]}")\""
            echo "profile = \"$(toml_escape "${CONFIG[ipx_profile]}")\""
            echo "listen_ip = \"$(toml_escape "${CONFIG[ipx_listen_ip]}")\""
            echo "dst_ip = \"$(toml_escape "${CONFIG[ipx_dst_ip]}")\""
            echo "interface = \"$(toml_escape "${CONFIG[ipx_interface]}")\""
            [[ -n "${CONFIG[ipx_icmp_type]}" ]] && echo "icmp_type = ${CONFIG[ipx_icmp_type]}"
            [[ -n "${CONFIG[ipx_icmp_code]}" ]] && echo "icmp_code = ${CONFIG[ipx_icmp_code]}"
            echo ""
        fi
        if [[ "${CONFIG[transport_type]}" =~ mux$ ]]; then
            echo "[mux]"
            echo "mux_version = ${CONFIG[mux_version]}"
            echo "mux_framesize = ${CONFIG[mux_framesize]}"
            echo "mux_recievebuffer = ${CONFIG[mux_recievebuffer]}"
            echo "mux_streambuffer = ${CONFIG[mux_streambuffer]}"
            [[ -n "${CONFIG[mux_concurrency]}" ]] && echo "mux_concurrency = ${CONFIG[mux_concurrency]}"
            echo ""
        fi
        echo "[security]"
        if [[ "$is_ipx" == "true" ]]; then
            echo "enable_encryption = ${CONFIG[enable_encryption]}"
            [[ "${CONFIG[enable_encryption]}" == "true" ]] && {
                echo "algorithm = \"$(toml_escape "${CONFIG[algorithm]}")\""
                echo "psk = \"$(toml_escape "${CONFIG[psk]}")\""
                echo "kdf_iterations = ${CONFIG[kdf_iterations]}"
            }
        else
            echo "token = \"$(toml_escape "${CONFIG[token]}")\""
        fi
        echo ""
        if [[ -n "${CONFIG[tls_sni]}" || -n "${CONFIG[tls_cert]}" ]]; then
            echo "[tls]"
            [[ -n "${CONFIG[tls_sni]}" ]]  && echo "sni = \"$(toml_escape "${CONFIG[tls_sni]}")\""
            [[ -n "${CONFIG[tls_cert]}" ]] && echo "tls_cert = \"$(toml_escape "${CONFIG[tls_cert]}")\""
            [[ -n "${CONFIG[tls_key]}" ]]  && echo "tls_key = \"$(toml_escape "${CONFIG[tls_key]}")\""
            echo ""
        fi
        echo "[tuning]"
        [[ -n "${CONFIG[auto_tuning]}" ]]     && echo "auto_tuning = ${CONFIG[auto_tuning]}"
        [[ -n "${CONFIG[tuning_profile]}" ]]  && echo "tuning_profile = \"$(toml_escape "${CONFIG[tuning_profile]}")\""
        [[ -n "${CONFIG[workers]}" ]]         && echo "workers = ${CONFIG[workers]}"
        [[ -n "${CONFIG[channel_size]}" ]]    && echo "channel_size = ${CONFIG[channel_size]}"
        [[ -n "${CONFIG[tcp_mss]}" ]]         && echo "tcp_mss = ${CONFIG[tcp_mss]}"
        [[ -n "${CONFIG[so_rcvbuf]}" ]]       && echo "so_rcvbuf = ${CONFIG[so_rcvbuf]}"
        [[ -n "${CONFIG[so_sndbuf]}" ]]       && echo "so_sndbuf = ${CONFIG[so_sndbuf]}"
        [[ -n "${CONFIG[buffer_profile]}" ]]  && echo "buffer_profile = \"$(toml_escape "${CONFIG[buffer_profile]}")\""
        [[ -n "${CONFIG[batch_size]}" ]]      && echo "batch_size = ${CONFIG[batch_size]}"
        [[ -n "${CONFIG[read_timeout]}" ]]    && echo "read_timeout = ${CONFIG[read_timeout]}"
        echo ""
        if [[ "${CONFIG[accept_udp]}" == "true" ]]; then
            echo "[accept_udp]"
            echo "ring_size = ${CONFIG[ring_size]}"
            echo "frame_size = ${CONFIG[frame_size]}"
            echo "peer_idle_timeout_s = ${CONFIG[peer_idle_timeout_s]}"
            echo "write_timeout_ms = ${CONFIG[write_timeout_ms]}"
            echo ""
        fi
        echo "[logging]"
        echo "log_level = \"$(toml_escape "${CONFIG[log_level]}")\""
        echo ""
        if [[ "$mode" == "server" ]]; then
            echo "[ports]"
            [[ -n "${CONFIG[forwarder]}" ]] && echo "forwarder = \"$(toml_escape "${CONFIG[forwarder]}")\""
            echo "mapping = ["
            local port clean_port
            IFS=',' read -r -a ports <<< "${CONFIG[ports_mapping]}"
            for port in "${ports[@]}"; do
                clean_port="${port//[[:space:]]/}"
                [[ -n "$clean_port" ]] && echo "    \"$(toml_escape "$clean_port")\","
            done
            echo "]"
        fi
    } > "$output_file"
}

configure_server() {
    local mode="$1"  # server or client
    local mode_name
    if [[ "$mode" == "server" ]]; then
        mode_name="IRAN (Server)"
    else
        mode_name="KHAREJ (Client)"
    fi
    clear
    colorize cyan "Configuring $mode_name" bold
    echo ""
    reset_config
    prompt_transport_section "$mode"
    local is_tun="false"
    local is_ipx="false"
    [[ "${CONFIG[transport_type]}" == "tun" ]] && is_tun="true"
    [[ "${CONFIG[tun_encapsulation]}" == "ipx" ]] && is_ipx="true"
    prompt_tun_section "${CONFIG[transport_type]}" "$mode" "$is_ipx"
    prompt_ipx_section "$is_ipx" "$mode"
    if [[ "$is_ipx" != "true" ]]; then
        prompt_connection_section "$mode"
    fi
    prompt_security_section "$is_ipx"
    prompt_accept_udp_section "${CONFIG[accept_udp]}"
    prompt_mux_section "${CONFIG[transport_type]}"
    prompt_tls_section "$mode" "${CONFIG[transport_type]}"
    prompt_tuning_section "$is_ipx" "$is_tun"
    prompt_logging_section
    prompt_ports_section "$mode" "$is_tun"
    local tunnel_port=""
    if [[ "$mode" == "server" ]] && [[ "${CONFIG[bind_addr]}" == *:* ]]; then
        tunnel_port="${CONFIG[bind_addr]##*:}"
    elif [[ "$mode" == "client" ]] && [[ "${CONFIG[remote_addr]}" == *:* ]]; then
        tunnel_port="${CONFIG[remote_addr]##*:}"
    fi
    if ! validate_port "$tunnel_port"; then
        tunnel_port="${CONFIG[tun_health_port]}"
    fi
    if ! validate_port "$tunnel_port"; then
        colorize red "Error: Could not determine a valid tunnel port."
        press_key
        return 1
    fi
    local config_file
    if [[ "$mode" == "server" ]]; then
        config_file="${config_dir}/iran${tunnel_port}.toml"
    else
        config_file="${config_dir}/kharej${tunnel_port}.toml"
    fi
    if ! generate_toml_config "$mode" "$config_file" "$is_tun" "$is_ipx" || [[ ! -f "$config_file" ]]; then
        colorize red "Error: Failed to write configuration file $config_file."
        press_key
        return 1
    fi
    local service_type
    [[ "$mode" == "server" ]] && service_type="iran" || service_type="kharej"
    create_systemd_service "$service_type" "$tunnel_port" "$config_file"
    if [[ "$is_ipx" == "true" && "${CONFIG[ipx_profile]}" == "bip" ]]; then
        echo ""
        colorize cyan "BIP debug check (run if status stays Disconnected):"
        echo "  tcpdump -ni ${CONFIG[ipx_interface]} \"proto 58\""
        echo "  journalctl -u backhaul-${service_type}${tunnel_port}.service -n 30 --no-pager"
    fi
    echo ""
    colorize green "✔ Configuration completed successfully!" bold
    echo ""
    press_key
}

create_systemd_service() {
    local type="$1"
    local port="$2"
    local config_file="$3"
    local service_name="backhaul-${type}${port}.service"
    local service_file="${service_dir}/${service_name}"
    local desc_type
    desc_type="$(tr '[:lower:]' '[:upper:]' <<< "${type:0:1}")${type:1}"
    [[ -f "${config_dir}/backhaul_premium" && ! -x "${config_dir}/backhaul_premium" ]] && chmod +x "${config_dir}/backhaul_premium"
    cat > "$service_file" <<EOF
[Unit]
Description=Backhaul $desc_type Port $port
After=network.target
[Service]
Type=simple
User=root
ExecStart=${config_dir}/backhaul_premium -c "$config_file"
Restart=always
RestartSec=3
LimitNOFILE=1048576
TasksMax=infinity
LimitMEMLOCK=infinity
StandardOutput=journal
StandardError=journal
[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    if systemctl enable --now "$service_name" >/dev/null 2>&1; then
        sleep 1
        if systemctl is-active --quiet "$service_name"; then
            colorize green "✔ Service backhaul-${type}${port} created and started" bold
        else
            colorize red "✖ Service backhaul-${type}${port} failed to stay running. Check: journalctl -u $service_name -n 30 --no-pager" bold
        fi
    else
        colorize red "✖ Failed to enable/start service $service_name. Check: journalctl -u $service_name -n 30 --no-pager" bold
    fi
}

SERVER_IP="$(detect_server_ip)"
SERVER_IPV6="$(detect_server_ipv6)"
SERVER_LOOKUP_IP="${SERVER_IP:-$SERVER_IPV6}"
SERVER_COUNTRY=$(curl -sS --max-time 1 "http://ipwhois.app/json/$SERVER_LOOKUP_IP" 2>/dev/null | jq -r '.country // empty' 2>/dev/null)
SERVER_ISP=$(curl -sS --max-time 1 "http://ipwhois.app/json/$SERVER_LOOKUP_IP" 2>/dev/null | jq -r '.isp // empty' 2>/dev/null)

display_logo() {
    echo -e "\033[36m"
    cat << "EOF"
▗▄▄▖  ▗▄▖  ▗▄▄▖▗▖ ▗▖▗▖ ▗▖ ▗▄▖ ▗▖ ▗▖▗▖
▐▌ ▐▌▐▌ ▐▌▐▌   ▐▌▗▞▘▐▌ ▐▌▐▌ ▐▌▐▌ ▐▌▐▌
▐▛▀▚▖▐▛▀▜▌▐▌   ▐▛▚▖ ▐▛▀▜▌▐▛▀▜▌▐▌ ▐▌▐▌
▐▙▄▞▘▐▌ ▐▌▝▚▄▄▖▐▌ ▐▌▐▌ ▐▌▐▌ ▐▌▝▚▄▞▘▐▙▄▄▖
Lightning-fast reverse tunneling solution
EOF
    echo -e "\033[0m\033[32m"
    echo -e "Script Version: \033[33m${SCRIPT_VERSION}\033[32m"
    [[ -f "${config_dir}/backhaul_premium" && -x "${config_dir}/backhaul_premium" ]] && \
        echo -e "Core Version: \033[33m$("$config_dir/backhaul_premium" -v)\033[32m"
    echo -e "Telegram Channel: \033[33m@Gozar_XRay\033[0m"
}

display_server_info() {
    echo -e "\e[93m═══════════════════════════════════════════\e[0m"
    echo -e "\033[36mIPv4 Address:\033[0m ${SERVER_IP:-N/A}"
    [[ -n "$SERVER_IPV6" ]] && echo -e "\033[36mIPv6 Address:\033[0m $SERVER_IPV6"
    echo -e "\033[36mLocation:\033[0m $SERVER_COUNTRY"
    echo -e "\033[36mDatacenter:\033[0m $SERVER_ISP"
}

display_backhaul_core_status() {
    if [[ -f "${config_dir}/backhaul_premium" ]]; then
        echo -e "\033[36mBackhaul Core:\033[0m \033[32mInstalled\033[0m"
    else
        echo -e "\033[36mBackhaul Core:\033[0m \033[31mNot installed\033[0m"
    fi
    echo -e "\e[93m═══════════════════════════════════════════\e[0m"
}

check_config_backup() {
    local missing_services=() config fname location tunnel_port service_file entry confirm config_file desc_loc service_name
    for config in "${config_dir}"/iran*.toml "${config_dir}"/kharej*.toml; do
        [ -e "$config" ] || continue
        fname=$(basename "$config")
        if [[ "$fname" =~ ^(iran|kharej)([0-9]+)\.toml$ ]]; then
            location="${BASH_REMATCH[1]}"
            tunnel_port="${BASH_REMATCH[2]}"
            service_file="${service_dir}/backhaul-${location}${tunnel_port}.service"
            if [[ ! -f "$service_file" ]]; then
                missing_services+=("$service_file:$location:$tunnel_port")
            fi
        fi
    done
    [[ ${#missing_services[@]} -eq 0 ]] && return 0
    echo
    colorize red "Missing service files:" bold
    for entry in "${missing_services[@]}"; do
        service_file="${entry%%:*}"
        location="${entry#*:}"; location="${location%%:*}"
        tunnel_port="${entry##*:}"
        echo "- $service_file (type: $location, port: $tunnel_port)"
    done
    echo
    prompt_boolean "Create missing service files?" "true" confirm
    if [[ "$confirm" == "true" ]]; then
        [[ -f "${config_dir}/backhaul_premium" && ! -x "${config_dir}/backhaul_premium" ]] && chmod +x "${config_dir}/backhaul_premium"
        for entry in "${missing_services[@]}"; do
            service_file="${entry%%:*}"
            location="${entry#*:}"; location="${location%%:*}"
            tunnel_port="${entry##*:}"
            config_file="${config_dir}/${location}${tunnel_port}.toml"
            service_name="$(basename "$service_file")"
            desc_loc="$(tr '[:lower:]' '[:upper:]' <<< "${location:0:1}")${location:1}"
            cat > "$service_file" <<EOF
[Unit]
Description=Backhaul $desc_loc Port $tunnel_port
After=network.target
[Service]
Type=simple
User=root
ExecStart=${config_dir}/backhaul_premium -c "$config_file"
Restart=always
RestartSec=3
LimitNOFILE=1048576
TasksMax=infinity
LimitMEMLOCK=infinity
StandardOutput=journal
StandardError=journal
[Install]
WantedBy=multi-user.target
EOF
            systemctl daemon-reload
            if systemctl enable --now "$service_name" >/dev/null 2>&1; then
                echo "Created and started $service_name"
            else
                colorize red "Failed to start $service_name. Check: journalctl -u $service_name -n 30 --no-pager"
            fi
        done
    fi
    sleep 2
}

check_config_backup

check_tunnel_status() {
    if ! ls "$config_dir"/*.toml 1> /dev/null 2>&1; then
        colorize red "No config files found." bold
        press_key
        return 1
    fi
    clear
    colorize yellow "Checking all services status..." bold
    sleep 1
    echo
    for config_path in "$config_dir"/{iran,kharej}*.toml; do
        [ -f "$config_path" ] || continue
        config_name=$(basename "$config_path")
        config_name="${config_name%.toml}"
        service_name="backhaul-${config_name}.service"
        if [[ "$config_name" =~ ^iran([0-9]+)$ ]]; then
            port="${BASH_REMATCH[1]}"
            if systemctl is-active --quiet "$service_name"; then
                colorize green "Iran service (port $port) is running"
            else
                colorize red "Iran service (port $port) is not running"
            fi
        elif [[ "$config_name" =~ ^kharej([0-9]+)$ ]]; then
            port="${BASH_REMATCH[1]}"
            if systemctl is-active --quiet "$service_name"; then
                colorize green "Kharej service (port $port) is running"
            else
                colorize red "Kharej service (port $port) is not running"
            fi
        fi
    done
    echo
    press_key
}

tunnel_management() {
    if ! ls "$config_dir"/*.toml 1> /dev/null 2>&1; then
        colorize red "No config files found." bold
        press_key
        return 1
    fi
    clear
    colorize cyan "Existing services:" bold
    echo
    local index=1
    declare -a configs=()
    for config_path in "$config_dir"/{iran,kharej}*.toml; do
        [ -f "$config_path" ] || continue
        config_name=$(basename "$config_path")
        if [[ "$config_name" =~ ^iran([0-9]+)\.toml$ ]]; then
            port="${BASH_REMATCH[1]}"
            configs+=("$config_path")
            echo -e "\033[35m${index}\033[0m) \033[32mIran\033[0m (port: \033[33m$port\033[0m)"
            ((index++))
        elif [[ "$config_name" =~ ^kharej([0-9]+)\.toml$ ]]; then
            port="${BASH_REMATCH[1]}"
            configs+=("$config_path")
            echo -e "\033[35m${index}\033[0m) \033[32mKharej\033[0m (port: \033[33m$port\033[0m)"
            ((index++))
        fi
    done
    if [[ ${#configs[@]} -eq 0 ]]; then
        colorize red "No tunnel config files found." bold
        press_key
        return 1
    fi
    echo -e "\033[35m0\033[0m) Return"
    echo
    echo -ne "Enter your choice (0 to return): "
    read -r choice
    [[ "$choice" == "0" ]] && return
    while ! [[ "$choice" =~ ^[0-9]+$ ]] || (( 10#$choice < 1 || 10#$choice > ${#configs[@]} )); do
        colorize red "Invalid choice."
        echo -ne "Enter your choice (0 to return): "
        read -r choice
        [[ "$choice" == "0" ]] && return
    done
    selected_config="${configs[$((10#$choice - 1))]}"
    config_name=$(basename "${selected_config%.toml}")
    service_name="backhaul-${config_name}.service"
    clear
    colorize cyan "Manage $config_name:" bold
    echo
    echo -e "\033[31m1)\033[0m Remove this tunnel"
    echo -e "\033[33m2)\033[0m Restart this tunnel"
    echo "3) View service logs"
    echo "4) View service status"
    echo "0) Return"
    echo
    read -r -p "Enter your choice [0-4]: " choice
    case $choice in
        1) destroy_tunnel "$selected_config" ;;
        2) restart_service "$service_name" ;;
        3) view_service_logs "$service_name" ;;
        4) view_service_status "$service_name" ;;
        0) return ;;
        *) colorize red "Invalid option!" && sleep 1 ;;
    esac
}

destroy_tunnel() {
    local config_path="$1"
    local config_name service_name service_path
    config_name=$(basename "${config_path%.toml}")
    service_name="backhaul-${config_name}.service"
    service_path="$service_dir/$service_name"
    [ -f "$config_path" ] && rm -f "$config_path"
    systemctl disable --now "$service_name" >/dev/null 2>&1 || true
    [ -f "$service_path" ] && rm -f "$service_path"
    systemctl daemon-reload
    echo
    colorize green "Tunnel destroyed successfully!" bold
    echo
    press_key
}

restart_service() {
    echo
    colorize yellow "Restarting $1" bold
    if [[ -f "${service_dir}/$1" ]] || systemctl cat "$1" >/dev/null 2>&1; then
        if systemctl restart "$1"; then
            colorize green "Service restarted successfully" bold
        else
            colorize red "Service failed to restart. Check: journalctl -u $1 -n 30 --no-pager" bold
        fi
        echo
    else
        colorize red "Service not found"
    fi
    press_key
}

view_service_logs() {
    clear
    journalctl -eu "$1" -f -o cat
}

view_service_status() {
    clear
    systemctl status "$1"
    press_key
}

remove_core() {
    if find "$config_dir" -type f -name "*.toml" | grep -q .; then
        colorize red "Delete all services first."
        sleep 3
        return 1
    fi
    local confirm
    prompt_boolean "Remove Backhaul-Core?" "false" confirm
    if [[ "$confirm" == "true" ]]; then
        [[ -d "$config_dir" ]] && rm -rf "$config_dir"
        colorize green "Backhaul-Core removed." bold
    fi
    press_key
}

update_script() {
    colorize yellow "Script auto-update is disabled to keep this fixed version."
    press_key
    return 0
}

configure_tunnel() {
    [[ ! -d "$config_dir" ]] && {
        colorize red "Install Backhaul-Core first."
        press_key
        return 1
    }
    clear
    echo ""
    colorize green "1) Configure IRAN (Server)" bold
    colorize magenta "2) Configure KHAREJ (Client)" bold
    echo "0) Return"
    echo ""
    read -r -p "Enter your choice [0-2]: " configure_choice
    case "$configure_choice" in
        1) configure_server "server" ;;
        2) configure_server "client" ;;
        0) return ;;
        *) colorize red "Invalid option!" && sleep 1 ;;
    esac
}

display_menu() {
    clear
    display_logo
    display_server_info
    display_backhaul_core_status
    echo
    colorize green " 1. Configure a new tunnel" bold
    colorize red " 2. Tunnel management" bold
    colorize cyan " 3. Check tunnel status" bold
    echo " 4. Update Backhaul Core"
    echo " 5. Update script"
    echo " 6. Remove Backhaul Core"
    echo " 0. Exit"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
}

read_option() {
    read -r -p "Enter your choice [0-6]: " choice
    case $choice in
        1) configure_tunnel ;;
        2) tunnel_management ;;
        3) check_tunnel_status ;;
        4) download_and_extract_backhaul "menu" ;;
        5) update_script ;;
        6) remove_core ;;
        0) exit 0 ;;
        *) colorize red "Invalid option!" && sleep 1 ;;
    esac
}

while true; do
    display_menu
    read_option
done
