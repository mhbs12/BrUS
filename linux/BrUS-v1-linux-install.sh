#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# BrUS Keyboard Layout - Instalador Linux Universal (sem XCompose)
# Suporta múltiplas distros (incluindo imutáveis/NixOS), Wayland e X11,
# e diversos Desktop Environments e Window Managers.
# ==============================================================================

REPO_SYMBOLS_URL="https://raw.githubusercontent.com/mhbs12/BrUS/main/linux/symbols/brus"

XKB_USER_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/xkb"
XKB_USER_SYMBOLS="$XKB_USER_DIR/symbols/brus"
XKB_USER_XML="$XKB_USER_DIR/rules/evdev.xml"

XKB_SYS_DIR="/usr/share/X11/xkb"
XKB_SYS_SYMBOLS="$XKB_SYS_DIR/symbols/brus"
XKB_SYS_XML="$XKB_SYS_DIR/rules/evdev.xml"
XKB_SYS_LST="$XKB_SYS_DIR/rules/evdev.lst"

AUTOSTART_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/autostart"
AUTOSTART_DESKTOP="$AUTOSTART_DIR/brus-layout.desktop"
LOCAL_ACTIVATE_SCRIPT="$HOME/.local/bin/brus-activate.sh"
LEGACY_ACTIVATE_SCRIPT="$HOME/.brus-activate.sh"

# Opções de CLI
AUTO_YES=false
USER_ONLY=false
USER_ONLY_EXPLICIT=false
UNINSTALL=false

# Estado detectado
DISTRO_ID="unknown"
DISTRO_NAME="Linux"
DISTRO_FAMILY="unknown"
IS_IMMUTABLE=false
IMMUTABLE_REASON=""
SESSION_TYPE="tty"
DE_WM="unknown"
KDE_VERSION=""
SYSTEM_INSTALLED=false
TMP_DIR=""

# ==============================================================================
# Cores e logging
# ==============================================================================
if [ -t 1 ] && [ "${NO_COLOR:-}" != "1" ]; then
    C_RESET=$'\033[0m'
    C_BOLD=$'\033[1m'
    C_DIM=$'\033[2m'
    C_RED=$'\033[31m'
    C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m'
    C_BLUE=$'\033[34m'
    C_CYAN=$'\033[36m'
else
    C_RESET=""
    C_BOLD=""
    C_DIM=""
    C_RED=""
    C_GREEN=""
    C_YELLOW=""
    C_BLUE=""
    C_CYAN=""
fi

info()    { printf "%sℹ%s  %s\n" "$C_BLUE" "$C_RESET" "$*"; }
ok()      { printf "%s✓%s  %s\n" "$C_GREEN" "$C_RESET" "$*"; }
warn()    { printf "%s⚠%s  %s\n" "$C_YELLOW" "$C_RESET" "$*"; }
err()     { printf "%s✗%s  %s\n" "$C_RED" "$C_RESET" "$*" >&2; }
header()  { printf "\n%s%s%s\n" "$C_BOLD$C_CYAN" "$*" "$C_RESET"; }

cleanup() {
    if [ -n "${TMP_DIR:-}" ] && [ -d "$TMP_DIR" ]; then
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT

# ==============================================================================
# Ajuda e argumentos
# ==============================================================================
show_help() {
    cat << 'EOF'
BrUS Keyboard Layout - Instalador Linux

Uso:
  BrUS-v1-linux-install.sh [opções]

Opções:
  -y, --yes        Modo não-interativo (aceita padrões e ativa automaticamente)
      --user-only  Instala apenas no diretório do usuário (~/.config/xkb), sem sudo
      --uninstall  Remove o layout BrUS (usuário, sistema se aplicável, e autostart)
  -h, --help       Exibe esta ajuda e sai
EOF
}

parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            -y|--yes)
                AUTO_YES=true
                ;;
            --user-only)
                USER_ONLY=true
                USER_ONLY_EXPLICIT=true
                ;;
            --uninstall)
                UNINSTALL=true
                ;;
            -h|--help)
                show_help
                exit 0
                ;;
            *)
                err "Opção desconhecida: $1"
                show_help
                exit 1
                ;;
        esac
        shift
    done
}

# ==============================================================================
# Helper de leitura interativa (seguro para curl | bash)
# ==============================================================================
prompt_yes_no() {
    local prompt="$1"
    local default="${2:-n}"
    local hint reply

    if [ "$AUTO_YES" = true ]; then
        return 0
    fi

    if [ "$default" = "y" ]; then
        hint="[S/n]"
    else
        hint="[s/N]"
    fi

    if [ -t 0 ]; then
        printf "%s %s " "$prompt" "$hint"
        read -r reply || reply=""
    elif [ -r /dev/tty ]; then
        printf "%s %s " "$prompt" "$hint" > /dev/tty
        read -r reply < /dev/tty || reply=""
    else
        [ "$default" = "y" ] && return 0 || return 1
    fi

    case "${reply,,}" in
        s|sim|y|yes) return 0 ;;
        n|nao|não|no) return 1 ;;
        "") [ "$default" = "y" ] && return 0 || return 1 ;;
        *) [ "$default" = "y" ] && return 0 || return 1 ;;
    esac
}

# ==============================================================================
# Detecção de ambiente
# ==============================================================================
is_path_readonly() {
    local target="$1"
    local opts=""
    if command -v findmnt >/dev/null 2>&1; then
        opts="$(findmnt -n -o FSTYPE,OPTIONS -T "$target" 2>/dev/null || true)"
        if printf '%s' "$opts" | grep -Eq '(^|[[:space:],])(ro|erofs|squashfs)([[:space:],]|$)'; then
            return 0
        fi
    elif [ -r /proc/mounts ]; then
        # Fallback simples checando se /usr ou / está montado como ro
        if awk '$2 == "/usr" || $2 == "/" { if ($4 ~ /(^|,)ro(,|$)/ || $3 == "erofs" || $3 == "squashfs") found=1 } END { exit !found }' /proc/mounts 2>/dev/null; then
            return 0
        fi
    fi
    return 1
}

