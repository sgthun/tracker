#!/bin/bash

# Function to check for required commands
check_dependencies() {
    for cmd in htop nvidia-smi docker awk mpstat; do
        if ! command -v "$cmd" &> /dev/null; then
            echo "Error: $cmd is not installed. Please install it and try again."
            exit 1
        fi
    done
}

# Colors
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

# Function to draw a progress bar
draw_bar() {
    local value=$1
    local max=100
    local width=50
    local color
    if (( value < 25 )); then
        color=$GREEN
    elif (( value < 75 )); then
        color=$YELLOW
    else
        color=$RED
    fi

    local filled_width=$(( (value * width) / max ))
    local empty_width=$(( width - filled_width ))
    printf "["
    printf "${color}%${filled_width}s${NC}" '' | tr ' ' '|'
    printf "%${empty_width}s" '' | tr ' ' ' '
    printf "] ${color}%s%%${NC}" "$value"
}

# Function to get system stats
get_system_stats() {
    # CPU usage
    local cpu_usage=$(top -bn1 | grep "Cpu(s)" | sed "s/.*, *\([0-9.]*\)%* id.*/\1/" | awk '{print 100 - $1}')
    
    # Per-core CPU usage
    local core_usages_raw=($(mpstat -P ALL 1 1 | awk 'NR > 3 && $3 ~ /^[0-9]+$/ {printf "%.0f\n", 100 - $NF}'))
    
    declare -A core_counts
    for usage in "${core_usages_raw[@]}"; do
        ((core_counts[$usage]++))
    done

    local sorted_unique_cores=($(for core in "${!core_counts[@]}"; do echo "$core"; done | sort -nr))

    local core_display_parts=()
    for core in "${sorted_unique_cores[@]}"; do
        local count=${core_counts[$core]}
        local display_val
        if (( count > 1 )); then
            display_val="${count}x(${core}%)"
        else
            display_val="${core}%"
        fi

        local color
        if (( core < 25 )); then
            color=$GREEN
        elif (( core < 75 )); then
            color=$YELLOW
        else
            color=$RED
        fi
        core_display_parts+=("${color}${display_val}${NC}")
    done
    
    local core_usages=$(IFS=, ; echo "${core_display_parts[*]}")


    # Memory usage
    local mem_info=$(free -m | grep Mem)
    local mem_total=$(echo "$mem_info" | awk '{print $2}')
    local mem_used=$(echo "$mem_info" | awk '{print $3}')
    local mem_percent=$(( (mem_used * 100) / mem_total ))

    local mem_total_gb=$(awk -v total="$mem_total" 'BEGIN { printf "%.2f", total / 1024 }')
    local mem_used_gb=$(awk -v used="$mem_used" 'BEGIN { printf "%.1f", used / 1024 }')

    # Resident Memory
    local resident_mem_kb=$(grep -E '^(Active\(anon\)|Inactive\(anon\))' /proc/meminfo | awk '{sum += $2} END {print sum}')
    local mem_total_kb=$(grep MemTotal /proc/meminfo | awk '{print $2}')
    local resident_mem_percent=$(( (resident_mem_kb * 100) / mem_total_kb ))
    local resident_mem_gb=$(awk -v res_kb="$resident_mem_kb" 'BEGIN { printf "%.1f", res_kb / 1024 / 1024 }')

    tput cup 1 0
    printf "CPU Usage : %-55s" "$(draw_bar "${cpu_usage%.*}")"
    tput el
    printf "\n"
    printf "Cores     : [ %b ]" "$core_usages"
    tput el
    printf "\n"
    printf "Mem Usage : %-55s (%.1f GiB / %.1f GiB)" "$(draw_bar "$mem_percent")" "$mem_used_gb" "$mem_total_gb"
    tput el
    printf "\n"
    printf "Res Mem   : %-55s (%.1f GiB)" "$(draw_bar "$resident_mem_percent")" "$resident_mem_gb"
    tput el
    printf "\n"
}

