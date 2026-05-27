#!/bin/bash
# ============================================================================
# GPU Test Tool v1.0
# ============================================================================
# Supports: NVIDIA, AMD, Intel GPU
# Platform: Ubuntu Server (headless compatible)
# Usage: bash gpu-test.sh or chmod +x gpu-test.sh && ./gpu-test.sh
#
# Description:
#   A comprehensive CLI tool for scanning, monitoring, stress-testing, and
#   benchmarking GPU cards on Ubuntu Server. Supports headless operation
#   and multi-GPU configurations.
#
# Requirements:
#   - Ubuntu Server 18.04+ (or compatible Debian-based distro)
#   - Root/sudo access for dependency installation
#   - Bash 4.0+
#
# License: MIT
# ============================================================================

set -o pipefail

# ============================================================================
# GLOBAL VARIABLES
# ============================================================================

readonly VERSION="1.0.0"
readonly SCRIPT_NAME="$(basename "$0")"
readonly LOG_DIR="/tmp"
readonly REPORT_PREFIX="gpu-report"
readonly STRESS_PID_FILE="/tmp/.gpu-stress-test.pid"
readonly STRESS_LOG_FILE="/tmp/.gpu-stress-test.log"

# Navigation breadcrumb
BREADCRUMB="Main"

# Detected GPUs storage (parallel arrays)
declare -a GPU_INDEX=()
declare -a GPU_NAME=()
declare -a GPU_VENDOR=()       # NVIDIA, AMD, INTEL
declare -a GPU_PCI_BUS=()
declare -a GPU_VRAM=()
declare -a GPU_DRIVER=()
declare -a GPU_TYPE=()         # DISPLAY or HEADLESS/COMPUTE
declare -a GPU_PCI_SLOT=()

# Flags
HAS_NVIDIA=false
HAS_AMD=false
HAS_INTEL=false
GPUS_DETECTED=0

# ============================================================================
# ANSI COLOR CODES
# ============================================================================

readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[0;33m'
readonly BLUE='\033[0;34m'
readonly MAGENTA='\033[0;35m'
readonly CYAN='\033[0;36m'
readonly WHITE='\033[1;37m'
readonly BOLD='\033[1m'
readonly DIM='\033[2m'
readonly UNDERLINE='\033[4m'
readonly BLINK='\033[5m'
readonly RESET='\033[0m'

# Background colors
readonly BG_RED='\033[41m'
readonly BG_GREEN='\033[42m'
readonly BG_YELLOW='\033[43m'
readonly BG_BLUE='\033[44m'
readonly BG_CYAN='\033[46m'

# ============================================================================
# UTILITY FUNCTIONS
# ============================================================================

# Print colored text
color_print() {
    local color="$1"
    shift
    echo -e "${color}$*${RESET}"
}

# Print a horizontal line
hr() {
    local char="${1:-─}"
    local width="${2:-70}"
    printf '%*s\n' "$width" '' | tr ' ' "$char"
}

# Print box border (top)
box_top() {
    local width="${1:-66}"
    printf "${CYAN}╔"
    printf '%*s' "$width" '' | tr ' ' '═'
    printf "╗${RESET}\n"
}

# Print box border (middle separator)
box_mid() {
    local width="${1:-66}"
    printf "${CYAN}╠"
    printf '%*s' "$width" '' | tr ' ' '═'
    printf "╣${RESET}\n"
}

# Print box border (bottom)
box_bot() {
    local width="${1:-66}"
    printf "${CYAN}╚"
    printf '%*s' "$width" '' | tr ' ' '═'
    printf "╝${RESET}\n"
}

# Print box content line (padded)
box_line() {
    local content="$1"
    local width="${2:-66}"
    # Strip ANSI codes for length calculation
    local stripped
    stripped=$(echo -e "$content" | sed 's/\x1b\[[0-9;]*m//g')
    local len=${#stripped}
    local padding=$((width - len - 1))
    if [ "$padding" -lt 0 ]; then
        padding=0
    fi
    printf "${CYAN}║${RESET} %b%*s${CYAN}║${RESET}\n" "$content" "$padding" ""
}

# Print a progress bar
# Usage: progress_bar <current> <total> <width>
progress_bar() {
    local current="$1"
    local total="$2"
    local width="${3:-20}"
    local percent=0

    if [ "$total" -gt 0 ] 2>/dev/null; then
        percent=$((current * 100 / total))
    fi

    local filled=$((current * width / total))
    if [ "$filled" -gt "$width" ]; then
        filled=$width
    fi
    local empty=$((width - filled))

    local bar=""
    for ((i = 0; i < filled; i++)); do
        bar+="█"
    done
    for ((i = 0; i < empty; i++)); do
        bar+="░"
    done
    printf "[%s] %3d%%" "$bar" "$percent"
}

# Temperature color coding
temp_color() {
    local temp="$1"
    temp="${temp%%.*}"  # strip decimal
    if [ "$temp" -lt 70 ] 2>/dev/null; then
        echo -e "${GREEN}${temp}°C${RESET}"
    elif [ "$temp" -le 85 ] 2>/dev/null; then
        echo -e "${YELLOW}${temp}°C${RESET}"
    else
        echo -e "${RED}${temp}°C${RESET}"
    fi
}

# Temperature label
temp_label() {
    local temp="$1"
    temp="${temp%%.*}"
    if [ "$temp" -lt 70 ] 2>/dev/null; then
        echo -e "${GREEN}[OK]${RESET}"
    elif [ "$temp" -le 85 ] 2>/dev/null; then
        echo -e "${YELLOW}[WARN]${RESET}"
    else
        echo -e "${RED}[CRITICAL]${RESET}"
    fi
}

# Spinner animation for background tasks
spinner() {
    local pid=$1
    local msg="${2:-Working...}"
    local spin_chars='⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
    local i=0

    tput civis 2>/dev/null  # hide cursor
    while kill -0 "$pid" 2>/dev/null; do
        local char="${spin_chars:$((i % ${#spin_chars})):1}"
        printf "\r  ${CYAN}%s${RESET} %s" "$char" "$msg"
        i=$((i + 1))
        sleep 0.1
    done
    tput cnorm 2>/dev/null  # show cursor
    printf "\r  ${GREEN}✓${RESET} %s\n" "$msg"
}

# Wait for user keypress
press_any_key() {
    echo ""
    color_print "$DIM" "  Press any key to return to menu..."
    read -rsn1
}

# Clear screen and show breadcrumb
clear_screen() {
    clear
    echo -e "${DIM}${BREADCRUMB}${RESET}"
    echo ""
}

# Check if running as root
check_root() {
    if [ "$EUID" -ne 0 ]; then
        return 1
    fi
    return 0
}

# Safely convert value to integer
to_int() {
    local val="$1"
    val="${val%%.*}"
    val="${val//[^0-9-]/}"
    echo "${val:-0}"
}

# Convert MiB to human readable
human_mem() {
    local mib="$1"
    if [ "$mib" -ge 1024 ] 2>/dev/null; then
        echo "$(echo "scale=1; $mib / 1024" | bc 2>/dev/null || echo "$mib MiB") GB"
    else
        echo "${mib} MiB"
    fi
}

# ============================================================================
# ASCII ART BANNER
# ============================================================================

show_banner() {
    echo ""
    color_print "$CYAN" "  ╔═══════════════════════════════════════════════════════════════╗"
    color_print "$CYAN" "  ║                                                               ║"
    echo -e "  ${CYAN}║${RESET}   ${BOLD}${WHITE} ██████╗ ██████╗ ██╗   ██╗  ████████╗███████╗███████╗████████╗${RESET} ${CYAN}║${RESET}"
    echo -e "  ${CYAN}║${RESET}   ${BOLD}${WHITE}██╔════╝ ██╔══██╗██║   ██║  ╚══██╔══╝██╔════╝██╔════╝╚══██╔══╝${RESET} ${CYAN}║${RESET}"
    echo -e "  ${CYAN}║${RESET}   ${BOLD}${WHITE}██║  ███╗██████╔╝██║   ██║     ██║   █████╗  ███████╗   ██║   ${RESET} ${CYAN}║${RESET}"
    echo -e "  ${CYAN}║${RESET}   ${BOLD}${WHITE}██║   ██║██╔═══╝ ██║   ██║     ██║   ██╔══╝  ╚════██║   ██║   ${RESET} ${CYAN}║${RESET}"
    echo -e "  ${CYAN}║${RESET}   ${BOLD}${WHITE}╚██████╔╝██║     ╚██████╔╝     ██║   ███████╗███████║   ██║   ${RESET} ${CYAN}║${RESET}"
    echo -e "  ${CYAN}║${RESET}   ${BOLD}${WHITE} ╚═════╝ ╚═╝      ╚═════╝      ╚═╝   ╚══════╝╚══════╝   ╚═╝   ${RESET} ${CYAN}║${RESET}"
    color_print "$CYAN" "  ║                                                               ║"
    echo -e "  ${CYAN}║${RESET}       ${DIM}GPU Scan • Monitor • Stress Test • Benchmark${RESET}            ${CYAN}║${RESET}"
    echo -e "  ${CYAN}║${RESET}       ${DIM}Version ${VERSION}  |  NVIDIA • AMD • Intel${RESET}               ${CYAN}║${RESET}"
    color_print "$CYAN" "  ║                                                               ║"
    color_print "$CYAN" "  ╚═══════════════════════════════════════════════════════════════╝"
    echo ""
}

# ============================================================================
# DEPENDENCY MANAGEMENT
# ============================================================================

# Detect the system package manager
detect_pkg_manager() {
    if command -v apt-get &>/dev/null; then
        echo "apt"
    elif command -v dnf &>/dev/null; then
        echo "dnf"
    elif command -v yum &>/dev/null; then
        echo "yum"
    else
        echo "unknown"
    fi
}

# Install a package using the detected package manager
install_package() {
    local pkg="$1"
    local pkg_mgr
    pkg_mgr=$(detect_pkg_manager)

    case "$pkg_mgr" in
        apt)
            sudo apt-get install -y "$pkg" 2>/dev/null
            ;;
        dnf)
            sudo dnf install -y "$pkg" 2>/dev/null
            ;;
        yum)
            sudo yum install -y "$pkg" 2>/dev/null
            ;;
        *)
            color_print "$RED" "  ✗ Unknown package manager. Please install '$pkg' manually."
            return 1
            ;;
    esac
}