detect_distro() {
    local id="" id_like="" pretty=""
    if [ -r /etc/os-release ]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        id="${ID:-unknown}"
        id_like="${ID_LIKE:-}"
        pretty="${PRETTY_NAME:-${NAME:-$id}}"
    fi

    DISTRO_ID="${id,,}"
    DISTRO_NAME="${pretty:-Linux}"

    local combined="${DISTRO_ID} ${id_like,,}"
    case "$combined" in
        *nixos*)                                    DISTRO_FAMILY="nixos" ;;
        *arch*|*manjaro*|*endeavouros*|*cachyos*)   DISTRO_FAMILY="arch" ;;
        *debian*|*ubuntu*|*pop*|*mint*|*zorin*)     DISTRO_FAMILY="debian" ;;
        *fedora*|*rhel*|*centos*|*rocky*|*alma*|*nobara*|*bazzite*)
                                                    DISTRO_FAMILY="fedora" ;;
        *suse*|*opensuse*)                          DISTRO_FAMILY="opensuse" ;;
        *void*)                                     DISTRO_FAMILY="void" ;;
        *gentoo*)                                   DISTRO_FAMILY="gentoo" ;;
        *alpine*)                                   DISTRO_FAMILY="alpine" ;;
        *)                                          DISTRO_FAMILY="unknown" ;;
    esac

    # Detecta sistemas imutáveis / somente leitura
    if [ "$DISTRO_ID" = "nixos" ]; then
        IS_IMMUTABLE=true
        IMMUTABLE_REASON="NixOS gerencia /usr de forma declarativa"
    elif [ -f /run/ostree-booted ]; then
        IS_IMMUTABLE=true
        IMMUTABLE_REASON="Sistema baseado em OSTree (/usr imutável)"
    elif printf '%s' "$DISTRO_ID" | grep -Eq '^(silverblue|kinoite|bazzite|aurora|bluefin|steamos|microos|aeon|kalpa|immutable)$'; then
        IS_IMMUTABLE=true
        IMMUTABLE_REASON="Distribuição imutável ($DISTRO_NAME)"
    elif [ -d "$XKB_SYS_DIR" ] && is_path_readonly "$XKB_SYS_DIR"; then
        IS_IMMUTABLE=true
        IMMUTABLE_REASON="$XKB_SYS_DIR está em sistema de arquivos somente leitura"
    elif [ ! -d "$XKB_SYS_DIR" ] && is_path_readonly "/"; then
        IS_IMMUTABLE=true
        IMMUTABLE_REASON="Sistema de arquivos raiz somente leitura"
    fi

    if [ "$IS_IMMUTABLE" = true ] && [ "$USER_ONLY_EXPLICIT" = false ]; then
        USER_ONLY=true
    fi
}

detect_session_type() {
    local st="${XDG_SESSION_TYPE:-}"
    st="${st,,}"
    case "$st" in
        wayland|x11)
            SESSION_TYPE="$st"
            ;;
        *)
            if [ -n "${WAYLAND_DISPLAY:-}" ]; then
                SESSION_TYPE="wayland"
            elif [ -n "${DISPLAY:-}" ]; then
                SESSION_TYPE="x11"
            else
                SESSION_TYPE="tty"
            fi
            ;;
    esac
}

has_proc() {
    command -v pgrep >/dev/null 2>&1 && pgrep -x "$1" >/dev/null 2>&1
}

detect_de_wm() {
    local xdg="${XDG_CURRENT_DESKTOP:-}"
    local ds="${DESKTOP_SESSION:-}"
    local xdg_l="${xdg,,}"
    local ds_l="${ds,,}"
    local combined="${xdg_l}:${ds_l}"

    if [ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ] || [[ "$combined" == *hyprland* ]]; then
        DE_WM="hyprland"
    elif [ -n "${SWAYSOCK:-}" ] || [[ "$combined" == *sway* ]]; then
        DE_WM="sway"
    elif [ -n "${NIRI_SOCKET:-}" ] || [[ "$combined" == *niri* ]]; then
        DE_WM="niri"
    elif [[ "$combined" == *river* ]] || has_proc "river"; then
        DE_WM="river"
    elif [[ "$combined" == *wayfire* ]] || has_proc "wayfire"; then
        DE_WM="wayfire"
    elif [[ "$combined" == *cosmic* ]]; then
        DE_WM="cosmic"
    elif [[ "$combined" == *kde* ]] || [[ "$combined" == *plasma* ]] || [ "${KDE_FULL_SESSION:-}" = "true" ]; then
        DE_WM="kde"
        if command -v kwriteconfig6 >/dev/null 2>&1; then
            KDE_VERSION="6"
        elif command -v kwriteconfig5 >/dev/null 2>&1; then
            KDE_VERSION="5"
        fi
    elif [[ "$combined" == *cinnamon* ]]; then
        DE_WM="cinnamon"
    elif [[ "$combined" == *mate* ]]; then
        DE_WM="mate"
    elif [[ "$combined" == *xfce* ]]; then
        DE_WM="xfce"
    elif [[ "$combined" == *budgie* ]]; then
        DE_WM="budgie"
    elif [[ "$combined" == *lxqt* ]]; then
        DE_WM="lxqt"
    elif [[ "$combined" == *gnome* ]]; then
        DE_WM="gnome"
    elif [ -n "${I3SOCK:-}" ] || [[ "$combined" == *i3* ]] || has_proc "i3"; then
        DE_WM="i3"
    elif has_proc "bspwm"; then
        DE_WM="bspwm"
    elif has_proc "awesome"; then
        DE_WM="awesome"
    elif [[ "$combined" == *openbox* ]] || has_proc "openbox"; then
        DE_WM="openbox"
    else
        DE_WM="unknown"
    fi
}

print_environment_summary() {
    local mode_label de_label
    if [ "$USER_ONLY" = true ]; then
        mode_label="Usuário apenas (${XKB_USER_DIR})"
    else
        mode_label="Usuário + Sistema (${XKB_USER_DIR} e ${XKB_SYS_DIR})"
    fi

    de_label="$DE_WM"
    if [ "$DE_WM" = "kde" ] && [ -n "$KDE_VERSION" ]; then
        de_label="kde (Plasma $KDE_VERSION)"
    fi

    header "=== BrUS Keyboard Layout - Instalador Linux ==="
    printf "  %-14s %s (%s)\n" "Distro:" "$DISTRO_NAME" "$DISTRO_FAMILY"
    printf "  %-14s %s\n" "Sessão:" "$SESSION_TYPE"
    printf "  %-14s %s\n" "DE / WM:" "$de_label"
    printf "  %-14s %s\n" "Modo:" "$mode_label"
    if [ "$IS_IMMUTABLE" = true ]; then
        warn "$IMMUTABLE_REASON — usando instalação apenas para o usuário."
    fi
    echo ""
}

