#!/usr/bin/env bash
# measure-idle-baseline.sh
# Measures idle resource consumption for static vs serverless modes
# Outputs JSON and CSV for analysis

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
DATA_DIR="${PROJECT_ROOT}/data/baseline"
TIMESTAMP=$(date -u +"%Y%m%dT%H%M%SZ")
HOSTNAME=$(hostname)

mkdir -p "$DATA_DIR"

MODE="${1:-both}"  # static, serverless, or both
DURATION="${2:-1800}"  # 30 minutes in seconds
INTERVAL="${3:-10}"    # sampling interval in seconds

log() {
    echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] $*" >&2
}

collect_metrics() {
    local mode=$1
    local output_file=$2
    local start_time=$(date +%s)
    local end_time=$((start_time + DURATION))
    
    log "Starting $mode baseline measurement for ${DURATION}s (interval: ${INTERVAL}s)"
    
    # Write CSV header
    echo "timestamp,mode,hostname,cgroup_memory_bytes,node_mem_available_bytes,node_mem_total_bytes,cpu_seconds_total,container_count,pod_count" > "$output_file"
    
    while [ "$(date +%s)" -lt "$end_time" ]; do
        local ts=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
        
        # Collect cgroup memory for all containers
        local cgroup_mem=0
        if [ -d /sys/fs/cgroup ]; then
            # cgroups v2
            cgroup_mem=$(find /sys/fs/cgroup -name "memory.current" -exec cat {} \; 2>/dev/null | awk '{sum+=$1} END {print sum}')
            if [ -z "$cgroup_mem" ] || [ "$cgroup_mem" = "0" ]; then
                # cgroups v1 fallback
                cgroup_mem=$(find /sys/fs/cgroup -name "memory.usage_in_bytes" -exec cat {} \; 2>/dev/null | awk '{sum+=$1} END {print sum}')
            fi
        fi
        
        # Node memory
        local mem_available=$(cat /proc/meminfo | grep MemAvailable | awk '{print $2 * 1024}')
        local mem_total=$(cat /proc/meminfo | grep MemTotal | awk '{print $2 * 1024}')
        
        # CPU seconds from /proc/stat
        local cpu_total=$(grep '^cpu ' /proc/stat | awk '{sum=$2+$3+$4+$5+$6+$7+$8+$9+$10; print sum}')
        
        # Container/pod counts
        local container_count=$(k3s crictl ps -q 2>/dev/null | wc -l)
        local pod_count=$(k3s kubectl get pods --all-namespaces --no-headers 2>/dev/null | wc -l)
        
        echo "$ts,$mode,$HOSTNAME,$cgroup_mem,$mem_available,$mem_total,$cpu_total,$container_count,$pod_count" >> "$output_file"
        
        sleep "$INTERVAL"
    done
    
    log "Completed $mode baseline measurement"
}

# Main
if [ "$MODE" = "static" ] || [ "$MODE" = "both" ]; then
    log "=== STATIC MODE BASELINE ==="
    log "Ensure 1 replica of each decoy is running..."
    k3s kubectl scale deployment honeytrap-ssh honeytrap-redis honeytrap-http --replicas=1 -n honeypots 2>/dev/null || true
    sleep 30  # Wait for pods to be ready
    
    collect_metrics "static" "${DATA_DIR}/idle-static-${TIMESTAMP}.csv"
fi

if [ "$MODE" = "serverless" ] || [ "$MODE" = "both" ]; then
    log "=== SERVERLESS MODE BASELINE ==="
    log "Scale all decoys to zero..."
    k3s kubectl scale deployment honeytrap-ssh honeytrap-redis honeytrap-http --replicas=0 -n honeypots 2>/dev/null || true
    sleep 60  # Wait for scale-down and cooldown
    
    collect_metrics "serverless" "${DATA_DIR}/idle-serverless-${TIMESTAMP}.csv"
fi

# Generate summary
log "=== GENERATING SUMMARY ==="
python3 << EOF
import pandas as pd
import glob
import os

files = glob.glob("${DATA_DIR}/idle-*-${TIMESTAMP}.csv")
for f in files:
    df = pd.read_csv(f)
    mode = df['mode'].iloc[0]
    print(f"\n{mode.upper()} MODE SUMMARY:")
    print(f"  Samples: {len(df)}")
    print(f"  Cgroup memory: mean={df['cgroup_memory_bytes'].mean()/1024/1024:.1f}MiB, max={df['cgroup_memory_bytes'].max()/1024/1024:.1f}MiB")
    print(f"  Node mem available: mean={df['node_mem_available_bytes'].mean()/1024/1024:.1f}MiB, min={df['node_mem_available_bytes'].min()/1024/1024:.1f}MiB")
    print(f"  Container count: mean={df['container_count'].mean():.1f}, max={df['container_count'].max()}")
    print(f"  Pod count: mean={df['pod_count'].mean():.1f}, max={df['pod_count'].max()}")

if len(files) == 2:
    df_static = pd.read_csv([f for f in files if 'static' in f][0])
    df_serverless = pd.read_csv([f for f in files if 'serverless' in f][0])
    m_static = df_static['cgroup_memory_bytes'].mean()
    m_serverless = df_serverless['cgroup_memory_bytes'].mean()
    if m_static > 0:
        saving = 100 * (m_static - m_serverless) / m_static
        print(f"\nIDLE MEMORY SAVING: {saving:.1f}%")
        print(f"  Static: {m_static/1024/1024:.1f} MiB")
        print(f"  Serverless: {m_serverless/1024/1024:.1f} MiB")
EOF

log "Baseline measurement complete. Data saved to ${DATA_DIR}/"