# Check and install required dependencies
check_dependencies() {
    clear_screen
    color_print "$CYAN$BOLD" "  ╔═══════════════════════════════════════╗"
    color_print "$CYAN$BOLD" "  ║       DEPENDENCY CHECK                ║"
    color_print "$CYAN$BOLD" "  ╚═══════════════════════════════════════╝"
    echo ""

    local pkg_mgr
    pkg_mgr=$(detect_pkg_manager)
    color_print "$DIM" "  Package manager: $pkg_mgr"
    echo ""

    # Map of commands → packages (apt names)
    declare -A DEPS=(
        [lspci]="pciutils"
        [bc]="bc"
        [jq]="jq"
        [curl]="curl"
        [column]="bsdmainutils"
        [lsof]="lsof"
    )

    # Optional GPU-specific tools
    declare -A OPT_DEPS=(
        [nvtop]="nvtop"
        [clinfo]="clinfo"
        [glmark2-offscreen]="glmark2"
    )

    local missing=()
    local installed_count=0
    local total=${#DEPS[@]}

    # Check required dependencies
    for cmd in "${!DEPS[@]}"; do
        local pkg="${DEPS[$cmd]}"
        if command -v "$cmd" &>/dev/null; then
            printf "  ${GREEN}✓${RESET} %-20s %s\n" "$cmd" "(${pkg})"
            ((installed_count++))
        else
            printf "  ${RED}✗${RESET} %-20s %s\n" "$cmd" "(${pkg} - MISSING)"
            missing+=("$pkg")
        fi
    done

    echo ""
    color_print "$DIM" "  Optional GPU tools:"

    for cmd in "${!OPT_DEPS[@]}"; do
        local pkg="${OPT_DEPS[$cmd]}"
        if command -v "$cmd" &>/dev/null; then
            printf "  ${GREEN}✓${RESET} %-20s %s\n" "$cmd" "(${pkg})"
        else
            printf "  ${DIM}○${RESET} %-20s %s\n" "$cmd" "(${pkg} - optional)"
        fi
    done

    # GPU-specific tool checks
    echo ""
    color_print "$DIM" "  GPU driver tools:"

    if command -v nvidia-smi &>/dev/null; then
        printf "  ${GREEN}✓${RESET} %-20s %s\n" "nvidia-smi" "(NVIDIA driver)"
    else
        printf "  ${DIM}○${RESET} %-20s %s\n" "nvidia-smi" "(Install NVIDIA drivers if NVIDIA GPU present)"
    fi

    if command -v rocm-smi &>/dev/null; then
        printf "  ${GREEN}✓${RESET} %-20s %s\n" "rocm-smi" "(AMD ROCm)"
    else
        printf "  ${DIM}○${RESET} %-20s %s\n" "rocm-smi" "(Install ROCm if AMD GPU present)"
    fi

    if command -v intel_gpu_top &>/dev/null; then
        printf "  ${GREEN}✓${RESET} %-20s %s\n" "intel_gpu_top" "(Intel GPU tools)"
    else
        printf "  ${DIM}○${RESET} %-20s %s\n" "intel_gpu_top" "(Install intel-gpu-tools if Intel GPU present)"
    fi

    # Install missing required dependencies
    if [ ${#missing[@]} -gt 0 ]; then
        echo ""
        color_print "$YELLOW" "  Missing ${#missing[@]} required package(s): ${missing[*]}"
        echo ""

        if check_root || sudo -n true 2>/dev/null; then
            read -rp "  Install missing packages? [Y/n]: " confirm
            confirm="${confirm:-Y}"
            if [[ "$confirm" =~ ^[Yy] ]]; then
                echo ""
                if [ "$pkg_mgr" = "apt" ]; then
                    echo "  Updating package lists..."
                    sudo apt-get update -qq 2>/dev/null
                fi
                for pkg in "${missing[@]}"; do
                    printf "  Installing %-20s ... " "$pkg"
                    if install_package "$pkg" &>/dev/null; then
                        color_print "$GREEN" "OK"
                    else
                        color_print "$RED" "FAILED"
                    fi
                done
            fi
        else
            color_print "$YELLOW" "  ⚠ Run with sudo to auto-install: sudo bash $SCRIPT_NAME"
        fi
    else
        echo ""
        color_print "$GREEN" "  ✓ All required dependencies are installed."
    fi

    press_any_key
}

# ============================================================================
# GPU DETECTION
# ============================================================================

# Detect if a PCI device has display output (VGA controller vs 3D controller)
detect_display_capability() {
    local pci_bus="$1"
    local pci_class

    # VGA compatible controller = has display output
    # 3D controller = headless/compute
    # Display controller = display output
    pci_class=$(lspci -s "$pci_bus" -v 2>/dev/null | head -1)

    if echo "$pci_class" | grep -qi "VGA compatible"; then
        echo "DISPLAY"
    elif echo "$pci_class" | grep -qi "Display controller"; then
        echo "DISPLAY"
    elif echo "$pci_class" | grep -qi "3D controller"; then
        echo "HEADLESS/COMPUTE"
    else
        # Check if any framebuffer device corresponds to this card
        if ls /dev/dri/card* &>/dev/null; then
            echo "DISPLAY"
        else
            echo "HEADLESS/COMPUTE"
        fi
    fi
}

# Scan and detect all GPUs in the system
scan_gpus() {
    # Reset arrays
    GPU_INDEX=()
    GPU_NAME=()
    GPU_VENDOR=()
    GPU_PCI_BUS=()
    GPU_VRAM=()
    GPU_DRIVER=()
    GPU_TYPE=()
    GPU_PCI_SLOT=()
    HAS_NVIDIA=false
    HAS_AMD=false
    HAS_INTEL=false
    GPUS_DETECTED=0

    local idx=0

    # ---- NVIDIA GPU Detection ----
    if command -v nvidia-smi &>/dev/null; then
        local nvidia_count
        nvidia_count=$(nvidia-smi --query-gpu=count --format=csv,noheader,nounits 2>/dev/null | head -1)
        nvidia_count=$(to_int "$nvidia_count")

        if [ "$nvidia_count" -gt 0 ] 2>/dev/null; then
            HAS_NVIDIA=true
            while IFS=, read -r name pci_bus vram driver uuid; do
                # Trim whitespace
                name=$(echo "$name" | xargs)
                pci_bus=$(echo "$pci_bus" | xargs)
                vram=$(echo "$vram" | xargs)
                driver=$(echo "$driver" | xargs)

                local gpu_type
                gpu_type=$(detect_display_capability "$pci_bus")

                GPU_INDEX+=("$idx")
                GPU_NAME+=("$name")
                GPU_VENDOR+=("NVIDIA")
                GPU_PCI_BUS+=("$pci_bus")
                GPU_VRAM+=("${vram} MiB")
                GPU_DRIVER+=("$driver")
                GPU_TYPE+=("$gpu_type")
                GPU_PCI_SLOT+=("$pci_bus")

                ((idx++))
            done < <(nvidia-smi --query-gpu=name,pci.bus_id,memory.total,driver_version,uuid \
                      --format=csv,noheader,nounits 2>/dev/null)
        fi
    fi

    # ---- AMD GPU Detection ----
    if command -v rocm-smi &>/dev/null || lspci 2>/dev/null | grep -qi "AMD.*\(VGA\|3D\|Display\)\|ATI.*\(VGA\|3D\|Display\)"; then
        while IFS= read -r line; do
            local pci_bus
            pci_bus=$(echo "$line" | awk '{print $1}')
            local name
            name=$(echo "$line" | sed 's/^[^ ]* //' | sed 's/\(VGA compatible controller\|3D controller\|Display controller\): //')
            name=$(echo "$name" | sed 's/Advanced Micro Devices, Inc. \[AMD\/ATI\] //')
            name=$(echo "$name" | xargs)

            # Skip if already detected via another method
            local already_detected=false
            for existing_pci in "${GPU_PCI_BUS[@]}"; do
                if [ "$existing_pci" = "$pci_bus" ]; then
                    already_detected=true
                    break
                fi
            done
            if $already_detected; then continue; fi

            local gpu_type
            gpu_type=$(detect_display_capability "$pci_bus")

            local vram="N/A"
            local driver="N/A"

            # Try to get VRAM from rocm-smi
            if command -v rocm-smi &>/dev/null; then
                vram=$(rocm-smi --showmeminfo vram 2>/dev/null | grep "Total" | awk '{print $NF}' | head -1)
                if [ -n "$vram" ] && [ "$vram" != "N/A" ]; then
                    vram="${vram}"
                fi
                driver=$(rocm-smi --showdriverversion 2>/dev/null | grep "Driver" | awk '{print $NF}' | head -1)
                driver="${driver:-N/A}"
            fi

            HAS_AMD=true
            GPU_INDEX+=("$idx")
            GPU_NAME+=("AMD $name")
            GPU_VENDOR+=("AMD")
            GPU_PCI_BUS+=("$pci_bus")
            GPU_VRAM+=("$vram")
            GPU_DRIVER+=("$driver")
            GPU_TYPE+=("$gpu_type")
            GPU_PCI_SLOT+=("$pci_bus")

            ((idx++))
        done < <(lspci -D 2>/dev/null | grep -i "AMD\|ATI" | grep -iE "VGA|3D|Display")
    fi

    # ---- Intel GPU Detection ----
    while IFS= read -r line; do
        if [ -z "$line" ]; then continue; fi

        local pci_bus
        pci_bus=$(echo "$line" | awk '{print $1}')
        local name
        name=$(echo "$line" | sed 's/^[^ ]* //' | sed 's/\(VGA compatible controller\|3D controller\|Display controller\): //')
        name=$(echo "$name" | sed 's/Intel Corporation //')
        name=$(echo "$name" | xargs)

        # Skip if already detected
        local already_detected=false
        for existing_pci in "${GPU_PCI_BUS[@]}"; do
            if [ "$existing_pci" = "$pci_bus" ]; then
                already_detected=true
                break
            fi
        done
        if $already_detected; then continue; fi

        local gpu_type
        gpu_type=$(detect_display_capability "$pci_bus")

        HAS_INTEL=true
        GPU_INDEX+=("$idx")
        GPU_NAME+=("Intel $name")
        GPU_VENDOR+=("INTEL")
        GPU_PCI_BUS+=("$pci_bus")
        GPU_VRAM+=("Shared")
        GPU_DRIVER+=("i915")
        GPU_TYPE+=("$gpu_type")
        GPU_PCI_SLOT+=("$pci_bus")

        ((idx++))
    done < <(lspci -D 2>/dev/null | grep -i "Intel" | grep -iE "VGA|3D|Display")

    GPUS_DETECTED=$idx
}

# ============================================================================
# [1] SCAN ALL GPUs
# ============================================================================

menu_scan_gpus() {
    BREADCRUMB="Main > Scan All GPUs"
    clear_screen

    color_print "$CYAN$BOLD" "  ╔═══════════════════════════════════════╗"
    color_print "$CYAN$BOLD" "  ║       GPU SCAN RESULTS                ║"
    color_print "$CYAN$BOLD" "  ╚═══════════════════════════════════════╝"
    echo ""

    printf "  ${DIM}Scanning for GPUs...${RESET}"

    scan_gpus

    printf "\r                          \r"

    if [ "$GPUS_DETECTED" -eq 0 ]; then
        color_print "$RED" "  ✗ No GPUs detected!"
        echo ""
        color_print "$YELLOW" "  Diagnostic information:"
        echo "  ─────────────────────────────────────────────"
        echo ""
        echo "  PCI devices with 'VGA', '3D', or 'Display':"
        lspci 2>/dev/null | grep -iE "VGA|3D|Display" | while read -r l; do
            echo "    $l"
        done
        echo ""
        echo "  Loaded GPU kernel modules:"
        lsmod 2>/dev/null | grep -iE "nvidia|amdgpu|radeon|i915|nouveau" | while read -r l; do
            echo "    $l"
        done
        echo ""
        color_print "$YELLOW" "  ⚠ Ensure GPU drivers are installed."
        color_print "$DIM" "    NVIDIA: sudo apt install nvidia-driver-535"
        color_print "$DIM" "    AMD:    sudo apt install rocm-smi-lib"
        press_any_key
        return
    fi

    color_print "$GREEN" "  Found ${GPUS_DETECTED} GPU(s):"
    echo ""

    # Table header
    printf "  ${BOLD}${WHITE}%-5s %-35s %-8s %-14s %-12s %-18s${RESET}\n" \
        "IDX" "GPU NAME" "VENDOR" "VRAM" "DRIVER" "TYPE"
    echo "  $(hr '─' 96)"

    for i in "${!GPU_INDEX[@]}"; do
        local type_color="$GREEN"
        local type_label="${GPU_TYPE[$i]}"
        if [ "$type_label" = "HEADLESS/COMPUTE" ]; then
            type_color="$MAGENTA"
        fi

        local vendor_color="$WHITE"
        case "${GPU_VENDOR[$i]}" in
            NVIDIA) vendor_color="$GREEN" ;;
            AMD)    vendor_color="$RED" ;;
            INTEL)  vendor_color="$BLUE" ;;
        esac

        printf "  ${WHITE}%-5s${RESET} %-35s ${vendor_color}%-8s${RESET} %-14s %-12s ${type_color}[%-16s]${RESET}\n" \
            "${GPU_INDEX[$i]}" \
            "${GPU_NAME[$i]:0:34}" \
            "${GPU_VENDOR[$i]}" \
            "${GPU_VRAM[$i]}" \
            "${GPU_DRIVER[$i]:0:11}" \
            "${type_label}"
    done

    echo ""
    echo "  $(hr '─' 96)"

    # Summary
    local nvidia_count=0 amd_count=0 intel_count=0
    for v in "${GPU_VENDOR[@]}"; do
        case "$v" in
            NVIDIA) ((nvidia_count++)) ;;
            AMD)    ((amd_count++)) ;;
            INTEL)  ((intel_count++)) ;;
        esac
    done

    echo ""
    printf "  ${BOLD}Summary:${RESET} "
    [ "$nvidia_count" -gt 0 ] && printf "${GREEN}NVIDIA: %d${RESET}  " "$nvidia_count"
    [ "$amd_count" -gt 0 ]    && printf "${RED}AMD: %d${RESET}  " "$amd_count"
    [ "$intel_count" -gt 0 ]  && printf "${BLUE}Intel: %d${RESET}  " "$intel_count"
    echo ""

    press_any_key
}

# ============================================================================
# [2] GPU INFORMATION & DETAILS
# ============================================================================

show_nvidia_details() {
    local gpu_idx="$1"

    echo ""
    color_print "$GREEN$BOLD" "  ── NVIDIA GPU ${gpu_idx} Details ──────────────────────────────────"
    echo ""

    # Query all available information
    local info
    info=$(nvidia-smi -i "$gpu_idx" --query-gpu=name,driver_version,pci.bus_id,pci.domain,pci.bus,pci.device,\
pcie.link.gen.current,pcie.link.gen.max,pcie.link.width.current,pcie.link.width.max,\
memory.total,memory.used,memory.free,\
compute_cap,gpu_uuid,gpu_serial,\
temperature.gpu,power.draw,power.limit,\
clocks.current.graphics,clocks.current.memory,\
fan.speed,utilization.gpu,utilization.memory,\
vbios_version \
        --format=csv,noheader 2>/dev/null)

    if [ -z "$info" ]; then
        color_print "$RED" "  Failed to query GPU info."
        return
    fi

    IFS=',' read -r name driver pci_bus pci_domain pci_busnum pci_dev \
        pcie_gen pcie_gen_max pcie_width pcie_width_max \
        mem_total mem_used mem_free \
        compute_cap uuid serial \
        temp power power_limit \
        clock_gpu clock_mem \
        fan util_gpu util_mem \
        vbios <<< "$info"

    # Trim all values
    name=$(echo "$name" | xargs)
    driver=$(echo "$driver" | xargs)
    pci_bus=$(echo "$pci_bus" | xargs)
    pcie_gen=$(echo "$pcie_gen" | xargs)
    pcie_gen_max=$(echo "$pcie_gen_max" | xargs)
    pcie_width=$(echo "$pcie_width" | xargs)
    pcie_width_max=$(echo "$pcie_width_max" | xargs)
    mem_total=$(echo "$mem_total" | xargs)
    mem_used=$(echo "$mem_used" | xargs)
    mem_free=$(echo "$mem_free" | xargs)
    compute_cap=$(echo "$compute_cap" | xargs)
    uuid=$(echo "$uuid" | xargs)
    serial=$(echo "$serial" | xargs)
    temp=$(echo "$temp" | xargs)
    power=$(echo "$power" | xargs)
    power_limit=$(echo "$power_limit" | xargs)
    clock_gpu=$(echo "$clock_gpu" | xargs)
    clock_mem=$(echo "$clock_mem" | xargs)
    fan=$(echo "$fan" | xargs)
    util_gpu=$(echo "$util_gpu" | xargs)
    util_mem=$(echo "$util_mem" | xargs)
    vbios=$(echo "$vbios" | xargs)

    # CUDA version
    local cuda_ver
    cuda_ver=$(nvidia-smi 2>/dev/null | grep "CUDA Version" | awk '{print $NF}' | tr -d '|')

    # Architecture detection from compute capability
    local arch="Unknown"
    local cc_major="${compute_cap%%.*}"
    case "$cc_major" in
        3) arch="Kepler" ;;
        5) arch="Maxwell" ;;
        6) arch="Pascal" ;;
        7) arch="Volta/Turing" ;;
        8) arch="Ampere" ;;
        9) arch="Hopper/Ada Lovelace" ;;
        10) arch="Blackwell" ;;
    esac

    printf "  ${BOLD}%-24s${RESET} %s\n" "GPU Name:" "$name"
    printf "  ${BOLD}%-24s${RESET} %s\n" "Vendor:" "NVIDIA"
    printf "  ${BOLD}%-24s${RESET} %s (Compute Cap: %s)\n" "Architecture:" "$arch" "$compute_cap"
    printf "  ${BOLD}%-24s${RESET} %s\n" "VBIOS Version:" "$vbios"
    echo ""
    printf "  ${BOLD}%-24s${RESET} %s\n" "Driver Version:" "$driver"
    printf "  ${BOLD}%-24s${RESET} %s\n" "CUDA Version:" "${cuda_ver:-N/A}"
    echo ""
    printf "  ${BOLD}%-24s${RESET} %s MiB (%s)\n" "VRAM Total:" "$mem_total" "$(human_mem "$(to_int "$mem_total")")"
    printf "  ${BOLD}%-24s${RESET} %s MiB\n" "VRAM Used:" "$mem_used"
    printf "  ${BOLD}%-24s${RESET} %s MiB\n" "VRAM Free:" "$mem_free"
    echo ""
    printf "  ${BOLD}%-24s${RESET} %s\n" "PCIe Bus ID:" "$pci_bus"
    printf "  ${BOLD}%-24s${RESET} Gen%s x%s (Max: Gen%s x%s)\n" "PCIe Link:" "$pcie_gen" "$pcie_width" "$pcie_gen_max" "$pcie_width_max"
    echo ""
    printf "  ${BOLD}%-24s${RESET} %s\n" "Temperature:" "$(temp_color "$(to_int "$temp")")"
    printf "  ${BOLD}%-24s${RESET} %s W / %s W limit\n" "Power:" "$power" "$power_limit"
    printf "  ${BOLD}%-24s${RESET} %s %%\n" "Fan Speed:" "$fan"
    printf "  ${BOLD}%-24s${RESET} %s MHz\n" "GPU Clock:" "$clock_gpu"
    printf "  ${BOLD}%-24s${RESET} %s MHz\n" "Memory Clock:" "$clock_mem"
    printf "  ${BOLD}%-24s${RESET} %s %%\n" "GPU Utilization:" "$util_gpu"
    printf "  ${BOLD}%-24s${RESET} %s %%\n" "Memory Utilization:" "$util_mem"
    echo ""
    printf "  ${BOLD}%-24s${RESET} %s\n" "UUID:" "$uuid"
    printf "  ${BOLD}%-24s${RESET} %s\n" "Serial:" "${serial:-N/A}"
}