# ==============================================================================
# Obtenção do arquivo symbols/brus
# ==============================================================================
fetch_symbols_file() {
    TMP_DIR="$(mktemp -d)"
    local dest="$TMP_DIR/brus"
    local script_dir=""

    if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
        script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
    fi

    if [ -n "$script_dir" ] && [ -f "$script_dir/symbols/brus" ]; then
        cp "$script_dir/symbols/brus" "$dest"
        info "Usando arquivo local: $script_dir/symbols/brus"
    else
        info "Baixando arquivo de símbolos do repositório..."
        if command -v curl >/dev/null 2>&1; then
            curl -fsSL "$REPO_SYMBOLS_URL" -o "$dest"
        elif command -v wget >/dev/null 2>&1; then
            wget -qO "$dest" "$REPO_SYMBOLS_URL"
        else
            err "Nem curl nem wget estão disponíveis para baixar o arquivo de símbolos."
            exit 1
        fi
    fi

    if ! grep -q 'xkb_symbols "basic"' "$dest"; then
        err "O arquivo de símbolos obtido não parece ser um layout XKB válido (falta xkb_symbols \"basic\")."
        exit 1
    fi

    ok "Arquivo de símbolos validado."
}

# ==============================================================================
# Helpers XML / evdev.lst
# ==============================================================================
validate_xml_file() {
    local xml_file="$1"
    if command -v python3 >/dev/null 2>&1; then
        python3 -c 'import xml.etree.ElementTree as ET, sys; ET.parse(sys.argv[1])' "$xml_file"
    elif command -v xmllint >/dev/null 2>&1; then
        xmllint --noout "$xml_file"
    fi
}

brus_xml_block() {
    cat << 'EOF'
    <!-- BrUS-start -->
    <layout>
      <configItem>
        <name>brus</name>
        <shortDescription>brus</shortDescription>
        <description>Portuguese (Brazil, BrUS)</description>
        <countryList>
          <iso3166Id>BR</iso3166Id>
        </countryList>
        <languageList>
          <iso639Id>por</iso639Id>
          <iso639Id>eng</iso639Id>
        </languageList>
      </configItem>
      <variantList/>
    </layout>
    <!-- BrUS-end -->
EOF
}

insert_brus_into_xml() {
    local src_xml="$1"
    local out_xml="$2"
    local block_file="$TMP_DIR/brus_block.xml"
    brus_xml_block > "$block_file"

    awk -v block_file="$block_file" '
        /<\/layoutList>/ && !done {
            while ((getline line < block_file) > 0) {
                print line
            }
            close(block_file)
            done = 1
        }
        { print }
        END {
            if (!done) exit 2
        }
    ' "$src_xml" > "$out_xml"
}

remove_brus_from_xml() {
    local src_xml="$1"
    local out_xml="$2"

    awk '
        /<!-- BrUS-start -->/ { skip_marker = 1; next }
        /<!-- BrUS-end -->/   { skip_marker = 0; next }
        skip_marker { next }
        /^[[:space:]]*<layout>/ {
            in_layout = 1
            buf = $0 "\n"
            next
        }
        in_layout {
            buf = buf $0 "\n"
            if (/<\/layout>/) {
                in_layout = 0
                if (buf !~ /<name>brus<\/name>/) {
                    printf "%s", buf
                }
                buf = ""
            }
            next
        }
        { print }
    ' "$src_xml" > "$out_xml"
}

insert_brus_into_lst() {
    local src_lst="$1"
    local out_lst="$2"

    awk '
        {
            print
            if (!inserted && $0 ~ /^! layout[[:space:]]*$/) {
                print "  brus            Portuguese (Brazil, BrUS)"
                inserted = 1
            }
        }
        END {
            if (!inserted) exit 2
        }
    ' "$src_lst" > "$out_lst"
}

remove_brus_from_lst() {
    local src_lst="$1"
    local out_lst="$2"

    awk '
        BEGIN { in_layout_sec = 0 }
        /^! / {
            in_layout_sec = ($0 ~ /^! layout[[:space:]]*$/)
            print
            next
        }
        in_layout_sec && $0 ~ /^[[:space:]]+brus[[:space:]]+/ { next }
        { print }
    ' "$src_lst" > "$out_lst"
}

# ==============================================================================
# Instalação XKB (Usuário e Sistema)
# ==============================================================================
install_user_xkb() {
    mkdir -p "$XKB_USER_DIR/symbols" "$XKB_USER_DIR/rules"
    cp "$TMP_DIR/brus" "$XKB_USER_SYMBOLS"
    chmod 644 "$XKB_USER_SYMBOLS"
    ok "Layout instalado para o usuário em $XKB_USER_SYMBOLS"

    if [ ! -f "$XKB_USER_XML" ]; then
        cat > "$XKB_USER_XML" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE xkbConfigRegistry SYSTEM "xkb.dtd">
<xkbConfigRegistry version="1.1">
  <layoutList>
$(brus_xml_block)
  </layoutList>
</xkbConfigRegistry>
EOF
        validate_xml_file "$XKB_USER_XML"
        ok "Registro XKB do usuário criado em $XKB_USER_XML"
    elif grep -q '<name>brus</name>' "$XKB_USER_XML"; then
        ok "Registro XKB do usuário já contém 'brus' em $XKB_USER_XML"
    else
        local tmp_xml="$TMP_DIR/user_evdev.xml"
        insert_brus_into_xml "$XKB_USER_XML" "$tmp_xml"
        validate_xml_file "$tmp_xml"
        cp "$tmp_xml" "$XKB_USER_XML"
        ok "Registro XKB do usuário atualizado em $XKB_USER_XML"
    fi
}

run_privileged() {
    if [ "${EUID:-$(id -u)}" -eq 0 ]; then
        "$@"
    elif command -v sudo >/dev/null 2>&1; then
        sudo "$@"
    else
        return 1
    fi
}

