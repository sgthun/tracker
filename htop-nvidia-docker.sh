#!/bin/bash

# Function to check if a command is available
command_exists() {
    command -v "$1" &> /dev/null
}

# Check which tools are available
HAS_MPSTAT=$(command_exists mpstat && echo "1" || echo "0")
HAS_NVIDIA=$(command_exists nvidia-smi && echo "1" || echo "0")
HAS_DOCKER=$(command_exists docker && echo "1" || echo "0")
HAS_KUBECTL=$(command_exists kubectl && [[ -f ~/.kube/config ]] && echo "1" || echo "0")

# Colors
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

# Track line counts for proper clearing
PREV_TOTAL_LINES=0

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
    local current_line=$1
    local lines_used=0

    # CPU usage
    local cpu_usage=$(top -bn1 | grep "Cpu(s)" | sed "s/.*, *\([0-9.]*\)%* id.*/\1/" | awk '{print 100 - $1}')

    # Per-core CPU usage
    if [[ "$HAS_MPSTAT" == "1" ]]; then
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
    fi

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

    tput cup $current_line 0
    printf "CPU Usage : %-55s" "$(draw_bar "${cpu_usage%.*}")"
    tput el
    printf "\n"
    ((lines_used++))

    if [[ "$HAS_MPSTAT" == "1" ]]; then
        printf "Cores     : [ %b ]" "$core_usages"
        tput el
        printf "\n"
        ((lines_used++))
    fi

    printf "Mem Usage : %-55s (%.1f GiB / %.1f GiB)" "$(draw_bar "$mem_percent")" "$mem_used_gb" "$mem_total_gb"
    tput el
    printf "\n"
    ((lines_used++))

    printf "Res Mem   : %-55s (%.1f GiB)" "$(draw_bar "$resident_mem_percent")" "$resident_mem_gb"
    tput el
    printf "\n"
    ((lines_used++))

    echo "$lines_used"
}