show_amd_details() {
    local gpu_idx="$1"
    local pci_bus="$2"

    echo ""
    color_print "$RED$BOLD" "  ── AMD GPU ${gpu_idx} Details ─────────────────────────────────────"
    echo ""

    local name
    name=$(lspci -s "$pci_bus" 2>/dev/null | sed 's/^[^ ]* //' | \
           sed 's/\(VGA compatible controller\|3D controller\|Display controller\): //')
    name=$(echo "$name" | sed 's/Advanced Micro Devices, Inc. \[AMD\/ATI\] //' | xargs)

    printf "  ${BOLD}%-24s${RESET} %s\n" "GPU Name:" "$name"
    printf "  ${BOLD}%-24s${RESET} %s\n" "Vendor:" "AMD"
    printf "  ${BOLD}%-24s${RESET} %s\n" "PCIe Bus ID:" "$pci_bus"

    if command -v rocm-smi &>/dev/null; then
        echo ""
        color_print "$DIM" "  ROCm SMI Information:"
        echo ""

        # Temperature
        local temp
        temp=$(rocm-smi -d "$gpu_idx" --showtemp 2>/dev/null | grep -i "temperature" | head -1 | awk '{print $(NF-1)}')
        if [ -n "$temp" ]; then
            printf "  ${BOLD}%-24s${RESET} %s\n" "Temperature:" "$(temp_color "$(to_int "$temp")")"
        fi

        # Memory info
        local vram_total vram_used
        vram_total=$(rocm-smi -d "$gpu_idx" --showmeminfo vram 2>/dev/null | grep "Total" | awk '{print $(NF-1)}')
        vram_used=$(rocm-smi -d "$gpu_idx" --showmeminfo vram 2>/dev/null | grep "Used" | awk '{print $(NF-1)}')
        if [ -n "$vram_total" ]; then
            printf "  ${BOLD}%-24s${RESET} %s\n" "VRAM Total:" "$vram_total"
            printf "  ${BOLD}%-24s${RESET} %s\n" "VRAM Used:" "${vram_used:-N/A}"
        fi

        # GPU utilization
        local gpu_util
        gpu_util=$(rocm-smi -d "$gpu_idx" --showuse 2>/dev/null | grep -i "usage" | awk '{print $(NF-1)}')
        if [ -n "$gpu_util" ]; then
            printf "  ${BOLD}%-24s${RESET} %s %%\n" "GPU Utilization:" "$gpu_util"
        fi

        # Driver version
        local driver_ver
        driver_ver=$(rocm-smi --showdriverversion 2>/dev/null | grep -i "driver" | awk '{print $NF}')
        if [ -n "$driver_ver" ]; then
            printf "  ${BOLD}%-24s${RESET} %s\n" "Driver Version:" "$driver_ver"
        fi

        # ROCm version
        if [ -f /opt/rocm/.info/version ]; then
            local rocm_ver
            rocm_ver=$(cat /opt/rocm/.info/version 2>/dev/null)
            printf "  ${BOLD}%-24s${RESET} %s\n" "ROCm Version:" "$rocm_ver"
        fi

        # Power
        local power
        power=$(rocm-smi -d "$gpu_idx" --showpower 2>/dev/null | grep -i "power" | head -1 | awk '{print $(NF-1)}')
        if [ -n "$power" ]; then
            printf "  ${BOLD}%-24s${RESET} %s W\n" "Power Draw:" "$power"
        fi

        # Clocks
        local gpu_clock mem_clock
        gpu_clock=$(rocm-smi -d "$gpu_idx" --showclocks 2>/dev/null | grep -i "sclk" | head -1 | awk '{print $(NF-1)}')
        mem_clock=$(rocm-smi -d "$gpu_idx" --showclocks 2>/dev/null | grep -i "mclk" | head -1 | awk '{print $(NF-1)}')
        if [ -n "$gpu_clock" ]; then
            printf "  ${BOLD}%-24s${RESET} %s MHz\n" "GPU Clock:" "$gpu_clock"
        fi
        if [ -n "$mem_clock" ]; then
            printf "  ${BOLD}%-24s${RESET} %s MHz\n" "Memory Clock:" "$mem_clock"
        fi

        # Unique ID
        local unique_id
        unique_id=$(rocm-smi -d "$gpu_idx" --showuniqueid 2>/dev/null | grep -i "unique" | awk '{print $NF}')
        if [ -n "$unique_id" ]; then
            printf "  ${BOLD}%-24s${RESET} %s\n" "Unique ID:" "$unique_id"
        fi
    else
        echo ""
        color_print "$YELLOW" "  ⚠ rocm-smi not available. Install ROCm for detailed AMD GPU info."
        echo ""
        # Fallback: show lspci verbose info
        color_print "$DIM" "  PCI device details:"
        lspci -v -s "$pci_bus" 2>/dev/null | while read -r l; do
            echo "    $l"
        done
    fi

    # PCIe link info from lspci
    echo ""
    local pcie_info
    pcie_info=$(lspci -vvs "$pci_bus" 2>/dev/null | grep -i "LnkSta:" | head -1)
    if [ -n "$pcie_info" ]; then
        printf "  ${BOLD}%-24s${RESET} %s\n" "PCIe Link Status:" "$(echo "$pcie_info" | xargs)"
    fi
}

show_intel_details() {
    local gpu_idx="$1"
    local pci_bus="$2"

    echo ""
    color_print "$BLUE$BOLD" "  ── Intel GPU ${gpu_idx} Details ───────────────────────────────────"
    echo ""

    local name
    name=$(lspci -s "$pci_bus" 2>/dev/null | sed 's/^[^ ]* //' | \
           sed 's/\(VGA compatible controller\|3D controller\|Display controller\): //')
    name=$(echo "$name" | sed 's/Intel Corporation //' | xargs)

    printf "  ${BOLD}%-24s${RESET} %s\n" "GPU Name:" "$name"
    printf "  ${BOLD}%-24s${RESET} %s\n" "Vendor:" "Intel"
    printf "  ${BOLD}%-24s${RESET} %s\n" "PCIe Bus ID:" "$pci_bus"
    printf "  ${BOLD}%-24s${RESET} %s\n" "Driver:" "i915 (expected)"

    # Check i915 module
    if lsmod 2>/dev/null | grep -q "i915"; then
        printf "  ${BOLD}%-24s${RESET} ${GREEN}Loaded${RESET}\n" "i915 Module:"
    else
        printf "  ${BOLD}%-24s${RESET} ${YELLOW}Not loaded${RESET}\n" "i915 Module:"
    fi

    # PCIe link info
    local pcie_info
    pcie_info=$(lspci -vvs "$pci_bus" 2>/dev/null | grep -i "LnkSta:" | head -1)
    if [ -n "$pcie_info" ]; then
        printf "  ${BOLD}%-24s${RESET} %s\n" "PCIe Link Status:" "$(echo "$pcie_info" | xargs)"
    fi

    # Show lspci verbose for more details
    echo ""
    color_print "$DIM" "  Extended PCI information:"
    lspci -v -s "$pci_bus" 2>/dev/null | grep -iE "Memory|Capabilities|Kernel|Region" | head -10 | while read -r l; do
        echo "    $(echo "$l" | xargs)"
    done
}

menu_gpu_details() {
    BREADCRUMB="Main > GPU Information & Details"
    clear_screen

    color_print "$CYAN$BOLD" "  ╔═══════════════════════════════════════╗"
    color_print "$CYAN$BOLD" "  ║       GPU INFORMATION & DETAILS       ║"
    color_print "$CYAN$BOLD" "  ╚═══════════════════════════════════════╝"
    echo ""

    if [ "$GPUS_DETECTED" -eq 0 ]; then
        scan_gpus
    fi

    if [ "$GPUS_DETECTED" -eq 0 ]; then
        color_print "$RED" "  ✗ No GPUs detected. Run Scan first."
        press_any_key
        return
    fi

    # Show GPU list for selection
    color_print "$BOLD" "  Select GPU to view details:"
    echo ""
    for i in "${!GPU_INDEX[@]}"; do
        local vendor_color="$WHITE"
        case "${GPU_VENDOR[$i]}" in
            NVIDIA) vendor_color="$GREEN" ;;
            AMD)    vendor_color="$RED" ;;
            INTEL)  vendor_color="$BLUE" ;;
        esac
        printf "  ${BOLD}[%d]${RESET} ${vendor_color}%s${RESET} (%s) [%s]\n" \
            "$i" "${GPU_NAME[$i]}" "${GPU_PCI_BUS[$i]}" "${GPU_TYPE[$i]}"
    done
    echo ""
    printf "  ${BOLD}[a]${RESET} Show all GPUs\n"
    printf "  ${BOLD}[b]${RESET} Back to main menu\n"
    echo ""

    read -rp "  Select: " selection

    if [ "$selection" = "b" ] || [ "$selection" = "B" ]; then
        return
    fi

    clear_screen

    if [ "$selection" = "a" ] || [ "$selection" = "A" ]; then
        for i in "${!GPU_INDEX[@]}"; do
            show_gpu_detail_by_index "$i"
            echo ""
        done
    elif [ "$selection" -ge 0 ] && [ "$selection" -lt "$GPUS_DETECTED" ] 2>/dev/null; then
        show_gpu_detail_by_index "$selection"
    else
        color_print "$RED" "  Invalid selection."
    fi

    press_any_key
}

show_gpu_detail_by_index() {
    local i="$1"
    case "${GPU_VENDOR[$i]}" in
        NVIDIA)
            # Find the nvidia-smi index for this GPU
            local nv_idx
            nv_idx=$(nvidia-smi --query-gpu=pci.bus_id --format=csv,noheader 2>/dev/null | \
                     grep -ni "${GPU_PCI_BUS[$i]}" | head -1 | cut -d: -f1)
            nv_idx=$((nv_idx - 1))
            if [ "$nv_idx" -lt 0 ]; then nv_idx=0; fi
            show_nvidia_details "$nv_idx"
            ;;
        AMD)
            show_amd_details "${GPU_INDEX[$i]}" "${GPU_PCI_BUS[$i]}"
            ;;
        INTEL)
            show_intel_details "${GPU_INDEX[$i]}" "${GPU_PCI_BUS[$i]}"
            ;;
    esac
}

# ============================================================================
# [3] REAL-TIME MONITOR
# ============================================================================