install_system_xkb() {
    if [ "$USER_ONLY" = true ]; then
        return 0
    fi

    if [ ! -d "$XKB_SYS_DIR/symbols" ]; then
        warn "$XKB_SYS_DIR não encontrado; mantendo instalação apenas para o usuário."
        return 0
    fi

    info "Instalando no sistema ($XKB_SYS_DIR) — pode solicitar senha sudo..."
    if ! run_privileged true 2>/dev/null; then
        warn "Não foi possível obter privilégios administrativos; continuando com instalação apenas para o usuário."
        USER_ONLY=true
        return 0
    fi

    run_privileged install -m 644 "$TMP_DIR/brus" "$XKB_SYS_SYMBOLS"
    ok "Layout instalado no sistema em $XKB_SYS_SYMBOLS"

    # Atualiza /usr/share/X11/xkb/rules/evdev.xml
    if [ -f "$XKB_SYS_XML" ]; then
        if grep -q '<name>brus</name>' "$XKB_SYS_XML"; then
            ok "$XKB_SYS_XML já contém a entrada 'brus'"
        else
            if [ ! -f "${XKB_SYS_XML}.brus.bak" ]; then
                run_privileged cp "$XKB_SYS_XML" "${XKB_SYS_XML}.brus.bak"
            fi
            local tmp_sys_xml="$TMP_DIR/sys_evdev.xml"
            insert_brus_into_xml "$XKB_SYS_XML" "$tmp_sys_xml"
            if validate_xml_file "$tmp_sys_xml"; then
                run_privileged install -m 644 "$tmp_sys_xml" "$XKB_SYS_XML"
                ok "Entrada 'brus' adicionada em $XKB_SYS_XML"
            else
                err "Validação XML falhou para $XKB_SYS_XML; arquivo original preservado."
                exit 1
            fi
        fi
    fi

    # Atualiza /usr/share/X11/xkb/rules/evdev.lst
    if [ -f "$XKB_SYS_LST" ]; then
        if awk '
            BEGIN { in_sec = 0; found = 0 }
            /^! / { in_sec = ($0 ~ /^! layout[[:space:]]*$/); next }
            in_sec && $0 ~ /^[[:space:]]+brus[[:space:]]+/ { found = 1 }
            END { exit !found }
        ' "$XKB_SYS_LST"; then
            ok "$XKB_SYS_LST já contém a entrada 'brus'"
        else
            if [ ! -f "${XKB_SYS_LST}.brus.bak" ]; then
                run_privileged cp "$XKB_SYS_LST" "${XKB_SYS_LST}.brus.bak"
            fi
            local tmp_sys_lst="$TMP_DIR/sys_evdev.lst"
            insert_brus_into_lst "$XKB_SYS_LST" "$tmp_sys_lst"
            run_privileged install -m 644 "$tmp_sys_lst" "$XKB_SYS_LST"
            ok "Entrada 'brus' adicionada em $XKB_SYS_LST"
        fi
    fi

    # Limpa cache XKB compilado se existir
    if [ -d /var/lib/xkb ] && ls /var/lib/xkb/*.xkm >/dev/null 2>&1; then
        run_privileged rm -f /var/lib/xkb/*.xkm
    fi

    SYSTEM_INSTALLED=true
}

# ==============================================================================
# Limpeza de legado XCompose
# ==============================================================================
check_legacy_xcompose() {
    local xcompose="$HOME/.XCompose"
    if [ -f "$xcompose" ] && grep -qE 'dead_horn|BrUS' "$xcompose"; then
        warn "Detectado $xcompose antigo do BrUS. Esta versão não usa mais XCompose."
        if prompt_yes_no "Deseja mover $xcompose para ${xcompose}.brus-legacy.bak?" "y"; then
            mv "$xcompose" "${xcompose}.brus-legacy.bak"
            ok "Arquivo legado movido para ${xcompose}.brus-legacy.bak"
        fi
    fi

    if [ -f "$LEGACY_ACTIVATE_SCRIPT" ] && grep -qE 'XCOMPOSEFILE|GTK_IM_MODULE=xim' "$LEGACY_ACTIVATE_SCRIPT"; then
        warn "Detectado script legado com XCompose em $LEGACY_ACTIVATE_SCRIPT."
        if prompt_yes_no "Deseja remover $LEGACY_ACTIVATE_SCRIPT?" "y"; then
            rm -f "$LEGACY_ACTIVATE_SCRIPT"
            ok "Script legado removido."
        fi
    fi
}

# ==============================================================================
# Ativação por DE / WM
# ==============================================================================
find_hyprland_config() {
    HYPR_MAIN_CONF=""
    HYPR_CONF_DIR=""
    HYPR_CONF_TYPE=""

    local candidate=""

    # 1º: Variável de ambiente HYPRLAND_CONFIG
    if [ -n "${HYPRLAND_CONFIG:-}" ] && [ -f "$HYPRLAND_CONFIG" ]; then
        HYPR_MAIN_CONF="$HYPRLAND_CONFIG"
        HYPR_CONF_DIR="$(dirname -- "$HYPR_MAIN_CONF")"
        if [[ "$HYPR_MAIN_CONF" == *.lua ]]; then
            HYPR_CONF_TYPE="lua"
        else
            HYPR_CONF_TYPE="conf"
        fi
        info "Configuração do Hyprland detectada via HYPRLAND_CONFIG: $HYPR_MAIN_CONF"
        return 0
    fi

    # 2º: Argumento -c / --config do processo Hyprland em execução
    if command -v pgrep >/dev/null 2>&1; then
        local pid arg prev_is_cfg=""
        for pid in $(pgrep -x Hyprland 2>/dev/null || true); do
            [ -r "/proc/$pid/cmdline" ] || continue
            prev_is_cfg=""
            while IFS= read -r -d '' arg; do
                if [ -n "$prev_is_cfg" ]; then
                    candidate="$arg"
                    break
                fi
                case "$arg" in
                    -c|--config)
                        prev_is_cfg=1
                        ;;
                    --config=*)
                        candidate="${arg#--config=}"
                        break
                        ;;
                esac
            done < "/proc/$pid/cmdline"
            if [ -n "$candidate" ]; then
                candidate="${candidate/#\~/$HOME}"
                if [ -f "$candidate" ]; then
                    HYPR_MAIN_CONF="$candidate"
                    HYPR_CONF_DIR="$(dirname -- "$HYPR_MAIN_CONF")"
                    if [[ "$HYPR_MAIN_CONF" == *.lua ]]; then
                        HYPR_CONF_TYPE="lua"
                    else
                        HYPR_CONF_TYPE="conf"
                    fi
                    info "Configuração do Hyprland detectada via processo ativo: $HYPR_MAIN_CONF"
                    return 0
                fi
                candidate=""
            fi
        done
    fi

    # 3º: Diretório padrão (~/.config/hypr ou $XDG_CONFIG_HOME/hypr)
    local default_dir="${XDG_CONFIG_HOME:-$HOME/.config}/hypr"
    if [ -f "$default_dir/hyprland.lua" ]; then
        HYPR_MAIN_CONF="$default_dir/hyprland.lua"
        HYPR_CONF_DIR="$default_dir"
        HYPR_CONF_TYPE="lua"
        return 0
    elif [ -f "$default_dir/hyprland.conf" ]; then
        HYPR_MAIN_CONF="$default_dir/hyprland.conf"
        HYPR_CONF_DIR="$default_dir"
        HYPR_CONF_TYPE="conf"
        return 0
    elif [ -d "$default_dir" ]; then
        candidate="$(grep -RlE '^[[:space:]]*kb_layout[[:space:]]*=' "$default_dir" --include='*.lua' 2>/dev/null | head -n 1 || true)"
        if [ -n "$candidate" ]; then
            HYPR_MAIN_CONF="$candidate"
            HYPR_CONF_DIR="$default_dir"
            HYPR_CONF_TYPE="lua"
            return 0
        fi
        candidate="$(grep -RlE '^[[:space:]]*kb_layout[[:space:]]*=' "$default_dir" --include='*.conf' 2>/dev/null | head -n 1 || true)"
        if [ -n "$candidate" ]; then
            HYPR_MAIN_CONF="$candidate"
            HYPR_CONF_DIR="$default_dir"
            HYPR_CONF_TYPE="conf"
            return 0
        fi
    fi

    # 4º: Busca automática em $HOME (ex.: dotfiles fora da pasta padrão)
    candidate="$(find "$HOME" -maxdepth 4 \
        \( -name .git -o -name node_modules -o -name .cache -o -name .cargo -o -name .npm -o -name .venv -o -name venv -o -path '*/.local/share/Trash' \) -prune -o \
        \( \( -type f -o -type l \) -name 'hyprland.lua' -print \) 2>/dev/null | head -n 1 || true)"
    if [ -n "$candidate" ]; then
        HYPR_MAIN_CONF="$candidate"
        HYPR_CONF_DIR="$(dirname -- "$HYPR_MAIN_CONF")"
        HYPR_CONF_TYPE="lua"
        info "Configuração do Hyprland encontrada em: $HYPR_MAIN_CONF"
        return 0
    fi

    candidate="$(find "$HOME" -maxdepth 4 \
        \( -name .git -o -name node_modules -o -name .cache -o -name .cargo -o -name .npm -o -name .venv -o -name venv -o -path '*/.local/share/Trash' \) -prune -o \
        \( \( -type f -o -type l \) -name 'hyprland.conf' -print \) 2>/dev/null | head -n 1 || true)"
    if [ -n "$candidate" ]; then
        HYPR_MAIN_CONF="$candidate"
        HYPR_CONF_DIR="$(dirname -- "$HYPR_MAIN_CONF")"
        HYPR_CONF_TYPE="conf"
        info "Configuração do Hyprland encontrada em: $HYPR_MAIN_CONF"
        return 0
    fi

    return 1
}