# Function to get NVIDIA stats
get_nvidia_stats() {
    local current_line=$1
    local lines_used=0

    if [[ "$HAS_NVIDIA" != "1" ]]; then
        echo "0"
        return
    fi

    tput cup $current_line 0
    printf -- "--- nvidia-smi ---"
    tput el
    printf "\n"
    ((lines_used++))

    nvidia-smi --query-gpu=index,name,utilization.gpu,memory.used,memory.total,temperature.gpu --format=csv,noheader,nounits 2>/dev/null | while IFS=, read -r index name gpu_util mem_used mem_total temp; do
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
        ((lines_used++))

        printf "  GPU Usage  : %-55s" "$(draw_bar "${gpu_util// }")"
        tput el
        printf "\n"
        ((lines_used++))

        printf "  VRAM Usage : %-55s (%.1f GiB / %.1f GiB)" "$(draw_bar "$mem_percent")" "$mem_used_gb" "$mem_total_gb"
        tput el
        printf "\n"
        ((lines_used++))

        printf "  Temp       : %b%sC%b" "$temp_color" "$temp" "$NC"
        tput el
        printf "\n"
        ((lines_used++))
    done

    # Count GPU lines (header + 4 lines per GPU)
    local gpu_count=$(nvidia-smi --query-gpu=index --format=csv,noheader 2>/dev/null | wc -l)
    lines_used=$((1 + gpu_count * 4))

    echo "$lines_used"
}

# Function to get Docker stats
get_docker_stats() {
    local current_line=$1
    local lines_used=0

    if [[ "$HAS_DOCKER" != "1" ]]; then
        echo "0"
        return
    fi

    tput cup $current_line 0
    printf -- "--- docker stats (sorted by CPU) ---"
    tput el
    printf "\n"
    ((lines_used++))

    tput cup $((current_line + lines_used)) 0
    printf "%-25.25s %-15.15s %-18s %s" "NAME" "CONTAINER ID" "CPU %" "MEM USAGE"
    tput el
    printf "\n"
    ((lines_used++))

    # Count containers and store output
    local container_data=$(docker stats --no-stream --format "{{.Name}},{{.ID}},{{.CPUPerc}},{{.MemUsage}}" 2>/dev/null | sort -t ',' -k3 -hr)
    local container_count=$(echo "$container_data" | grep -c "^" || echo "0")

    echo "$container_data" | while IFS=, read -r name id cpu_perc mem_usage; do
        [[ -z "$name" ]] && continue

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

    lines_used=$((2 + container_count))
    echo "$lines_used"
}

# Function to get Kubernetes stats
get_kubectl_stats() {
    local current_line=$1
    local lines_used=0

    if [[ "$HAS_KUBECTL" != "1" ]]; then
        echo "0"
        return
    fi

    tput cup $current_line 0
    printf -- "--- kubectl top ---"
    tput el
    printf "\n"
    ((lines_used++))

    # Get top nodes
    tput cup $((current_line + lines_used)) 0
    printf "NODES:"
    tput el
    printf "\n"
    ((lines_used++))

    local node_data=$(kubectl top nodes --no-headers 2>/dev/null)
    local node_count=0

    if [[ -n "$node_data" ]]; then
        echo "$node_data" | while read -r node cpu cpu_unit mem mem_unit cpu_percent mem_percent; do
            # Parse CPU usage
            local cpu_val="${cpu%m}"
            if [[ "$cpu" == *"m" ]]; then
                cpu_val=$(echo "scale=2; $cpu_val / 10" | bc)
                cpu="${cpu_val}%"
            fi

            # Color code CPU
            local cpu_color=$GREEN
            if [[ "$cpu_percent" ]]; then
                local cpu_pct=${cpu_percent%\%}
                if (( cpu_pct >= 75 )); then
                    cpu_color=$RED
                elif (( cpu_pct >= 25 )); then
                    cpu_color=$YELLOW
                fi
            fi

            # Color code memory
            local mem_color=$GREEN
            if [[ "$mem_percent" ]]; then
                local mem_pct=${mem_percent%\%}
                if (( mem_pct >= 75 )); then
                    mem_color=$RED
                elif (( mem_pct >= 25 )); then
                    mem_color=$YELLOW
                fi
            fi

            printf "  %-30s CPU: %b%-15s%b MEM: %b%-15s%b" "$node" "$cpu_color" "$cpu" "$NC" "$mem_color" "$mem" "$NC"
            tput el
            printf "\n"
            ((node_count++))
        done
    fi

    lines_used=$((lines_used + node_count))

    # Get top pods
    tput cup $((current_line + lines_used)) 0
    printf "PODS (top 10 by CPU):"
    tput el
    printf "\n"
    ((lines_used++))

    local pod_data=$(kubectl top pods --all-namespaces --no-headers 2>/dev/null | sort -k3 -hr | head -10)
    local pod_count=0

    if [[ -n "$pod_data" ]]; then
        echo "$pod_data" | while read -r namespace pod cpu mem; do
            # Parse CPU value
            local cpu_val="${cpu%m}"
            local cpu_display="$cpu"

            # Color code based on CPU usage (in millicores)
            local cpu_color=$GREEN
            if [[ "$cpu" == *"m" ]]; then
                if (( cpu_val >= 500 )); then
                    cpu_color=$RED
                elif (( cpu_val >= 100 )); then
                    cpu_color=$YELLOW
                fi
            else
                # Whole cores
                cpu_color=$RED
            fi

            # Parse memory value
            local mem_val="${mem%Mi}"
            local mem_color=$GREEN
            if [[ "$mem" == *"Gi" ]]; then
                mem_color=$RED
            elif [[ "$mem" == *"Mi" ]]; then
                if (( mem_val >= 1024 )); then
                    mem_color=$RED
                elif (( mem_val >= 512 )); then
                    mem_color=$YELLOW
                fi
            fi

            printf "  %-20.20s %-40.40s %b%-10s%b %b%-10s%b" "$namespace" "$pod" "$cpu_color" "$cpu" "$NC" "$mem_color" "$mem" "$NC"
            tput el
            printf "\n"
            ((pod_count++))
        done
    fi

    lines_used=$((lines_used + pod_count))

    if [[ $node_count -eq 0 ]] && [[ $pod_count -eq 0 ]]; then
        tput cup $((current_line + lines_used)) 0
        printf "  (no data available)"
        tput el
        printf "\n"
        ((lines_used++))
    fi

    echo "$lines_used"
}

# Function to clear remaining lines from previous render
clear_remaining_lines() {
    local current_line=$1
    local prev_total=$2

    # Clear any remaining lines from the previous render
    while (( current_line < prev_total )); do
        tput cup $current_line 0
        tput el
        ((current_line++))
    done
}

# Main function
main() {
    # Initial setup
    clear
    trap "tput cnorm; clear; exit" INT TERM # Restore cursor and clear on exit

    # Main loop
    while true; do
        # Hide the cursor
        tput civis

        # Position cursor at the top
        tput cup 0 0
        printf "=== System Monitor ==="
        tput el
        printf "\n"

        local current_line=1
        local total_lines=1

        # Get and display stats for each available section
        local system_lines=$(get_system_stats $current_line)
        current_line=$((current_line + system_lines))
        total_lines=$((total_lines + system_lines))

        if [[ "$HAS_NVIDIA" == "1" ]]; then
            local nvidia_lines=$(get_nvidia_stats $current_line)
            current_line=$((current_line + nvidia_lines))
            total_lines=$((total_lines + nvidia_lines))
        fi

        if [[ "$HAS_DOCKER" == "1" ]]; then
            local docker_lines=$(get_docker_stats $current_line)
            current_line=$((current_line + docker_lines))
            total_lines=$((total_lines + docker_lines))
        fi

        if [[ "$HAS_KUBECTL" == "1" ]]; then
            local kubectl_lines=$(get_kubectl_stats $current_line)
            current_line=$((current_line + kubectl_lines))
            total_lines=$((total_lines + kubectl_lines))
        fi

        # Clear any stale lines from previous render
        clear_remaining_lines $current_line $PREV_TOTAL_LINES

        # Update previous total for next iteration
        PREV_TOTAL_LINES=$total_lines

        # Refresh every 2 seconds
        sleep 2
    done
}

main