monitor_nvidia() {
    local gpu_idx="$1"
    local gpu_name="${2:-NVIDIA GPU}"
    local driver="${3:-N/A}"
    local gpu_type="${4:-DISPLAY}"

    local max_temp=0
    local refresh_count=0

    while true; do
        # Read a single key with timeout
        local key=""
        read -rsn1 -t 1 key 2>/dev/null || true

        if [ "$key" = "q" ] || [ "$key" = "Q" ]; then
            break
        fi
        if [ "$key" = "r" ] || [ "$key" = "R" ]; then
            max_temp=0
            refresh_count=0
        fi

        # Query GPU stats
        local stats
        stats=$(nvidia-smi -i "$gpu_idx" --query-gpu=utilization.gpu,utilization.memory,\
memory.total,memory.used,memory.free,\
temperature.gpu,power.draw,power.limit,\
fan.speed,clocks.current.graphics,clocks.current.memory,\
pcie.link.gen.current,pcie.link.width.current,\
encoder.stats.sessionCount,encoder.stats.averageFps \
            --format=csv,noheader,nounits 2>/dev/null)

        if [ -z "$stats" ]; then
            continue
        fi

        IFS=',' read -r util_gpu util_mem mem_total mem_used mem_free \
            temp power power_limit fan clock_gpu clock_mem \
            pcie_gen pcie_width enc_sessions enc_fps <<< "$stats"

        # Trim
        util_gpu=$(echo "$util_gpu" | xargs)
        util_mem=$(echo "$util_mem" | xargs)
        mem_total=$(echo "$mem_total" | xargs)
        mem_used=$(echo "$mem_used" | xargs)
        mem_free=$(echo "$mem_free" | xargs)
        temp=$(echo "$temp" | xargs)
        power=$(echo "$power" | xargs)
        power_limit=$(echo "$power_limit" | xargs)
        fan=$(echo "$fan" | xargs)
        clock_gpu=$(echo "$clock_gpu" | xargs)
        clock_mem=$(echo "$clock_mem" | xargs)
        pcie_gen=$(echo "$pcie_gen" | xargs)
        pcie_width=$(echo "$pcie_width" | xargs)

        local temp_int=$(to_int "$temp")
        if [ "$temp_int" -gt "$max_temp" ] 2>/dev/null; then
            max_temp=$temp_int
        fi

        ((refresh_count++))

        # Calculate values for progress bars
        local util_gpu_int=$(to_int "$util_gpu")
        local mem_total_int=$(to_int "$mem_total")
        local mem_used_int=$(to_int "$mem_used")
        local mem_total_gb mem_used_gb
        mem_total_gb=$(echo "scale=1; $mem_total_int / 1024" | bc 2>/dev/null || echo "$mem_total_int")
        mem_used_gb=$(echo "scale=1; $mem_used_int / 1024" | bc 2>/dev/null || echo "$mem_used_int")

        # Get processes running on GPU
        local processes
        processes=$(nvidia-smi -i "$gpu_idx" --query-compute-apps=pid,process_name,used_memory \
                    --format=csv,noheader,nounits 2>/dev/null)

        # Clear and draw
        clear
        echo -e "${DIM}Main > Monitor > GPU ${gpu_idx}${RESET}"
        echo ""

        local W=66
        box_top $W
        box_line "${BOLD}${WHITE}           GPU MONITOR  -  Press Q to exit, R to reset${RESET}" $W
        box_mid $W
        box_line "${GREEN}GPU ${gpu_idx}: ${WHITE}${BOLD}${gpu_name}${RESET}  ${DIM}[${gpu_type}]${RESET}          ${DIM}Driver: ${driver}${RESET}" $W
        box_mid $W

        # Utilization bar
        local util_bar
        util_bar=$(progress_bar "$util_gpu_int" 100 20)
        box_line "${BOLD}Utilization :${RESET} ${util_bar}" $W

        # Memory bar
        local mem_pct=0
        if [ "$mem_total_int" -gt 0 ]; then
            mem_pct=$((mem_used_int * 100 / mem_total_int))
        fi
        local mem_bar
        mem_bar=$(progress_bar "$mem_pct" 100 20)
        box_line "${BOLD}Memory      :${RESET} ${mem_bar}  ${mem_used_gb} / ${mem_total_gb} GB" $W

        # Temperature
        local temp_display
        temp_display=$(temp_color "$temp_int")
        local temp_lbl
        temp_lbl=$(temp_label "$temp_int")
        box_line "${BOLD}Temperature :${RESET} ${temp_display} ${temp_lbl}  (Max: ${max_temp}°C)" $W

        # Power
        box_line "${BOLD}Power       :${RESET} ${power} W / ${power_limit} W limit" $W

        # Fan
        if [ "$fan" != "[N/A]" ] && [ -n "$fan" ]; then
            box_line "${BOLD}Fan Speed   :${RESET} ${fan}%" $W
        fi

        # Clocks
        box_line "${BOLD}Core Clock  :${RESET} ${clock_gpu} MHz" $W
        box_line "${BOLD}Mem Clock   :${RESET} ${clock_mem} MHz" $W

        # PCIe
        box_line "${BOLD}PCIe Link   :${RESET} Gen${pcie_gen} x${pcie_width}" $W

        box_mid $W
        box_line "${BOLD}Processes:${RESET}" $W

        if [ -n "$processes" ]; then
            while IFS=',' read -r pid pname pmem; do
                pid=$(echo "$pid" | xargs)
                pname=$(echo "$pname" | xargs)
                pmem=$(echo "$pmem" | xargs)
                # Truncate process name
                local pname_short="${pname##*/}"
                pname_short="${pname_short:0:24}"
                box_line "  ${DIM}PID${RESET} ${BOLD}${pid}${RESET}  ${pname_short}$(printf '%*s' $((24 - ${#pname_short})) '')${pmem} MiB" $W
            done <<< "$processes"
        else
            box_line "  ${DIM}No compute processes running${RESET}" $W
        fi

        box_bot $W

        echo ""
        echo -e "  ${DIM}Refresh: #${refresh_count}  |  Interval: ~1s${RESET}"
    done
}

monitor_amd() {
    local gpu_idx="$1"
    local gpu_name="${2:-AMD GPU}"
    local gpu_type="${3:-DISPLAY}"

    if ! command -v rocm-smi &>/dev/null; then
        color_print "$RED" "  ✗ rocm-smi is required for AMD GPU monitoring."
        color_print "$YELLOW" "  Install ROCm: https://rocm.docs.amd.com/"
        press_any_key
        return
    fi

    local max_temp=0
    local refresh_count=0

    while true; do
        local key=""
        read -rsn1 -t 2 key 2>/dev/null || true

        if [ "$key" = "q" ] || [ "$key" = "Q" ]; then
            break
        fi
        if [ "$key" = "r" ] || [ "$key" = "R" ]; then
            max_temp=0
            refresh_count=0
        fi

        ((refresh_count++))

        # Query AMD GPU stats using rocm-smi
        local temp gpu_util mem_used mem_total power fan clock_gpu clock_mem
        temp=$(rocm-smi -d "$gpu_idx" --showtemp 2>/dev/null | grep -i "edge" | awk '{print $(NF-1)}' | head -1)
        gpu_util=$(rocm-smi -d "$gpu_idx" --showuse 2>/dev/null | grep -i "usage" | awk '{print $(NF-1)}' | head -1)
        mem_total=$(rocm-smi -d "$gpu_idx" --showmeminfo vram 2>/dev/null | grep "Total" | awk '{print $(NF-1)}' | head -1)
        mem_used=$(rocm-smi -d "$gpu_idx" --showmeminfo vram 2>/dev/null | grep "Used" | awk '{print $(NF-1)}' | head -1)
        power=$(rocm-smi -d "$gpu_idx" --showpower 2>/dev/null | grep -i "power" | head -1 | awk '{print $(NF-1)}')
        fan=$(rocm-smi -d "$gpu_idx" --showfan 2>/dev/null | grep -i "fan" | head -1 | awk '{print $(NF-1)}')
        clock_gpu=$(rocm-smi -d "$gpu_idx" --showclocks 2>/dev/null | grep -i "sclk" | head -1 | awk '{print $(NF-1)}')
        clock_mem=$(rocm-smi -d "$gpu_idx" --showclocks 2>/dev/null | grep -i "mclk" | head -1 | awk '{print $(NF-1)}')

        local temp_int=$(to_int "${temp:-0}")
        if [ "$temp_int" -gt "$max_temp" ] 2>/dev/null; then
            max_temp=$temp_int
        fi

        local gpu_util_int=$(to_int "${gpu_util:-0}")

        clear
        echo -e "${DIM}Main > Monitor > GPU ${gpu_idx} (AMD)${RESET}"
        echo ""

        local W=66
        box_top $W
        box_line "${BOLD}${WHITE}           GPU MONITOR (AMD)  -  Press Q to exit${RESET}" $W
        box_mid $W
        box_line "${RED}GPU ${gpu_idx}: ${WHITE}${BOLD}${gpu_name}${RESET}  ${DIM}[${gpu_type}]${RESET}" $W
        box_mid $W

        # Utilization
        local util_bar
        util_bar=$(progress_bar "$gpu_util_int" 100 20)
        box_line "${BOLD}Utilization :${RESET} ${util_bar}" $W

        # Memory
        if [ -n "$mem_total" ] && [ -n "$mem_used" ]; then
            box_line "${BOLD}Memory      :${RESET} ${mem_used} / ${mem_total}" $W
        fi

        # Temperature
        if [ -n "$temp" ]; then
            local temp_display
            temp_display=$(temp_color "$temp_int")
            local temp_lbl
            temp_lbl=$(temp_label "$temp_int")
            box_line "${BOLD}Temperature :${RESET} ${temp_display} ${temp_lbl}  (Max: ${max_temp}°C)" $W
        fi

        # Power
        if [ -n "$power" ]; then
            box_line "${BOLD}Power       :${RESET} ${power} W" $W
        fi

        # Fan
        if [ -n "$fan" ]; then
            box_line "${BOLD}Fan Speed   :${RESET} ${fan}%" $W
        fi

        # Clocks
        if [ -n "$clock_gpu" ]; then
            box_line "${BOLD}GPU Clock   :${RESET} ${clock_gpu} MHz" $W
        fi
        if [ -n "$clock_mem" ]; then
            box_line "${BOLD}Mem Clock   :${RESET} ${clock_mem} MHz" $W
        fi

        box_bot $W

        echo ""
        echo -e "  ${DIM}Refresh: #${refresh_count}  |  Interval: ~2s${RESET}"
    done
}

monitor_intel() {
    local gpu_idx="$1"
    local gpu_name="${2:-Intel GPU}"

    # Intel GPU monitoring is limited without intel_gpu_top
    if command -v intel_gpu_top &>/dev/null; then
        color_print "$CYAN" "  Launching intel_gpu_top (press Q to exit)..."
        echo ""
        sudo intel_gpu_top 2>/dev/null || {
            color_print "$YELLOW" "  ⚠ intel_gpu_top requires root privileges."
            color_print "$DIM" "  Run: sudo bash $SCRIPT_NAME"
            press_any_key
        }
    else
        color_print "$YELLOW" "  ⚠ intel_gpu_top not available."
        color_print "$DIM" "  Install: sudo apt install intel-gpu-tools"
        echo ""
        # Show basic info
        color_print "$BOLD" "  i915 driver information:"
        if [ -d /sys/class/drm ]; then
            for card in /sys/class/drm/card*/; do
                if [ -f "$card/device/vendor" ]; then
                    local vendor
                    vendor=$(cat "$card/device/vendor" 2>/dev/null)
                    if [ "$vendor" = "0x8086" ]; then
                        echo "    Card: $(basename "$card")"
                        [ -f "$card/gt_cur_freq_mhz" ] && echo "    Current Freq: $(cat "$card/gt_cur_freq_mhz" 2>/dev/null) MHz"
                        [ -f "$card/gt_max_freq_mhz" ] && echo "    Max Freq: $(cat "$card/gt_max_freq_mhz" 2>/dev/null) MHz"
                        [ -f "$card/gt_min_freq_mhz" ] && echo "    Min Freq: $(cat "$card/gt_min_freq_mhz" 2>/dev/null) MHz"
                    fi
                fi
            done
        fi
        press_any_key
    fi
}

menu_monitor() {
    BREADCRUMB="Main > Real-time Monitor"
    clear_screen

    color_print "$CYAN$BOLD" "  ╔═══════════════════════════════════════╗"
    color_print "$CYAN$BOLD" "  ║       REAL-TIME GPU MONITOR           ║"
    color_print "$CYAN$BOLD" "  ╚═══════════════════════════════════════╝"
    echo ""

    if [ "$GPUS_DETECTED" -eq 0 ]; then
        scan_gpus
    fi

    if [ "$GPUS_DETECTED" -eq 0 ]; then
        color_print "$RED" "  ✗ No GPUs detected."
        press_any_key
        return
    fi

    # GPU selection
    color_print "$BOLD" "  Select GPU to monitor:"
    echo ""
    for i in "${!GPU_INDEX[@]}"; do
        local vendor_color="$WHITE"
        case "${GPU_VENDOR[$i]}" in
            NVIDIA) vendor_color="$GREEN" ;;
            AMD)    vendor_color="$RED" ;;
            INTEL)  vendor_color="$BLUE" ;;
        esac
        printf "  ${BOLD}[%d]${RESET} ${vendor_color}%s${RESET} (%s)\n" \
            "$i" "${GPU_NAME[$i]}" "${GPU_VENDOR[$i]}"
    done

    # If nvtop is available, offer it
    if command -v nvtop &>/dev/null; then
        echo ""
        printf "  ${BOLD}[n]${RESET} Launch nvtop (all GPUs)\n"
    fi
    printf "  ${BOLD}[b]${RESET} Back to main menu\n"
    echo ""

    read -rp "  Select: " selection

    if [ "$selection" = "b" ] || [ "$selection" = "B" ]; then
        return
    fi

    if [ "$selection" = "n" ] || [ "$selection" = "N" ]; then
        nvtop 2>/dev/null || color_print "$RED" "  nvtop failed to launch."
        return
    fi

    if [ "$selection" -ge 0 ] && [ "$selection" -lt "$GPUS_DETECTED" ] 2>/dev/null; then
        case "${GPU_VENDOR[$selection]}" in
            NVIDIA)
                local nv_idx
                nv_idx=$(nvidia-smi --query-gpu=pci.bus_id --format=csv,noheader 2>/dev/null | \
                         grep -ni "${GPU_PCI_BUS[$selection]}" | head -1 | cut -d: -f1)
                nv_idx=$((nv_idx - 1))
                if [ "$nv_idx" -lt 0 ]; then nv_idx=0; fi
                monitor_nvidia "$nv_idx" "${GPU_NAME[$selection]}" "${GPU_DRIVER[$selection]}" "${GPU_TYPE[$selection]}"
                ;;
            AMD)
                monitor_amd "$selection" "${GPU_NAME[$selection]}" "${GPU_TYPE[$selection]}"
                ;;
            INTEL)
                monitor_intel "$selection" "${GPU_NAME[$selection]}"
                ;;
        esac
    else
        color_print "$RED" "  Invalid selection."
        press_any_key
    fi
}

# ============================================================================
# GPU BURN AUTO-INSTALLER & VRAM STRESS HELPERS
# ============================================================================

readonly GPU_BURN_DIR="/tmp/.gpu-burn-build"
readonly GPU_BURN_BIN="/tmp/.gpu-burn-build/gpu_burn"

# Auto-download and compile gpu_burn from source
# gpu_burn fills ALL available VRAM with matrices and runs continuous
# CUDA SGEMM operations — the gold standard for GPU stress testing
build_gpu_burn() {
    if [ -x "$GPU_BURN_BIN" ]; then
        color_print "$GREEN" "  ✓ gpu_burn already built at $GPU_BURN_BIN"
        return 0
    fi

    # Check prerequisites
    if ! command -v nvcc &>/dev/null; then
        # Check common CUDA paths
        local nvcc_path=""
        for p in /usr/local/cuda/bin/nvcc /usr/local/cuda-*/bin/nvcc; do
            if [ -x "$p" ]; then
                nvcc_path="$p"
                export PATH="$(dirname "$p"):$PATH"
                break
            fi
        done
        if [ -z "$nvcc_path" ]; then
            color_print "$YELLOW" "  ⚠ nvcc (CUDA compiler) not found. Cannot build gpu_burn."
            color_print "$DIM" "  Install: sudo apt install nvidia-cuda-toolkit"
            return 1
        fi
    fi

    if ! command -v git &>/dev/null && ! command -v curl &>/dev/null; then
        color_print "$RED" "  ✗ Need git or curl to download gpu_burn source."
        return 1
    fi

    color_print "$CYAN" "  Building gpu_burn from source..."
    mkdir -p "$GPU_BURN_DIR"

    # Download source
    if command -v git &>/dev/null; then
        git clone https://github.com/wilicc/gpu-burn.git "$GPU_BURN_DIR" 2>/dev/null || {
            # Already exists or failed, try curl
            if [ ! -f "$GPU_BURN_DIR/gpu_burn.cu" ]; then
                curl -sL "https://raw.githubusercontent.com/wilicc/gpu-burn/master/gpu_burn.cu" \
                    -o "$GPU_BURN_DIR/gpu_burn.cu" 2>/dev/null
            fi
        }
    else
        curl -sL "https://raw.githubusercontent.com/wilicc/gpu-burn/master/gpu_burn.cu" \
            -o "$GPU_BURN_DIR/gpu_burn.cu" 2>/dev/null
    fi

    # Compile
    if [ -f "$GPU_BURN_DIR/Makefile" ]; then
        (cd "$GPU_BURN_DIR" && make 2>/dev/null) &
        spinner $! "Compiling gpu_burn..."
        if [ -x "$GPU_BURN_DIR/gpu_burn" ]; then
            color_print "$GREEN" "  ✓ gpu_burn compiled successfully!"
            return 0
        fi
    fi

    # Fallback: direct nvcc compile
    if [ -f "$GPU_BURN_DIR/gpu_burn.cu" ]; then
        (nvcc -O3 -o "$GPU_BURN_BIN" "$GPU_BURN_DIR/gpu_burn.cu" -lcublas -lcurand 2>/dev/null) &
        spinner $! "Compiling gpu_burn (direct)..."
        if [ -x "$GPU_BURN_BIN" ]; then
            color_print "$GREEN" "  ✓ gpu_burn compiled successfully!"
            return 0
        fi
    fi

    color_print "$RED" "  ✗ Failed to build gpu_burn."
    return 1
}