activate_hyprland() {
    local live_ok=false

    if [ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ] && command -v hyprctl >/dev/null 2>&1; then
        if hyprctl keyword input:kb_layout brus >/dev/null 2>&1; then
            hyprctl keyword input:kb_variant "" >/dev/null 2>&1 || true
            ok "Layout aplicado imediatamente na sessão Hyprland (hyprctl)."
            live_ok=true
        fi
    fi

    local HYPR_MAIN_CONF="" HYPR_CONF_DIR="" HYPR_CONF_TYPE=""
    find_hyprland_config || true

    local target_files=()
    local f=""

    if [ "$HYPR_CONF_TYPE" = "lua" ]; then
        if [ -d "$HYPR_CONF_DIR" ]; then
            while IFS= read -r f; do
                target_files+=("$f")
            done < <(grep -RlE '^[[:space:]]*kb_layout[[:space:]]*=' "$HYPR_CONF_DIR" --include='*.lua' 2>/dev/null || true)
        fi

        if [ "${#target_files[@]}" -gt 0 ]; then
            for f in "${target_files[@]}"; do
                if [ ! -f "${f}.bak" ]; then
                    cp "$f" "${f}.bak"
                fi
                awk '
                    /^[[:space:]]*kb_layout[[:space:]]*=/ {
                        match($0, /^[[:space:]]*/)
                        indent = substr($0, RSTART, RLENGTH)
                        print indent "kb_layout = \"brus\","
                        next
                    }
                    /^[[:space:]]*kb_variant[[:space:]]*=/ {
                        match($0, /^[[:space:]]*/)
                        indent = substr($0, RSTART, RLENGTH)
                        print indent "kb_variant = \"\","
                        next
                    }
                    { print }
                ' "$f" > "$TMP_DIR/hypr_edit.lua"
                cp "$TMP_DIR/hypr_edit.lua" "$f"
                ok "Configuração Hyprland (Lua) atualizada em $f (backup em ${f}.bak)"
            done
        else
            if [ ! -f "${HYPR_MAIN_CONF}.bak" ]; then
                cp "$HYPR_MAIN_CONF" "${HYPR_MAIN_CONF}.bak"
            fi
            cat >> "$HYPR_MAIN_CONF" << 'EOF'

-- Adicionado pelo instalador BrUS
hl.config({
    input = {
        kb_layout = "brus",
        kb_variant = "",
    },
})
EOF
            ok "Bloco hl.config({ input = { kb_layout = \"brus\" } }) adicionado ao final de $HYPR_MAIN_CONF"
        fi

        if [ -d "$HYPR_CONF_DIR" ] && grep -RqE 'GTK_IM_MODULE[[:space:],="]+xim|QT_IM_MODULE[[:space:],="]+xim|XCOMPOSEFILE' "$HYPR_CONF_DIR" --include='*.lua' 2>/dev/null; then
            warn "Variáveis antigas de XCompose/XIM (GTK_IM_MODULE=xim, QT_IM_MODULE=xim ou XCOMPOSEFILE) ainda estão no seu config Lua do Hyprland."
            info "Recomendamos removê-las de $HYPR_CONF_DIR/*.lua, pois o BrUS não utiliza mais XCompose."
        fi
    elif [ "$HYPR_CONF_TYPE" = "conf" ]; then
        if [ -d "$HYPR_CONF_DIR" ]; then
            while IFS= read -r f; do
                target_files+=("$f")
            done < <(grep -RlE '^[[:space:]]*kb_layout[[:space:]]*=' "$HYPR_CONF_DIR" --include='*.conf' 2>/dev/null || true)
        fi

        if [ "${#target_files[@]}" -gt 0 ]; then
            for f in "${target_files[@]}"; do
                if [ ! -f "${f}.bak" ]; then
                    cp "$f" "${f}.bak"
                fi
                awk '
                    /^[[:space:]]*kb_layout[[:space:]]*=/ {
                        match($0, /^[[:space:]]*/)
                        indent = substr($0, RSTART, RLENGTH)
                        print indent "kb_layout = brus"
                        next
                    }
                    /^[[:space:]]*kb_variant[[:space:]]*=/ {
                        match($0, /^[[:space:]]*/)
                        indent = substr($0, RSTART, RLENGTH)
                        print indent "kb_variant ="
                        next
                    }
                    { print }
                ' "$f" > "$TMP_DIR/hypr_edit.conf"
                cp "$TMP_DIR/hypr_edit.conf" "$f"
                ok "Configuração Hyprland atualizada em $f (backup em ${f}.bak)"
            done
        else
            if [ ! -f "${HYPR_MAIN_CONF}.bak" ]; then
                cp "$HYPR_MAIN_CONF" "${HYPR_MAIN_CONF}.bak"
            fi
            cat >> "$HYPR_MAIN_CONF" << 'EOF'

# Adicionado pelo instalador BrUS
input {
    kb_layout = brus
}
EOF
            ok "Bloco input { kb_layout = brus } adicionado ao final de $HYPR_MAIN_CONF"
        fi

        if [ -d "$HYPR_CONF_DIR" ] && grep -RqE 'GTK_IM_MODULE[[:space:],="]+xim|QT_IM_MODULE[[:space:],="]+xim|XCOMPOSEFILE' "$HYPR_CONF_DIR" --include='*.conf' 2>/dev/null; then
            warn "Variáveis antigas de XCompose/XIM (GTK_IM_MODULE=xim, QT_IM_MODULE=xim ou XCOMPOSEFILE) ainda estão no seu config do Hyprland."
            info "Recomendamos removê-las de $HYPR_CONF_DIR/*.conf, pois o BrUS não utiliza mais XCompose."
        fi
    else
        warn "Nenhum arquivo de configuração do Hyprland (hyprland.lua ou hyprland.conf) foi encontrado."
        echo "Adicione manualmente ao seu config:"
        echo ""
        echo "  # Hyprland Lua (hyprland.lua):"
        echo "  hl.config({"
        echo "      input = {"
        echo "          kb_layout = \"brus\","
        echo "      },"
        echo "  })"
        echo ""
        echo "  # Hyprland legado (hyprland.conf):"
        echo "  input {"
        echo "      kb_layout = brus"
        echo "  }"
    fi

    if [ "$live_ok" = false ]; then
        info "Recarregue o Hyprland (ou reinicie a sessão) para aplicar a configuração."
    fi
}