# Function to get NVIDIA stats
get_nvidia_stats() {
    local num_core_lines
    num_core_lines=$(get_system_stats | grep -c "Per-Core")
    
    local nvidia_start_line=$((6 + num_core_lines))
    tput cup $nvidia_start_line 0
    printf -- "--- nvidia-smi ---"
    tput el
    printf "\n"
    nvidia-smi --query-gpu=index,name,utilization.gpu,memory.used,memory.total,temperature.gpu --format=csv,noheader,nounits | while IFS=, read -r index name gpu_util mem_used mem_total temp; do
        local mem_percent=$(( (mem_used * 100) / mem_total ))
        local temp_val=$(echo "$temp" | awk '{print int($1)}')
        local temp_color
        if (( temp_val < 50 )); then
            temp_color=$GREEN
        elif (( temp_val < 80 )); then
            temp_color=$YELLOW
        else
            temp_color=$RED
        fi

        local mem_total_gb=$(awk -v total="$mem_total" 'BEGIN { printf "%.2f", total / 1024 }')
        local mem_used_gb=$(awk -v used="$mem_used" 'BEGIN { printf "%.2f", used / 1024 }')

        printf "GPU %s: %-20s" "$index" "$name"
        tput el
        printf "\n"
        printf "  GPU Usage  : %-55s" "$(draw_bar "${gpu_util// }")"
        tput el
        printf "\n"
        printf "  VRAM Usage : %-55s (%.1f GiB / %.1f GiB)" "$(draw_bar "$mem_percent")" "$mem_used_gb" "$mem_total_gb"
        tput el
        printf "\n"
        printf "  Temp       : %b%sC%b" "$temp_color" "$temp" "$NC"
        tput el
        printf "\n"
    done
}

# Function to get Docker stats
get_docker_stats() {
    local num_core_lines
    num_core_lines=$(get_system_stats | grep -c "Per-Core")
    local nvidia_gpus=$(nvidia-smi --query-gpu=index --format=csv,noheader | wc -l)
    local docker_line_start=$((11 + num_core_lines + nvidia_gpus))
    
    tput cup $docker_line_start 0
    printf -- "--- docker stats (sorted by CPU) ---"
    tput el
    printf "\n"

    local header_line=$((docker_line_start + 1))
    tput cup $header_line 0
    printf "%-25.25s %-15.15s %-18s %s" "NAME" "CONTAINER ID" "CPU %" "MEM USAGE"
    tput el
    printf "\n"

    docker stats --no-stream --format "{{.Name}},{{.ID}},{{.CPUPerc}},{{.MemUsage}}" | \
    sort -t ',' -k3 -hr | \
    while IFS=, read -r name id cpu_perc mem_usage; do
        local cpu_val=${cpu_perc%%%}
        local color
        if (( $(echo "$cpu_val < 0.25" | bc -l) )); then
            color=$GREEN
        elif (( $(echo "$cpu_val < 0.75" | bc -l) )); then
            color=$YELLOW
        else
            color=$RED
        fi
        local colored_cpu="${color}${cpu_perc}${NC}"

        local mem_value=$(echo "$mem_usage" | awk '{print $1}' | sed -E 's/([0-9.]+)(.*)/\1/')
        local mem_unit=$(echo "$mem_usage" | awk '{print $1}' | sed -E 's/([0-9.]+)(.*)/\2/')
        
        local mem_value_formatted=$(printf "%.1f" "$mem_value")

        local mem_in_mib
        if [[ "$mem_unit" == "GiB" ]]; then
            mem_in_mib=$(echo "$mem_value * 1024" | bc)
        elif [[ "$mem_unit" == "KiB" ]]; then
            mem_in_mib=$(echo "$mem_value / 1024" | bc)
        else # Assuming MiB
            mem_in_mib=$mem_value
        fi
        
        local mem_in_mib_int=${mem_in_mib%.*}
        local mem_color
        if (( mem_in_mib_int < 1024 )); then
            mem_color=$GREEN
        elif (( mem_in_mib_int < 5120 )); then
            mem_color=$YELLOW
        else
            mem_color=$RED
        fi

        local colored_mem="${mem_color}${mem_value_formatted} ${mem_unit}${NC}"
        
        printf "%-25.25s %-15.15s %-25b %b" "$name" "$id" "$colored_cpu" "$colored_mem"

        tput el
        printf "\n"
    done
}

# Main function
main() {
    check_dependencies

    # Initial setup
    clear
    trap "tput cnorm; clear; exit" INT TERM # Restore cursor and clear on exit

    # Main loop
    while true; do
        # Hide the cursor
        tput civis
        
        # Position cursor at the top, but do not clear the whole screen to avoid flickering
        tput cup 0 0

        # Get and display stats
        get_system_stats
        get_nvidia_stats
        get_docker_stats

        # Refresh every 2 seconds
        sleep 2
    done
}

main