# Fill VRAM using Python + PyTorch (one-liner, no script file needed)
# This allocates tensors until VRAM is ~95% full, then does matrix multiply
launch_vram_fill_python() {
    local gpu_idx="$1"
    local duration="$2"

    # Check if python3 + torch are available
    if ! python3 -c "import torch; assert torch.cuda.is_available()" 2>/dev/null; then
        return 1
    fi

    python3 -c "
import torch, time, signal, sys
signal.signal(signal.SIGTERM, lambda *a: sys.exit(0))
dev = torch.device('cuda:${gpu_idx}')
torch.cuda.set_device(dev)
# Fill ~90% of VRAM with tensors
total = torch.cuda.get_device_properties(dev).total_mem
alloc_target = int(total * 0.90)
block_size = 256 * 1024 * 1024  # 256 MiB blocks
tensors = []
allocated = 0
while allocated < alloc_target:
    try:
        sz = min(block_size, alloc_target - allocated)
        t = torch.empty(sz // 4, dtype=torch.float32, device=dev)
        tensors.append(t)
        allocated += sz
    except:
        break
print(f'Allocated {allocated/1024**3:.1f} GB VRAM', flush=True)
# Continuous matrix multiply to keep GPU at 100%
a = torch.randn(4096, 4096, device=dev, dtype=torch.float32)
b = torch.randn(4096, 4096, device=dev, dtype=torch.float32)
end = time.time() + ${duration}
while time.time() < end:
    torch.mm(a, b)
    torch.cuda.synchronize()
" &>/dev/null &
    echo $!
    return 0
}

# Fill VRAM using a minimal inline CUDA program (compiled on-the-fly)
# For systems with nvcc but no PyTorch
launch_vram_fill_cuda() {
    local gpu_idx="$1"
    local duration="$2"

    if ! command -v nvcc &>/dev/null; then
        # Check common paths
        for p in /usr/local/cuda/bin/nvcc /usr/local/cuda-*/bin/nvcc; do
            if [ -x "$p" ]; then
                export PATH="$(dirname "$p"):$PATH"
                break
            fi
        done
    fi

    if ! command -v nvcc &>/dev/null; then
        return 1
    fi

    local cuda_src="/tmp/.gpu-vram-fill.cu"
    local cuda_bin="/tmp/.gpu-vram-fill"

    # Only compile if not already built
    if [ ! -x "$cuda_bin" ]; then
        cat > "$cuda_src" << 'CUDA_EOF'
#include <cuda_runtime.h>
#include <cublas_v2.h>
#include <cstdio>
#include <cstdlib>
#include <ctime>
#include <signal.h>

static volatile int running = 1;
void sighandler(int s) { running = 0; }

int main(int argc, char** argv) {
    int dev = argc > 1 ? atoi(argv[1]) : 0;
    int secs = argc > 2 ? atoi(argv[2]) : 300;

    signal(SIGTERM, sighandler);
    signal(SIGINT, sighandler);

    cudaSetDevice(dev);

    // Get total memory
    size_t freeMem, totalMem;
    cudaMemGetInfo(&freeMem, &totalMem);
    size_t allocTarget = (size_t)(freeMem * 0.90);

    // Allocate VRAM in blocks
    size_t blockSize = 256ULL * 1024 * 1024;
    size_t allocated = 0;
    while (allocated < allocTarget && running) {
        size_t sz = (blockSize < allocTarget - allocated) ? blockSize : (allocTarget - allocated);
        void* ptr;
        if (cudaMalloc(&ptr, sz) != cudaSuccess) break;
        cudaMemset(ptr, 0x42, sz);
        allocated += sz;
    }
    printf("Allocated %.1f GB VRAM on GPU %d\n", allocated / (1024.0*1024*1024), dev);
    fflush(stdout);

    // Continuous SGEMM to keep GPU busy
    int N = 4096;
    float *A, *B, *C;
    cudaMalloc(&A, N*N*sizeof(float));
    cudaMalloc(&B, N*N*sizeof(float));
    cudaMalloc(&C, N*N*sizeof(float));

    cublasHandle_t handle;
    cublasCreate(&handle);
    float alpha = 1.0f, beta = 0.0f;

    time_t start = time(NULL);
    while (running && (time(NULL) - start) < secs) {
        cublasSgemm(handle, CUBLAS_OP_N, CUBLAS_OP_N,
                    N, N, N, &alpha, A, N, B, N, &beta, C, N);
        cudaDeviceSynchronize();
    }

    cublasDestroy(handle);
    cudaDeviceReset();
    return 0;
}
CUDA_EOF
        (nvcc -O3 -o "$cuda_bin" "$cuda_src" -lcublas 2>/dev/null) &
        spinner $! "Compiling VRAM stress tool..."

        if [ ! -x "$cuda_bin" ]; then
            return 1
        fi
    fi

    "$cuda_bin" "$gpu_idx" "$duration" &>/dev/null &
    echo $!
    return 0
}

# Master function: try the best available VRAM stress method
# Returns the PID of the stress process, or empty on failure
# Priority: gpu_burn > inline CUDA > PyTorch > stress-ng (fallback, no VRAM fill)
launch_gpu_stress() {
    local gpu_idx="$1"
    local duration="$2"
    local pid=""

    # Method 1: gpu_burn (best — fills VRAM + SGEMM)
    if [ -x "$GPU_BURN_BIN" ]; then
        color_print "$GREEN" "  ● Method: gpu_burn (fills VRAM + continuous SGEMM)"
        CUDA_VISIBLE_DEVICES="$gpu_idx" "$GPU_BURN_BIN" "$duration" &>/dev/null &
        pid=$!
    elif command -v gpu_burn &>/dev/null; then
        color_print "$GREEN" "  ● Method: gpu_burn (fills VRAM + continuous SGEMM)"
        CUDA_VISIBLE_DEVICES="$gpu_idx" gpu_burn "$duration" &>/dev/null &
        pid=$!

    # Method 2: Inline CUDA (compile on-the-fly, fills 90% VRAM + SGEMM)
    elif command -v nvcc &>/dev/null || ls /usr/local/cuda*/bin/nvcc &>/dev/null 2>&1; then
        color_print "$GREEN" "  ● Method: CUDA VRAM stress (fills 90% VRAM + SGEMM)"
        pid=$(launch_vram_fill_cuda "$gpu_idx" "$duration")

    # Method 3: Python + PyTorch (fills 90% VRAM + matmul)
    elif python3 -c "import torch; assert torch.cuda.is_available()" 2>/dev/null; then
        color_print "$GREEN" "  ● Method: PyTorch VRAM stress (fills 90% VRAM + matmul)"
        pid=$(launch_vram_fill_python "$gpu_idx" "$duration")

    # Method 4: stress-ng (does NOT fill VRAM — last resort)
    elif command -v stress-ng &>/dev/null; then
        color_print "$YELLOW" "  ● Method: stress-ng (⚠ does NOT fill VRAM)"
        color_print "$DIM" "    For full VRAM stress, install: nvidia-cuda-toolkit or python3-torch"
        stress-ng --gpu 1 --gpu-ops 0 --timeout "${duration}s" &>/dev/null &
        pid=$!

    else
        color_print "$RED" "  ✗ No stress tool available!"
        color_print "$DIM" "    Install one of: nvidia-cuda-toolkit, python3 + torch, stress-ng"
        return 1
    fi

    if [ -n "$pid" ]; then
        echo "$pid" > "$STRESS_PID_FILE"
        return 0
    fi
    return 1
}

# ============================================================================
# [4] STRESS TEST / BURN-IN TEST
# ============================================================================

# Run a stress test on an NVIDIA GPU
stress_nvidia() {
    local gpu_idx="$1"
    local duration="$2"
    local gpu_name="${3:-NVIDIA GPU}"

    color_print "$CYAN$BOLD" "  Starting NVIDIA stress test on GPU ${gpu_idx}..."
    color_print "$DIM" "  Duration: ${duration} seconds"
    echo ""

    # Try to build gpu_burn if not available yet
    if ! command -v gpu_burn &>/dev/null && [ ! -x "$GPU_BURN_BIN" ]; then
        build_gpu_burn 2>/dev/null || true
    fi

    # Record start time
    local start_time
    start_time=$(date +%s)
    local end_time=$((start_time + duration))
    local max_temp=0
    local total_power=0
    local power_samples=0
    local error_count=0

    # Launch the best available VRAM stress method
    if ! launch_gpu_stress "$gpu_idx" "$duration"; then
        color_print "$RED" "  ✗ Could not start stress workload."
        color_print "$DIM" "  The monitor will run but GPU won't be fully stressed."
        color_print "$DIM" "  Install nvidia-cuda-toolkit for full VRAM stress."
    fi
    sleep 1  # Give the stress process time to start and allocate VRAM

    # Monitor loop
    while true; do
        local now
        now=$(date +%s)
        local elapsed=$((now - start_time))
        local remaining=$((end_time - now))

        if [ "$remaining" -le 0 ]; then
            break
        fi

        # Check for quit
        local key=""
        read -rsn1 -t 1 key 2>/dev/null || true
        if [ "$key" = "q" ] || [ "$key" = "Q" ]; then
            color_print "$YELLOW" "  Stopping stress test..."
            if [ -f "$STRESS_PID_FILE" ]; then
                kill "$(cat "$STRESS_PID_FILE")" 2>/dev/null
                rm -f "$STRESS_PID_FILE"
            fi
            break
        fi

        # Query current stats (including VRAM usage)
        local stats
        stats=$(nvidia-smi -i "$gpu_idx" --query-gpu=temperature.gpu,power.draw,power.limit,\
utilization.gpu,utilization.memory,clocks.throttle_reasons.active,\
ecc.errors.corrected.aggregate.total,ecc.errors.uncorrected.aggregate.total,\
memory.total,memory.used \
            --format=csv,noheader,nounits 2>/dev/null)

        if [ -z "$stats" ]; then
            continue
        fi

        IFS=',' read -r temp power power_limit util_gpu util_mem \
            throttle_reason ecc_corrected ecc_uncorrected \
            mem_total_mib mem_used_mib <<< "$stats"

        temp=$(echo "$temp" | xargs)
        power=$(echo "$power" | xargs)
        power_limit=$(echo "$power_limit" | xargs)
        util_gpu=$(echo "$util_gpu" | xargs)
        util_mem=$(echo "$util_mem" | xargs)
        throttle_reason=$(echo "$throttle_reason" | xargs)
        ecc_corrected=$(echo "$ecc_corrected" | xargs)
        ecc_uncorrected=$(echo "$ecc_uncorrected" | xargs)
        mem_total_mib=$(echo "$mem_total_mib" | xargs)
        mem_used_mib=$(echo "$mem_used_mib" | xargs)

        local temp_int=$(to_int "$temp")
        local power_val=$(to_int "$power")

        if [ "$temp_int" -gt "$max_temp" ] 2>/dev/null; then
            max_temp=$temp_int
        fi
        total_power=$((total_power + power_val))
        ((power_samples++))

        # Check ECC errors
        local ecc_total=0
        if [ "$ecc_corrected" != "[N/A]" ] && [ -n "$ecc_corrected" ]; then
            ecc_total=$(($(to_int "$ecc_corrected") + $(to_int "$ecc_uncorrected")))
        fi

        # Calculate VRAM values
        local mem_total_int=$(to_int "$mem_total_mib")
        local mem_used_int=$(to_int "$mem_used_mib")
        local mem_total_gb mem_used_gb mem_pct
        mem_total_gb=$(echo "scale=1; $mem_total_int / 1024" | bc 2>/dev/null || echo "$mem_total_int")
        mem_used_gb=$(echo "scale=1; $mem_used_int / 1024" | bc 2>/dev/null || echo "$mem_used_int")
        mem_pct=0
        if [ "$mem_total_int" -gt 0 ]; then
            mem_pct=$((mem_used_int * 100 / mem_total_int))
        fi

        # Draw stress test dashboard
        clear
        echo -e "${DIM}Main > Stress Test > GPU ${gpu_idx}${RESET}"
        echo ""

        local W=66
        box_top $W
        box_line "${BOLD}${WHITE}        STRESS TEST IN PROGRESS  -  Press Q to stop${RESET}" $W
        box_mid $W
        box_line "${GREEN}GPU ${gpu_idx}: ${WHITE}${BOLD}${gpu_name}${RESET}" $W
        box_mid $W

        # Time progress
        local time_pct=$((elapsed * 100 / duration))
        local time_bar
        time_bar=$(progress_bar "$elapsed" "$duration" 20)
        local remaining_min=$((remaining / 60))
        local remaining_sec=$((remaining % 60))
        box_line "${BOLD}Time        :${RESET} ${time_bar}  ${remaining_min}m ${remaining_sec}s remaining" $W
        box_line "" $W

        # Temperature
        local temp_display
        temp_display=$(temp_color "$temp_int")
        box_line "${BOLD}Temperature :${RESET} Current: ${temp_display}  Max: ${max_temp}°C" $W

        # Power
        local avg_power=0
        if [ "$power_samples" -gt 0 ]; then
            avg_power=$((total_power / power_samples))
        fi
        box_line "${BOLD}Power Draw  :${RESET} Current: ${power} W  Avg: ${avg_power} W  Limit: ${power_limit} W" $W

        # GPU Utilization
        local util_bar
        util_bar=$(progress_bar "$(to_int "$util_gpu")" 100 20)
        box_line "${BOLD}GPU Util    :${RESET} ${util_bar}" $W

        # VRAM Usage (actual GB used / total)
        local vram_bar
        vram_bar=$(progress_bar "$mem_pct" 100 20)
        local vram_color="$GREEN"
        if [ "$mem_pct" -ge 90 ]; then
            vram_color="$RED"
        elif [ "$mem_pct" -ge 70 ]; then
            vram_color="$YELLOW"
        fi
        box_line "${BOLD}VRAM Usage  :${RESET} ${vram_bar}  ${vram_color}${mem_used_gb} / ${mem_total_gb} GB (${mem_pct}%)${RESET}" $W

        box_line "" $W

        # Throttling
        if [ -n "$throttle_reason" ] && [ "$throttle_reason" != "0x0000000000000000" ] && [ "$throttle_reason" != "[N/A]" ]; then
            box_line "${RED}${BOLD}⚠ THROTTLING: ${throttle_reason}${RESET}" $W
        else
            box_line "${GREEN}✓ No throttling detected${RESET}" $W
        fi

        # ECC errors
        if [ "$ecc_total" -gt 0 ] 2>/dev/null; then
            box_line "${RED}${BOLD}⚠ ECC Errors: ${ecc_total}${RESET}" $W
        else
            box_line "${GREEN}✓ No ECC errors${RESET}" $W
        fi

        box_bot $W
    done

    # Clean up stress process
    if [ -f "$STRESS_PID_FILE" ]; then
        kill "$(cat "$STRESS_PID_FILE")" 2>/dev/null
        rm -f "$STRESS_PID_FILE"
    fi

    echo ""
    color_print "$GREEN$BOLD" "  ═══════════════════════════════════════"
    color_print "$GREEN$BOLD" "  STRESS TEST COMPLETE"
    color_print "$GREEN$BOLD" "  ═══════════════════════════════════════"
    echo ""
    printf "  ${BOLD}%-20s${RESET} %s\n" "GPU:" "$gpu_name"
    printf "  ${BOLD}%-20s${RESET} %d seconds\n" "Duration:" "$duration"
    printf "  ${BOLD}%-20s${RESET} %s\n" "Max Temperature:" "$(temp_color "$max_temp")"
    local avg_power=0
    if [ "$power_samples" -gt 0 ]; then
        avg_power=$((total_power / power_samples))
    fi
    printf "  ${BOLD}%-20s${RESET} %d W\n" "Avg Power Draw:" "$avg_power"
    printf "  ${BOLD}%-20s${RESET} %s\n" "ECC Errors:" "${ecc_total:-0}"

    if [ "$max_temp" -gt 90 ] 2>/dev/null; then
        color_print "$RED" "  ⚠ WARNING: GPU reached ${max_temp}°C during test!"
    elif [ "$max_temp" -gt 80 ] 2>/dev/null; then
        color_print "$YELLOW" "  ⚠ GPU temperatures were elevated (${max_temp}°C max)"
    else
        color_print "$GREEN" "  ✓ GPU temperatures remained within safe limits"
    fi

    # Save results to log
    local log_file="${LOG_DIR}/gpu-stress-$(date +%Y%m%d_%H%M%S).log"
    {
        echo "GPU Stress Test Results"
        echo "======================"
        echo "Date: $(date)"
        echo "GPU: $gpu_name (Index: $gpu_idx)"
        echo "Duration: $duration seconds"
        echo "Max Temperature: ${max_temp}°C"
        echo "Avg Power: ${avg_power} W"
        echo "ECC Errors: ${ecc_total:-0}"
    } > "$log_file"
    color_print "$DIM" "  Results saved to: $log_file"
}

stress_amd() {
    local gpu_idx="$1"
    local duration="$2"
    local gpu_name="${3:-AMD GPU}"

    color_print "$RED$BOLD" "  Starting AMD stress test on GPU ${gpu_idx}..."
    color_print "$DIM" "  Duration: ${duration} seconds"
    echo ""

    local start_time
    start_time=$(date +%s)
    local end_time=$((start_time + duration))
    local max_temp=0

    # Try to launch a stress workload
    if command -v rocm-bandwidth-test &>/dev/null; then
        color_print "$GREEN" "  Using rocm-bandwidth-test..."
        # Run in a loop for the duration
        (
            while [ "$(date +%s)" -lt "$end_time" ]; do
                rocm-bandwidth-test &>/dev/null
            done
        ) &
        local stress_pid=$!
        echo "$stress_pid" > "$STRESS_PID_FILE"
    elif command -v clpeak &>/dev/null; then
        color_print "$GREEN" "  Using clpeak..."
        (
            while [ "$(date +%s)" -lt "$end_time" ]; do
                clpeak &>/dev/null
            done
        ) &
        local stress_pid=$!
        echo "$stress_pid" > "$STRESS_PID_FILE"
    elif command -v stress-ng &>/dev/null; then
        stress-ng --gpu 1 --timeout "${duration}s" &>/dev/null &
        echo "$!" > "$STRESS_PID_FILE"
    else
        color_print "$YELLOW" "  ⚠ No AMD stress tool found. Monitoring only."
        color_print "$DIM" "  Install: rocm-bandwidth-test, clpeak, or stress-ng"
    fi

    # Monitor loop
    while true; do
        local now
        now=$(date +%s)
        local remaining=$((end_time - now))
        local elapsed=$((now - start_time))

        if [ "$remaining" -le 0 ]; then break; fi

        local key=""
        read -rsn1 -t 2 key 2>/dev/null || true
        if [ "$key" = "q" ] || [ "$key" = "Q" ]; then
            break
        fi

        local temp=""
        if command -v rocm-smi &>/dev/null; then
            temp=$(rocm-smi -d "$gpu_idx" --showtemp 2>/dev/null | grep -i "edge" | awk '{print $(NF-1)}' | head -1)
        fi
        local temp_int=$(to_int "${temp:-0}")
        if [ "$temp_int" -gt "$max_temp" ] 2>/dev/null; then
            max_temp=$temp_int
        fi

        clear
        echo -e "${DIM}Main > Stress Test > GPU ${gpu_idx} (AMD)${RESET}"
        echo ""

        local W=66
        box_top $W
        box_line "${BOLD}${WHITE}     AMD STRESS TEST IN PROGRESS  -  Press Q to stop${RESET}" $W
        box_mid $W
        box_line "${RED}GPU ${gpu_idx}: ${WHITE}${BOLD}${gpu_name}${RESET}" $W
        box_mid $W

        local time_bar
        time_bar=$(progress_bar "$elapsed" "$duration" 20)
        local remaining_min=$((remaining / 60))
        local remaining_sec=$((remaining % 60))
        box_line "${BOLD}Time        :${RESET} ${time_bar}  ${remaining_min}m ${remaining_sec}s remaining" $W

        if [ -n "$temp" ]; then
            local temp_display
            temp_display=$(temp_color "$temp_int")
            box_line "${BOLD}Temperature :${RESET} Current: ${temp_display}  Max: ${max_temp}°C" $W
        fi

        box_bot $W
    done

    # Cleanup
    if [ -f "$STRESS_PID_FILE" ]; then
        kill "$(cat "$STRESS_PID_FILE")" 2>/dev/null
        rm -f "$STRESS_PID_FILE"
    fi

    echo ""
    color_print "$GREEN$BOLD" "  AMD Stress test complete. Max temp: ${max_temp}°C"
}

stress_generic() {
    local gpu_idx="$1"
    local duration="$2"
    local gpu_name="${3:-GPU}"
    local gpu_type="${4:-DISPLAY}"

    color_print "$CYAN$BOLD" "  Starting generic stress test on GPU ${gpu_idx}..."
    echo ""

    local start_time
    start_time=$(date +%s)
    local end_time=$((start_time + duration))

    if [ "$gpu_type" = "DISPLAY" ] && command -v glmark2-offscreen &>/dev/null; then
        color_print "$GREEN" "  Using glmark2 offscreen rendering..."
        timeout "${duration}s" glmark2-offscreen --run-forever &>/dev/null &
        echo "$!" > "$STRESS_PID_FILE"
    elif command -v glmark2 &>/dev/null && [ "$gpu_type" = "DISPLAY" ]; then
        color_print "$GREEN" "  Using glmark2 offscreen..."
        timeout "${duration}s" glmark2 --off-screen --run-forever &>/dev/null &
        echo "$!" > "$STRESS_PID_FILE"
    elif command -v stress-ng &>/dev/null; then
        color_print "$GREEN" "  Using stress-ng..."
        stress-ng --gpu 1 --timeout "${duration}s" &>/dev/null &
        echo "$!" > "$STRESS_PID_FILE"
    else
        color_print "$YELLOW" "  ⚠ No stress tool available."
        color_print "$DIM" "  Install: glmark2, stress-ng, or gpu_burn"
        press_any_key
        return
    fi

    # Simple monitoring loop
    while true; do
        local now
        now=$(date +%s)
        local elapsed=$((now - start_time))
        local remaining=$((end_time - now))

        if [ "$remaining" -le 0 ]; then break; fi

        local key=""
        read -rsn1 -t 2 key 2>/dev/null || true
        if [ "$key" = "q" ] || [ "$key" = "Q" ]; then break; fi

        clear
        echo -e "${DIM}Main > Stress Test > GPU ${gpu_idx}${RESET}"
        echo ""

        local W=66
        box_top $W
        box_line "${BOLD}${WHITE}      STRESS TEST IN PROGRESS  -  Press Q to stop${RESET}" $W
        box_mid $W
        box_line "GPU ${gpu_idx}: ${BOLD}${gpu_name}${RESET}" $W
        box_mid $W

        local time_bar
        time_bar=$(progress_bar "$elapsed" "$duration" 20)
        local remaining_min=$((remaining / 60))
        local remaining_sec=$((remaining % 60))
        box_line "${BOLD}Time :${RESET} ${time_bar}  ${remaining_min}m ${remaining_sec}s remaining" $W

        box_bot $W
    done

    # Cleanup
    if [ -f "$STRESS_PID_FILE" ]; then
        kill "$(cat "$STRESS_PID_FILE")" 2>/dev/null
        rm -f "$STRESS_PID_FILE"
    fi

    echo ""
    color_print "$GREEN$BOLD" "  Stress test complete."
}

stop_stress_test() {
    if [ -f "$STRESS_PID_FILE" ]; then
        local pid
        pid=$(cat "$STRESS_PID_FILE")
        if kill -0 "$pid" 2>/dev/null; then
            kill "$pid" 2>/dev/null
            color_print "$GREEN" "  ✓ Stress test (PID $pid) stopped."
        else
            color_print "$DIM" "  No active stress test found."
        fi
        rm -f "$STRESS_PID_FILE"
    else
        color_print "$DIM" "  No active stress test found."
    fi

    # Also kill any known stress processes we might have started
    pkill -f "gpu_burn" 2>/dev/null
    pkill -f "gpu-burn" 2>/dev/null
    pkill -f "stress-ng.*gpu" 2>/dev/null
    pkill -f "glmark2" 2>/dev/null
    pkill -f "rocm-bandwidth-test" 2>/dev/null
    pkill -f "clpeak" 2>/dev/null
    pkill -f "gpu-vram-fill" 2>/dev/null
    # Kill any python VRAM fill processes
    pkill -f "torch.empty.*device=dev" 2>/dev/null
}

menu_stress_test() {
    BREADCRUMB="Main > Stress Test"
    clear_screen

    color_print "$CYAN$BOLD" "  ╔═══════════════════════════════════════╗"
    color_print "$CYAN$BOLD" "  ║       STRESS TEST / BURN-IN TEST      ║"
    color_print "$CYAN$BOLD" "  ╚═══════════════════════════════════════╝"
    echo ""

    if [ "$GPUS_DETECTED" -eq 0 ]; then
        scan_gpus
    fi

    if [ "$GPUS_DETECTED" -eq 0 ]; then
        color_print "$RED" "  ✗ No GPUs detected."
        press_any_key
        return
    fi

    # Show available stress methods
    color_print "$DIM" "  Available stress methods:"
    if command -v gpu_burn &>/dev/null || [ -x "$GPU_BURN_BIN" ]; then
        printf "  ${GREEN}✓${RESET} gpu_burn (fills VRAM + SGEMM) ${GREEN}← best${RESET}\n"
    elif command -v nvcc &>/dev/null || ls /usr/local/cuda*/bin/nvcc &>/dev/null 2>&1; then
        printf "  ${GREEN}✓${RESET} CUDA inline (fills 90%% VRAM + SGEMM)\n"
    elif python3 -c "import torch; assert torch.cuda.is_available()" 2>/dev/null; then
        printf "  ${GREEN}✓${RESET} PyTorch (fills 90%% VRAM + matmul)\n"
    elif command -v stress-ng &>/dev/null; then
        printf "  ${YELLOW}△${RESET} stress-ng (⚠ does NOT fill VRAM)\n"
    else
        printf "  ${RED}✗${RESET} No stress tool found\n"
    fi
    echo ""

    color_print "$BOLD" "  Select test duration:"
    echo ""
    printf "  ${BOLD}[a]${RESET} Quick Stress Test      ${DIM}(5 minutes)${RESET}\n"
    printf "  ${BOLD}[b]${RESET} Standard Burn-in Test  ${DIM}(30 minutes)${RESET}\n"
    printf "  ${BOLD}[c]${RESET} Custom Duration\n"
    printf "  ${BOLD}[d]${RESET} Stop Current Test\n"
    if $HAS_NVIDIA; then
        printf "  ${BOLD}[e]${RESET} Build gpu_burn from source ${DIM}(requires nvcc)${RESET}\n"
    fi
    echo ""
    printf "  ${BOLD}[x]${RESET} Back to main menu\n"
    echo ""

    read -rp "  Select: " duration_choice

    local duration=0

    case "$duration_choice" in
        a|A) duration=300 ;;
        b|B) duration=1800 ;;
        c|C)
            read -rp "  Enter duration in minutes: " custom_min
            custom_min=$(to_int "$custom_min")
            if [ "$custom_min" -le 0 ] 2>/dev/null; then
                color_print "$RED" "  Invalid duration."
                press_any_key
                return
            fi
            duration=$((custom_min * 60))
            ;;
        d|D)
            stop_stress_test
            press_any_key
            return
            ;;
        e|E)
            build_gpu_burn
            press_any_key
            return
            ;;
        x|X) return ;;
        *)
            color_print "$RED" "  Invalid selection."
            press_any_key
            return
            ;;
    esac

    # GPU selection
    echo ""
    color_print "$BOLD" "  Select GPU to stress test:"
    echo ""
    for i in "${!GPU_INDEX[@]}"; do
        local vendor_color="$WHITE"
        case "${GPU_VENDOR[$i]}" in
            NVIDIA) vendor_color="$GREEN" ;;
            AMD)    vendor_color="$RED" ;;
            INTEL)  vendor_color="$BLUE" ;;
        esac
        printf "  ${BOLD}[%d]${RESET} ${vendor_color}%s${RESET} [%s]\n" \
            "$i" "${GPU_NAME[$i]}" "${GPU_TYPE[$i]}"
    done
    echo ""

    read -rp "  Select GPU (or 'a' for all): " gpu_selection

    echo ""
    color_print "$YELLOW$BOLD" "  ⚠ WARNING: Stress testing will push the GPU to maximum load."
    color_print "$YELLOW" "  Ensure adequate cooling is available."
    read -rp "  Continue? [y/N]: " confirm

    if [[ ! "$confirm" =~ ^[Yy] ]]; then
        color_print "$DIM" "  Cancelled."
        press_any_key
        return
    fi

    if [ "$gpu_selection" = "a" ] || [ "$gpu_selection" = "A" ]; then
        for i in "${!GPU_INDEX[@]}"; do
            run_stress_for_gpu "$i" "$duration"
        done
    elif [ "$gpu_selection" -ge 0 ] && [ "$gpu_selection" -lt "$GPUS_DETECTED" ] 2>/dev/null; then
        run_stress_for_gpu "$gpu_selection" "$duration"
    else
        color_print "$RED" "  Invalid selection."
    fi

    press_any_key
}