activate_kde() {
    local kwrite="" kread=""
    if command -v kwriteconfig6 >/dev/null 2>&1; then
        kwrite="kwriteconfig6"
        kread="kreadconfig6"
    elif command -v kwriteconfig5 >/dev/null 2>&1; then
        kwrite="kwriteconfig5"
        kread="kreadconfig5"
    fi

    if [ -z "$kwrite" ]; then
        warn "kwriteconfig6/kwriteconfig5 não encontrado."
        echo "Configure manualmente em: Configurações do Sistema → Teclado → Layouts → Adicionar 'brus'."
        return 0
    fi

    local layouts="" variants="" new_layouts="" new_variants=""
    if command -v "$kread" >/dev/null 2>&1; then
        layouts="$("$kread" --file kxkbrc --group Layout --key LayoutList 2>/dev/null || true)"
        variants="$("$kread" --file kxkbrc --group Layout --key VariantList 2>/dev/null || true)"
    fi

    if printf ',%s,' "$layouts" | grep -q ',brus,'; then
        new_layouts="$layouts"
        new_variants="$variants"
    elif [ -z "$layouts" ]; then
        new_layouts="brus"
        new_variants=""
    else
        new_layouts="brus,$layouts"
        if [ -n "$variants" ]; then
            new_variants=",$variants"
        else
            new_variants=""
        fi
    fi

    "$kwrite" --file kxkbrc --group Layout --key Use true
    "$kwrite" --file kxkbrc --group Layout --key LayoutList "$new_layouts"
    if [ -n "$new_variants" ]; then
        "$kwrite" --file kxkbrc --group Layout --key VariantList "$new_variants"
    fi
    ok "kxkbrc atualizado: LayoutList=$new_layouts"

    local reloaded=false
    for qdbus_bin in qdbus6 qdbus qdbus-qt5; do
        if command -v "$qdbus_bin" >/dev/null 2>&1; then
            if "$qdbus_bin" org.kde.keyboard /Layouts org.kde.keyboard.reloadConfig >/dev/null 2>&1; then
                ok "Configuração de teclado do KDE recarregada via D-Bus ($qdbus_bin)."
                reloaded=true
                break
            fi
        fi
    done

    if [ "$reloaded" = false ] && command -v dbus-send >/dev/null 2>&1; then
        if dbus-send --session --type=method_call --dest=org.kde.keyboard /Layouts org.kde.keyboard.reloadConfig >/dev/null 2>&1; then
            ok "Configuração de teclado do KDE recarregada via dbus-send."
            reloaded=true
        fi
    fi

    if [ "$reloaded" = false ]; then
        info "Se o layout não aparecer imediatamente no KDE, faça logout e login."
    fi
}

activate_gnome() {
    if ! command -v gsettings >/dev/null 2>&1; then
        warn "gsettings não encontrado. Adicione o layout 'Portuguese (Brazil, BrUS)' em Configurações → Teclado → Fontes de Entrada."
        return 0
    fi

    gsettings set org.gnome.desktop.input-sources show-all-sources true || true
    local current new_sources
    current="$(gsettings get org.gnome.desktop.input-sources sources 2>/dev/null || echo "[]")"

    if command -v python3 >/dev/null 2>&1; then
        new_sources="$(python3 - "$current" << 'PYEOF'
import ast, sys
raw = sys.argv[1].strip()
if raw.startswith("@a(ss)"):
    raw = raw[6:].strip()
try:
    items = list(ast.literal_eval(raw))
except Exception:
    items = []
entry = ("xkb", "brus")
items = [x for x in items if x != entry]
items.insert(0, entry)
print("[" + ", ".join(f"({a!r}, {b!r})" for a, b in items) + "]")
PYEOF
)"
    else
        if printf '%s' "$current" | grep -q "('xkb', 'brus')"; then
            new_sources="$current"
        elif [ "$current" = "@a(ss) []" ] || [ "$current" = "[]" ] || [ -z "$current" ]; then
            new_sources="[('xkb', 'brus')]"
        else
            new_sources="${current/[/[('xkb', 'brus'), }"
        fi
    fi

    gsettings set org.gnome.desktop.input-sources sources "$new_sources"
    ok "GNOME atualizado via gsettings: $new_sources"
    if [ "$SESSION_TYPE" = "wayland" ]; then
        info "Na primeira instalação no GNOME Wayland, caso o layout não troque imediatamente, basta fazer logout e login."
    fi
}