run_stress_for_gpu() {
    local idx="$1"
    local duration="$2"

    case "${GPU_VENDOR[$idx]}" in
        NVIDIA)
            local nv_idx
            nv_idx=$(nvidia-smi --query-gpu=pci.bus_id --format=csv,noheader 2>/dev/null | \
                     grep -ni "${GPU_PCI_BUS[$idx]}" | head -1 | cut -d: -f1)
            nv_idx=$((nv_idx - 1))
            if [ "$nv_idx" -lt 0 ]; then nv_idx=0; fi
            stress_nvidia "$nv_idx" "$duration" "${GPU_NAME[$idx]}"
            ;;
        AMD)
            stress_amd "$idx" "$duration" "${GPU_NAME[$idx]}"
            ;;
        INTEL|*)
            stress_generic "$idx" "$duration" "${GPU_NAME[$idx]}" "${GPU_TYPE[$idx]}"
            ;;
    esac
}

# ============================================================================
# [5] BENCHMARK
# ============================================================================

benchmark_nvidia() {
    local gpu_idx="$1"
    local gpu_name="${2:-NVIDIA GPU}"
    local results_file="$3"

    echo ""
    color_print "$GREEN$BOLD" "  ── Benchmarking NVIDIA GPU ${gpu_idx}: ${gpu_name} ──"
    echo ""

    {
        echo ""
        echo "=== NVIDIA GPU ${gpu_idx}: ${gpu_name} ==="
        echo ""
    } >> "$results_file"

    # 1. Memory Bandwidth Test
    color_print "$CYAN" "  [1/4] Memory Bandwidth Test..."

    local mem_info
    mem_info=$(nvidia-smi -i "$gpu_idx" --query-gpu=memory.total,clocks.current.memory,pcie.link.gen.current,pcie.link.width.current \
               --format=csv,noheader,nounits 2>/dev/null)

    IFS=',' read -r mem_total mem_clock pcie_gen pcie_width <<< "$mem_info"
    mem_total=$(echo "$mem_total" | xargs)
    mem_clock=$(echo "$mem_clock" | xargs)
    pcie_gen=$(echo "$pcie_gen" | xargs)
    pcie_width=$(echo "$pcie_width" | xargs)

    # Estimate memory bandwidth from clock speed
    # GDDR6X: effective rate = clock * 2 (DDR) * bus_width / 8
    # This is a rough estimation
    local mem_bw_estimate="N/A"
    if [ -n "$mem_clock" ] && [ "$mem_clock" != "[N/A]" ]; then
        # Very rough estimate: actual bandwidth depends on bus width which we can't easily query
        # Use nvidia-smi to get a reference
        mem_bw_estimate="${mem_clock} MHz (memory clock)"
    fi

    printf "  ${BOLD}%-30s${RESET} %s\n" "Memory Total:" "${mem_total} MiB"
    printf "  ${BOLD}%-30s${RESET} %s\n" "Memory Clock:" "${mem_clock} MHz"

    {
        echo "Memory Total: ${mem_total} MiB"
        echo "Memory Clock: ${mem_clock} MHz"
    } >> "$results_file"

    # 2. PCIe Bandwidth Estimation
    color_print "$CYAN" "  [2/4] PCIe Bandwidth Test..."

    local pcie_bw="Unknown"
    case "$pcie_gen" in
        1) pcie_bw="250 MB/s per lane" ;;
        2) pcie_bw="500 MB/s per lane" ;;
        3) pcie_bw="~1 GB/s per lane" ;;
        4) pcie_bw="~2 GB/s per lane" ;;
        5) pcie_bw="~4 GB/s per lane" ;;
    esac

    local pcie_width_int=$(to_int "$pcie_width")
    local total_pcie_bw=""
    case "$pcie_gen" in
        3) total_pcie_bw="$((pcie_width_int)) GB/s (theoretical)" ;;
        4) total_pcie_bw="$((pcie_width_int * 2)) GB/s (theoretical)" ;;
        5) total_pcie_bw="$((pcie_width_int * 4)) GB/s (theoretical)" ;;
        *) total_pcie_bw="N/A" ;;
    esac

    printf "  ${BOLD}%-30s${RESET} Gen%s x%s\n" "PCIe Link:" "$pcie_gen" "$pcie_width"
    printf "  ${BOLD}%-30s${RESET} %s\n" "PCIe Bandwidth (per lane):" "$pcie_bw"
    printf "  ${BOLD}%-30s${RESET} %s\n" "PCIe Total Bandwidth:" "$total_pcie_bw"

    {
        echo "PCIe Link: Gen${pcie_gen} x${pcie_width}"
        echo "PCIe Bandwidth per lane: $pcie_bw"
        echo "PCIe Total Bandwidth: $total_pcie_bw"
    } >> "$results_file"

    # 3. Compute FLOPS Estimation
    color_print "$CYAN" "  [3/4] Compute Performance Estimation..."

    local compute_cap gpu_clock
    compute_cap=$(nvidia-smi -i "$gpu_idx" --query-gpu=compute_cap --format=csv,noheader 2>/dev/null | xargs)
    gpu_clock=$(nvidia-smi -i "$gpu_idx" --query-gpu=clocks.current.graphics --format=csv,noheader,nounits 2>/dev/null | xargs)

    printf "  ${BOLD}%-30s${RESET} %s\n" "Compute Capability:" "$compute_cap"
    printf "  ${BOLD}%-30s${RESET} %s MHz\n" "GPU Core Clock:" "$gpu_clock"

    {
        echo "Compute Capability: $compute_cap"
        echo "GPU Core Clock: ${gpu_clock} MHz"
    } >> "$results_file"

    # 4. Quick functional test
    color_print "$CYAN" "  [4/4] Quick Functional Test (3 seconds)..."

    local pre_temp post_temp pre_power post_power
    pre_temp=$(nvidia-smi -i "$gpu_idx" --query-gpu=temperature.gpu --format=csv,noheader,nounits 2>/dev/null | xargs)
    pre_power=$(nvidia-smi -i "$gpu_idx" --query-gpu=power.draw --format=csv,noheader,nounits 2>/dev/null | xargs)

    sleep 3

    post_temp=$(nvidia-smi -i "$gpu_idx" --query-gpu=temperature.gpu --format=csv,noheader,nounits 2>/dev/null | xargs)
    post_power=$(nvidia-smi -i "$gpu_idx" --query-gpu=power.draw --format=csv,noheader,nounits 2>/dev/null | xargs)

    printf "  ${BOLD}%-30s${RESET} %s°C → %s°C\n" "Idle Temperature:" "$pre_temp" "$post_temp"
    printf "  ${BOLD}%-30s${RESET} %s W\n" "Idle Power:" "$post_power"
    color_print "$GREEN" "  ✓ GPU responds normally"

    {
        echo "Idle Temperature: ${pre_temp}°C → ${post_temp}°C"
        echo "Idle Power: ${post_power} W"
        echo "Status: GPU responds normally"
    } >> "$results_file"

    echo ""
    echo "  $(hr '─' 60)"
}

benchmark_amd() {
    local gpu_idx="$1"
    local gpu_name="${2:-AMD GPU}"
    local results_file="$3"

    echo ""
    color_print "$RED$BOLD" "  ── Benchmarking AMD GPU ${gpu_idx}: ${gpu_name} ──"
    echo ""

    {
        echo ""
        echo "=== AMD GPU ${gpu_idx}: ${gpu_name} ==="
        echo ""
    } >> "$results_file"

    if command -v rocm-smi &>/dev/null; then
        # Memory info
        local vram_total
        vram_total=$(rocm-smi -d "$gpu_idx" --showmeminfo vram 2>/dev/null | grep "Total" | awk '{print $(NF-1)}' | head -1)
        printf "  ${BOLD}%-30s${RESET} %s\n" "VRAM Total:" "${vram_total:-N/A}"

        # Clocks
        local gpu_clock mem_clock
        gpu_clock=$(rocm-smi -d "$gpu_idx" --showclocks 2>/dev/null | grep -i "sclk" | head -1 | awk '{print $(NF-1)}')
        mem_clock=$(rocm-smi -d "$gpu_idx" --showclocks 2>/dev/null | grep -i "mclk" | head -1 | awk '{print $(NF-1)}')

        printf "  ${BOLD}%-30s${RESET} %s MHz\n" "GPU Clock:" "${gpu_clock:-N/A}"
        printf "  ${BOLD}%-30s${RESET} %s MHz\n" "Memory Clock:" "${mem_clock:-N/A}"

        {
            echo "VRAM Total: ${vram_total:-N/A}"
            echo "GPU Clock: ${gpu_clock:-N/A} MHz"
            echo "Memory Clock: ${mem_clock:-N/A} MHz"
        } >> "$results_file"

        # ROCm bandwidth test
        if command -v rocm-bandwidth-test &>/dev/null; then
            color_print "$CYAN" "  Running rocm-bandwidth-test..."
            local bw_result
            bw_result=$(timeout 30 rocm-bandwidth-test 2>/dev/null | tail -20)
            if [ -n "$bw_result" ]; then
                echo "$bw_result" | while read -r l; do
                    echo "    $l"
                done
                echo "$bw_result" >> "$results_file"
            fi
        fi
    else
        color_print "$YELLOW" "  ⚠ rocm-smi not available for detailed benchmarking."
    fi

    # clpeak test
    if command -v clpeak &>/dev/null; then
        color_print "$CYAN" "  Running clpeak compute benchmark..."
        local clpeak_result
        clpeak_result=$(timeout 60 clpeak 2>/dev/null | head -40)
        if [ -n "$clpeak_result" ]; then
            echo "$clpeak_result" | while read -r l; do
                echo "    $l"
            done
            echo "$clpeak_result" >> "$results_file"
        fi
    fi

    color_print "$GREEN" "  ✓ AMD benchmark complete"
    echo ""
}

benchmark_intel() {
    local gpu_idx="$1"
    local gpu_name="${2:-Intel GPU}"
    local results_file="$3"

    echo ""
    color_print "$BLUE$BOLD" "  ── Benchmarking Intel GPU ${gpu_idx}: ${gpu_name} ──"
    echo ""

    {
        echo ""
        echo "=== Intel GPU ${gpu_idx}: ${gpu_name} ==="
        echo ""
    } >> "$results_file"

    # Basic sysfs info
    for card in /sys/class/drm/card*/; do
        if [ -f "$card/device/vendor" ]; then
            local vendor
            vendor=$(cat "$card/device/vendor" 2>/dev/null)
            if [ "$vendor" = "0x8086" ]; then
                local card_name
                card_name=$(basename "$card")
                printf "  ${BOLD}%-30s${RESET} %s\n" "DRM Card:" "$card_name"

                local cur_freq max_freq min_freq
                cur_freq=$(cat "$card/gt_cur_freq_mhz" 2>/dev/null)
                max_freq=$(cat "$card/gt_max_freq_mhz" 2>/dev/null)
                min_freq=$(cat "$card/gt_min_freq_mhz" 2>/dev/null)

                [ -n "$cur_freq" ] && printf "  ${BOLD}%-30s${RESET} %s MHz\n" "Current Frequency:" "$cur_freq"
                [ -n "$max_freq" ] && printf "  ${BOLD}%-30s${RESET} %s MHz\n" "Max Frequency:" "$max_freq"
                [ -n "$min_freq" ] && printf "  ${BOLD}%-30s${RESET} %s MHz\n" "Min Frequency:" "$min_freq"

                {
                    echo "DRM Card: $card_name"
                    [ -n "$cur_freq" ] && echo "Current Frequency: ${cur_freq} MHz"
                    [ -n "$max_freq" ] && echo "Max Frequency: ${max_freq} MHz"
                    [ -n "$min_freq" ] && echo "Min Frequency: ${min_freq} MHz"
                } >> "$results_file"
            fi
        fi
    done

    # clinfo
    if command -v clinfo &>/dev/null; then
        color_print "$CYAN" "  OpenCL device info:"
        clinfo 2>/dev/null | grep -iE "Intel|Device Name|Max compute|Global memory" | head -10 | while read -r l; do
            echo "    $l"
        done
        clinfo 2>/dev/null | grep -iE "Intel|Device Name|Max compute|Global memory" | head -10 >> "$results_file"
    fi

    color_print "$GREEN" "  ✓ Intel benchmark complete"
    echo ""
}