activate_sway() {
    local sway_conf="${XDG_CONFIG_HOME:-$HOME/.config}/sway/config"
    if [ -n "${SWAYSOCK:-}" ] && command -v swaymsg >/dev/null 2>&1; then
        swaymsg 'input type:keyboard xkb_layout brus' >/dev/null 2>&1 || true
        swaymsg 'input type:keyboard xkb_variant ""' >/dev/null 2>&1 || true
        ok "Layout aplicado na sessão atual do Sway (swaymsg)."
    fi

    if [ -f "$sway_conf" ]; then
        if grep -qE 'xkb_layout[[:space:]]+brus' "$sway_conf"; then
            ok "$sway_conf já configura xkb_layout brus."
        elif prompt_yes_no "Deseja adicionar o bloco input type:keyboard { xkb_layout brus } em $sway_conf?" "y"; then
            cp "$sway_conf" "${sway_conf}.bak"
            cat >> "$sway_conf" << 'EOF'

# Adicionado pelo instalador BrUS
input type:keyboard {
    xkb_layout brus
}
EOF
            ok "Bloco adicionado em $sway_conf (backup em ${sway_conf}.bak)"
        fi
    else
        info "Para tornar permanente no Sway, adicione ao ~/.config/sway/config:"
        echo "  input type:keyboard {"
        echo "      xkb_layout brus"
        echo "  }"
    fi
}

activate_niri() {
    info "Para configurar no Niri, adicione ou atualize em ~/.config/niri/config.kdl:"
    cat << 'EOF'
  input {
      keyboard {
          xkb {
              layout "brus"
          }
      }
  }
EOF
}

activate_river() {
    if command -v riverctl >/dev/null 2>&1; then
        if riverctl keyboard-layout brus >/dev/null 2>&1; then
            ok "Layout aplicado na sessão atual do River (riverctl)."
        fi
    fi
    info "Para tornar permanente no River, adicione ao ~/.config/river/init:"
    echo "  riverctl keyboard-layout brus"
}

activate_xfce() {
    if command -v xfconf-query >/dev/null 2>&1; then
        xfconf-query -c keyboard-layout -p /Default/XkbDisable -n -t bool -s false
        xfconf-query -c keyboard-layout -p /Default/XkbLayout -n -t string -s "brus"
        xfconf-query -c keyboard-layout -p /Default/XkbVariant -n -t string -s ""
        ok "XFCE configurado via xfconf-query (keyboard-layout)."
    else
        warn "xfconf-query não encontrado; configure em Menu → Configurações → Teclado → Layout."
    fi

    if [ "$SESSION_TYPE" = "x11" ] && [ -n "${DISPLAY:-}" ]; then
        apply_x11_now || true
    fi
}

activate_cinnamon() {
    if command -v gsettings >/dev/null 2>&1; then
        gsettings set org.gnome.libgnomekbd.keyboard layouts "['brus']"
        ok "Cinnamon atualizado via gsettings (org.gnome.libgnomekbd.keyboard)."
    fi
    if [ "$SESSION_TYPE" = "x11" ] && [ -n "${DISPLAY:-}" ]; then
        apply_x11_now || true
    fi
}

activate_mate() {
    if command -v gsettings >/dev/null 2>&1; then
        gsettings set org.mate.peripherals-keyboard-xkb.kbd layouts "['brus']"
        ok "MATE atualizado via gsettings (org.mate.peripherals-keyboard-xkb.kbd)."
    fi
    if [ "$SESSION_TYPE" = "x11" ] && [ -n "${DISPLAY:-}" ]; then
        apply_x11_now || true
    fi
}

apply_x11_now() {
    if [ -z "${DISPLAY:-}" ]; then
        return 1
    fi
    if [ "$SYSTEM_INSTALLED" = true ] && command -v setxkbmap >/dev/null 2>&1; then
        setxkbmap -layout brus
        ok "Layout 'brus' aplicado na sessão X11 atual (setxkbmap)."
        return 0
    elif command -v setxkbmap >/dev/null 2>&1 && command -v xkbcomp >/dev/null 2>&1; then
        setxkbmap -layout brus -print | xkbcomp -I"$XKB_USER_DIR" - "$DISPLAY" >/dev/null 2>&1
        ok "Layout 'brus' aplicado na sessão X11 atual (xkbcomp com $XKB_USER_DIR)."
        return 0
    fi
    return 1
}

activate_x11_generic() {
    apply_x11_now || warn "Não foi possível aplicar imediatamente via setxkbmap/xkbcomp (DISPLAY='${DISPLAY:-}')."

    mkdir -p "$(dirname "$LOCAL_ACTIVATE_SCRIPT")" "$AUTOSTART_DIR"

    if [ "$SYSTEM_INSTALLED" = true ]; then
        cat > "$LOCAL_ACTIVATE_SCRIPT" << 'EOF'
#!/usr/bin/env bash
exec setxkbmap -layout brus
EOF
    else
        cat > "$LOCAL_ACTIVATE_SCRIPT" << EOF
#!/usr/bin/env bash
setxkbmap -layout brus -print | xkbcomp -I"${XKB_USER_DIR}" - "\$DISPLAY"
EOF
    fi
    chmod +x "$LOCAL_ACTIVATE_SCRIPT"

    cat > "$AUTOSTART_DESKTOP" << EOF
[Desktop Entry]
Type=Application
Exec=$LOCAL_ACTIVATE_SCRIPT
Hidden=false
NoDisplay=false
X-GNOME-Autostart-enabled=true
Name=BrUS Keyboard Layout
Comment=Aplica o layout BrUS no login
EOF
    ok "Autostart X11 configurado em $AUTOSTART_DESKTOP"

    if [ "$DE_WM" = "i3" ]; then
        info "Para i3wm, você também pode adicionar ao ~/.config/i3/config:"
        if [ "$SYSTEM_INSTALLED" = true ]; then
            echo "  exec_always --no-startup-id setxkbmap brus"
        else
            echo "  exec_always --no-startup-id $LOCAL_ACTIVATE_SCRIPT"
        fi
    fi
}