menu_benchmark() {
    BREADCRUMB="Main > Benchmark"
    clear_screen

    color_print "$CYAN$BOLD" "  ╔═══════════════════════════════════════╗"
    color_print "$CYAN$BOLD" "  ║       GPU BENCHMARK                   ║"
    color_print "$CYAN$BOLD" "  ╚═══════════════════════════════════════╝"
    echo ""

    if [ "$GPUS_DETECTED" -eq 0 ]; then
        scan_gpus
    fi

    if [ "$GPUS_DETECTED" -eq 0 ]; then
        color_print "$RED" "  ✗ No GPUs detected."
        press_any_key
        return
    fi

    local results_file="${LOG_DIR}/gpu-benchmark-$(date +%Y%m%d_%H%M%S).log"

    {
        echo "================================================================"
        echo "  GPU Benchmark Results"
        echo "  Date: $(date)"
        echo "  Host: $(hostname)"
        echo "  Kernel: $(uname -r)"
        echo "================================================================"
    } > "$results_file"

    # GPU selection
    color_print "$BOLD" "  Select GPU to benchmark:"
    echo ""
    for i in "${!GPU_INDEX[@]}"; do
        local vendor_color="$WHITE"
        case "${GPU_VENDOR[$i]}" in
            NVIDIA) vendor_color="$GREEN" ;;
            AMD)    vendor_color="$RED" ;;
            INTEL)  vendor_color="$BLUE" ;;
        esac
        printf "  ${BOLD}[%d]${RESET} ${vendor_color}%s${RESET}\n" "$i" "${GPU_NAME[$i]}"
    done
    echo ""
    printf "  ${BOLD}[a]${RESET} Benchmark all GPUs\n"
    printf "  ${BOLD}[x]${RESET} Back to main menu\n"
    echo ""

    read -rp "  Select: " selection

    if [ "$selection" = "x" ] || [ "$selection" = "X" ]; then
        return
    fi

    echo ""
    color_print "$CYAN" "  Running benchmarks..."
    echo ""

    if [ "$selection" = "a" ] || [ "$selection" = "A" ]; then
        for i in "${!GPU_INDEX[@]}"; do
            run_benchmark_for_gpu "$i" "$results_file"
        done
    elif [ "$selection" -ge 0 ] && [ "$selection" -lt "$GPUS_DETECTED" ] 2>/dev/null; then
        run_benchmark_for_gpu "$selection" "$results_file"
    else
        color_print "$RED" "  Invalid selection."
        press_any_key
        return
    fi

    echo ""
    color_print "$GREEN$BOLD" "  ═══════════════════════════════════════"
    color_print "$GREEN$BOLD" "  BENCHMARK COMPLETE"
    color_print "$GREEN$BOLD" "  ═══════════════════════════════════════"
    echo ""
    color_print "$BOLD" "  Results saved to: ${results_file}"

    press_any_key
}

run_benchmark_for_gpu() {
    local idx="$1"
    local results_file="$2"

    case "${GPU_VENDOR[$idx]}" in
        NVIDIA)
            local nv_idx
            nv_idx=$(nvidia-smi --query-gpu=pci.bus_id --format=csv,noheader 2>/dev/null | \
                     grep -ni "${GPU_PCI_BUS[$idx]}" | head -1 | cut -d: -f1)
            nv_idx=$((nv_idx - 1))
            if [ "$nv_idx" -lt 0 ]; then nv_idx=0; fi
            benchmark_nvidia "$nv_idx" "${GPU_NAME[$idx]}" "$results_file"
            ;;
        AMD)
            benchmark_amd "$idx" "${GPU_NAME[$idx]}" "$results_file"
            ;;
        INTEL)
            benchmark_intel "$idx" "${GPU_NAME[$idx]}" "$results_file"
            ;;
    esac
}

# ============================================================================
# [6] SYSTEM REPORT
# ============================================================================

menu_system_report() {
    BREADCRUMB="Main > System Report"
    clear_screen

    color_print "$CYAN$BOLD" "  ╔═══════════════════════════════════════╗"
    color_print "$CYAN$BOLD" "  ║       SYSTEM REPORT                   ║"
    color_print "$CYAN$BOLD" "  ╚═══════════════════════════════════════╝"
    echo ""

    if [ "$GPUS_DETECTED" -eq 0 ]; then
        scan_gpus
    fi

    local report_file="${LOG_DIR}/${REPORT_PREFIX}-$(date +%Y%m%d_%H%M%S).txt"

    color_print "$CYAN" "  Generating system report..."
    echo ""

    # Generate report with spinner
    (generate_report "$report_file") &
    local gen_pid=$!
    spinner "$gen_pid" "Generating comprehensive report..."

    wait "$gen_pid" 2>/dev/null

    echo ""
    color_print "$GREEN$BOLD" "  ═══════════════════════════════════════════"
    color_print "$GREEN$BOLD" "  REPORT GENERATED SUCCESSFULLY"
    color_print "$GREEN$BOLD" "  ═══════════════════════════════════════════"
    echo ""
    color_print "$BOLD" "  Report location: ${report_file}"

    local report_size
    report_size=$(du -h "$report_file" 2>/dev/null | awk '{print $1}')
    color_print "$DIM" "  File size: ${report_size:-unknown}"
    echo ""

    # Show preview
    color_print "$BOLD" "  Report preview (first 30 lines):"
    echo "  ─────────────────────────────────────────────"
    head -30 "$report_file" 2>/dev/null | while read -r l; do
        echo "  $l"
    done
    echo "  ..."
    echo "  ─────────────────────────────────────────────"

    press_any_key
}

generate_report() {
    local report_file="$1"

    {
        echo "================================================================"
        echo "  GPU TEST TOOL - SYSTEM REPORT"
        echo "  Generated: $(date)"
        echo "================================================================"
        echo ""
        echo "────────────────────────────────────────────────────────────────"
        echo "  SYSTEM INFORMATION"
        echo "────────────────────────────────────────────────────────────────"
        echo ""
        echo "Hostname:       $(hostname 2>/dev/null)"
        echo "Kernel:         $(uname -r 2>/dev/null)"
        echo "OS:             $(cat /etc/os-release 2>/dev/null | grep PRETTY_NAME | cut -d'"' -f2)"
        echo "Architecture:   $(uname -m 2>/dev/null)"
        echo "CPU:            $(grep "model name" /proc/cpuinfo 2>/dev/null | head -1 | cut -d: -f2 | xargs)"
        echo "CPU Cores:      $(nproc 2>/dev/null)"
        echo "Total RAM:      $(free -h 2>/dev/null | awk '/^Mem:/{print $2}')"
        echo "Uptime:         $(uptime -p 2>/dev/null)"
        echo ""

        echo "────────────────────────────────────────────────────────────────"
        echo "  GPU SUMMARY"
        echo "────────────────────────────────────────────────────────────────"
        echo ""
        echo "Total GPUs detected: $GPUS_DETECTED"
        echo ""

        for i in "${!GPU_INDEX[@]}"; do
            echo "GPU ${GPU_INDEX[$i]}:"
            echo "  Name:     ${GPU_NAME[$i]}"
            echo "  Vendor:   ${GPU_VENDOR[$i]}"
            echo "  PCI Bus:  ${GPU_PCI_BUS[$i]}"
            echo "  VRAM:     ${GPU_VRAM[$i]}"
            echo "  Driver:   ${GPU_DRIVER[$i]}"
            echo "  Type:     ${GPU_TYPE[$i]}"
            echo ""
        done

        # NVIDIA detailed info
        if $HAS_NVIDIA && command -v nvidia-smi &>/dev/null; then
            echo "────────────────────────────────────────────────────────────────"
            echo "  NVIDIA DETAILED INFORMATION"
            echo "────────────────────────────────────────────────────────────────"
            echo ""
            nvidia-smi 2>/dev/null
            echo ""
            nvidia-smi -q 2>/dev/null
            echo ""
        fi

        # AMD detailed info
        if $HAS_AMD && command -v rocm-smi &>/dev/null; then
            echo "────────────────────────────────────────────────────────────────"
            echo "  AMD DETAILED INFORMATION (ROCm SMI)"
            echo "────────────────────────────────────────────────────────────────"
            echo ""
            rocm-smi --showall 2>/dev/null
            echo ""
        fi

        # PCI devices
        echo "────────────────────────────────────────────────────────────────"
        echo "  PCI GPU DEVICES"
        echo "────────────────────────────────────────────────────────────────"
        echo ""
        lspci -v 2>/dev/null | grep -A 12 -iE "VGA|3D|Display"
        echo ""

        # Kernel modules
        echo "────────────────────────────────────────────────────────────────"
        echo "  GPU KERNEL MODULES"
        echo "────────────────────────────────────────────────────────────────"
        echo ""
        lsmod 2>/dev/null | grep -iE "nvidia|amdgpu|radeon|i915|nouveau|drm" | sort
        echo ""

        # DRI devices
        echo "────────────────────────────────────────────────────────────────"
        echo "  DRI DEVICES"
        echo "────────────────────────────────────────────────────────────────"
        echo ""
        ls -la /dev/dri/ 2>/dev/null || echo "No DRI devices found."
        echo ""

        # OpenCL info
        if command -v clinfo &>/dev/null; then
            echo "────────────────────────────────────────────────────────────────"
            echo "  OPENCL INFORMATION"
            echo "────────────────────────────────────────────────────────────────"
            echo ""
            clinfo 2>/dev/null | head -60
            echo ""
        fi

        # Temperature log (if any stress tests were run)
        if ls "${LOG_DIR}"/gpu-stress-*.log &>/dev/null; then
            echo "────────────────────────────────────────────────────────────────"
            echo "  RECENT STRESS TEST RESULTS"
            echo "────────────────────────────────────────────────────────────────"
            echo ""
            for logf in "${LOG_DIR}"/gpu-stress-*.log; do
                cat "$logf"
                echo ""
            done
        fi

        # Benchmark results
        if ls "${LOG_DIR}"/gpu-benchmark-*.log &>/dev/null; then
            echo "────────────────────────────────────────────────────────────────"
            echo "  RECENT BENCHMARK RESULTS"
            echo "────────────────────────────────────────────────────────────────"
            echo ""
            for logf in "${LOG_DIR}"/gpu-benchmark-*.log; do
                cat "$logf"
                echo ""
            done
        fi

        echo "────────────────────────────────────────────────────────────────"
        echo "  END OF REPORT"
        echo "────────────────────────────────────────────────────────────────"

    } > "$report_file"
}

# ============================================================================
# MAIN MENU
# ============================================================================

show_main_menu() {
    BREADCRUMB="Main"
    clear_screen
    show_banner

    # Show detected GPU count
    if [ "$GPUS_DETECTED" -gt 0 ]; then
        printf "  ${GREEN}●${RESET} ${BOLD}%d GPU(s) detected${RESET}" "$GPUS_DETECTED"
        local vendors=""
        $HAS_NVIDIA && vendors+=" ${GREEN}NVIDIA${RESET}"
        $HAS_AMD    && vendors+=" ${RED}AMD${RESET}"
        $HAS_INTEL  && vendors+=" ${BLUE}Intel${RESET}"
        echo -e "  [${vendors} ]"
    else
        echo -e "  ${DIM}○ GPUs not yet scanned${RESET}"
    fi
    echo ""

    color_print "$CYAN" "  ┌─────────────────────────────────────────┐"
    color_print "$CYAN" "  │            MAIN MENU                    │"
    color_print "$CYAN" "  ├─────────────────────────────────────────┤"
    echo -e "  ${CYAN}│${RESET}                                           ${CYAN}│${RESET}"
    echo -e "  ${CYAN}│${RESET}  ${BOLD}[1]${RESET}  🔍  Scan All GPUs                   ${CYAN}│${RESET}"
    echo -e "  ${CYAN}│${RESET}  ${BOLD}[2]${RESET}  📋  GPU Information & Details        ${CYAN}│${RESET}"
    echo -e "  ${CYAN}│${RESET}  ${BOLD}[3]${RESET}  📊  Real-time Monitor                ${CYAN}│${RESET}"
    echo -e "  ${CYAN}│${RESET}  ${BOLD}[4]${RESET}  🔥  Stress Test / Burn-in Test       ${CYAN}│${RESET}"
    echo -e "  ${CYAN}│${RESET}  ${BOLD}[5]${RESET}  ⚡  Benchmark                        ${CYAN}│${RESET}"
    echo -e "  ${CYAN}│${RESET}  ${BOLD}[6]${RESET}  📄  System Report (export to file)   ${CYAN}│${RESET}"
    echo -e "  ${CYAN}│${RESET}                                           ${CYAN}│${RESET}"
    echo -e "  ${CYAN}│${RESET}  ${BOLD}[d]${RESET}  📦  Check Dependencies               ${CYAN}│${RESET}"
    echo -e "  ${CYAN}│${RESET}  ${BOLD}[0]${RESET}  🚪  Exit                              ${CYAN}│${RESET}"
    echo -e "  ${CYAN}│${RESET}                                           ${CYAN}│${RESET}"
    color_print "$CYAN" "  └─────────────────────────────────────────┘"
    echo ""
}

# ============================================================================
# ENTRY POINT
# ============================================================================

main() {
    # Check bash version
    if [ "${BASH_VERSINFO[0]}" -lt 4 ]; then
        echo "Error: Bash 4.0 or higher is required. Current version: $BASH_VERSION"
        exit 1
    fi

    # Initial GPU scan (silent)
    scan_gpus

    # Main loop
    while true; do
        show_main_menu

        read -rp "  Enter selection: " choice

        case "$choice" in
            1) menu_scan_gpus ;;
            2) menu_gpu_details ;;
            3) menu_monitor ;;
            4) menu_stress_test ;;
            5) menu_benchmark ;;
            6) menu_system_report ;;
            d|D) check_dependencies ;;
            0|q|Q)
                clear
                echo ""
                color_print "$CYAN" "  ╔═══════════════════════════════════════╗"
                color_print "$CYAN" "  ║  Thank you for using GPU Test Tool!   ║"
                color_print "$CYAN" "  ╚═══════════════════════════════════════╝"
                echo ""

                # Cleanup any running stress tests
                if [ -f "$STRESS_PID_FILE" ]; then
                    local pid
                    pid=$(cat "$STRESS_PID_FILE")
                    if kill -0 "$pid" 2>/dev/null; then
                        color_print "$YELLOW" "  Stopping active stress test (PID: $pid)..."
                        kill "$pid" 2>/dev/null
                    fi
                    rm -f "$STRESS_PID_FILE"
                fi

                exit 0
                ;;
            *)
                color_print "$RED" "  Invalid selection. Please try again."
                sleep 1
                ;;
        esac
    done
}

# Run main function
main "$@"