activate_layout() {
    header "Ativação do layout"
    if ! prompt_yes_no "Deseja ativar o layout BrUS agora para '$DE_WM'?" "y"; then
        info "Ativação ignorada. Os arquivos do layout já estão instalados."
        return 0
    fi

    case "$DE_WM" in
        hyprland)
            activate_hyprland
            ;;
        kde)
            activate_kde
            ;;
        gnome)
            activate_gnome
            ;;
        sway)
            activate_sway
            ;;
        niri)
            activate_niri
            ;;
        xfce)
            activate_xfce
            ;;
        cinnamon)
            activate_cinnamon
            ;;
        mate)
            activate_mate
            ;;
        cosmic)
            info "No COSMIC, abra Configurações → Teclado → Fontes de Entrada e adicione 'Portuguese (Brazil, BrUS)' (brus)."
            ;;
        river)
            activate_river
            ;;
        wayfire)
            info "No Wayfire, adicione em ~/.config/wayfire.ini na seção [input]:"
            echo "  xkb_layout = brus"
            ;;
        i3|bspwm|awesome|openbox|budgie|lxqt)
            activate_x11_generic
            ;;
        *)
            if [ "$SESSION_TYPE" = "x11" ]; then
                activate_x11_generic
            else
                info "Ambiente '$DE_WM' ($SESSION_TYPE) requer configuração manual do layout XKB 'brus'."
                echo "  • Compositor Wayland: defina kb_layout / xkb_layout = brus no arquivo de configuração."
                echo "  • Ambiente gráfico: selecione 'Portuguese (Brazil, BrUS)' nas configurações de teclado."
            fi
            ;;
    esac
}

# ==============================================================================
# Desinstalação
# ==============================================================================
uninstall_brus() {
    TMP_DIR="$(mktemp -d)"
    header "=== Desinstalando BrUS Keyboard Layout ==="

    if [ -f "$XKB_USER_SYMBOLS" ]; then
        rm -f "$XKB_USER_SYMBOLS"
        ok "Removido $XKB_USER_SYMBOLS"
    fi

    if [ -f "$XKB_USER_XML" ]; then
        local tmp_uxml="$TMP_DIR/user_uninstall.xml"
        remove_brus_from_xml "$XKB_USER_XML" "$tmp_uxml"
        if grep -q '<layout>' "$tmp_uxml"; then
            validate_xml_file "$tmp_uxml"
            cp "$tmp_uxml" "$XKB_USER_XML"
            ok "Entrada 'brus' removida de $XKB_USER_XML"
        else
            rm -f "$XKB_USER_XML"
            ok "Removido $XKB_USER_XML (sem outros layouts)"
        fi
    fi

    rmdir "$XKB_USER_DIR/symbols" 2>/dev/null || true
    rmdir "$XKB_USER_DIR/rules" 2>/dev/null || true
    rmdir "$XKB_USER_DIR" 2>/dev/null || true

    local f
    for f in "$LOCAL_ACTIVATE_SCRIPT" "$LEGACY_ACTIVATE_SCRIPT" "$AUTOSTART_DESKTOP"; do
        if [ -f "$f" ]; then
            rm -f "$f"
            ok "Removido $f"
        fi
    done

    if [ "$USER_ONLY" = false ] && [ "$IS_IMMUTABLE" = false ]; then
        local has_sys=false
        [ -f "$XKB_SYS_SYMBOLS" ] && has_sys=true
        [ -f "$XKB_SYS_XML" ] && grep -q '<name>brus</name>' "$XKB_SYS_XML" && has_sys=true
        [ -f "$XKB_SYS_LST" ] && grep -Eq '^[[:space:]]+brus[[:space:]]+' "$XKB_SYS_LST" && has_sys=true

        if [ "$has_sys" = true ]; then
            info "Removendo arquivos do sistema ($XKB_SYS_DIR)..."
            if run_privileged true 2>/dev/null; then
                [ -f "$XKB_SYS_SYMBOLS" ] && run_privileged rm -f "$XKB_SYS_SYMBOLS" && ok "Removido $XKB_SYS_SYMBOLS"

                if [ -f "$XKB_SYS_XML" ] && grep -q '<name>brus</name>' "$XKB_SYS_XML"; then
                    local tmp_sxml="$TMP_DIR/sys_uninstall.xml"
                    remove_brus_from_xml "$XKB_SYS_XML" "$tmp_sxml"
                    if validate_xml_file "$tmp_sxml"; then
                        run_privileged install -m 644 "$tmp_sxml" "$XKB_SYS_XML"
                        ok "Entrada 'brus' removida de $XKB_SYS_XML"
                    else
                        err "Falha ao validar XML ao remover de $XKB_SYS_XML; arquivo preservado."
                    fi
                fi

                if [ -f "$XKB_SYS_LST" ]; then
                    local tmp_slst="$TMP_DIR/sys_uninstall.lst"
                    remove_brus_from_lst "$XKB_SYS_LST" "$tmp_slst"
                    run_privileged install -m 644 "$tmp_slst" "$XKB_SYS_LST"
                    ok "Entrada 'brus' removida de $XKB_SYS_LST"
                fi

                if [ -d /var/lib/xkb ] && ls /var/lib/xkb/*.xkm >/dev/null 2>&1; then
                    run_privileged rm -f /var/lib/xkb/*.xkm
                fi
            else
                warn "Sem permissão sudo para remover arquivos de $XKB_SYS_DIR."
            fi
        fi
    fi

    ok "Desinstalação do BrUS concluída!"
}

# ==============================================================================
# Ponto de entrada
# ==============================================================================
main() {
    parse_args "$@"
    detect_distro
    detect_session_type
    detect_de_wm

    if [ "$UNINSTALL" = true ]; then
        uninstall_brus
        exit 0
    fi

    print_environment_summary
    fetch_symbols_file
    install_user_xkb
    install_system_xkb
    check_legacy_xcompose
    activate_layout

    echo ""
    ok "BrUS instalado com sucesso! (layout XKB: 'brus')"
}

main "$@"
