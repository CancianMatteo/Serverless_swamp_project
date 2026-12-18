#!/usr/bin/env bash
# verify-edge.sh - Main entry point
# Verifies the edge node is correctly configured and healthy

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/verify-edge-functions.sh"

main() {
    echo "=== SERVERLESS SWAMP EDGE VERIFICATION ==="
    echo "Hostname: $(hostname)"
    echo "Date: $(date -u)"
    echo ""

    check_hardware_kernel
    check_container_runtime
    check_kubernetes
    check_nats_jetstream
    check_prometheus
    check_namespaces_quotas
    check_network_policies
    check_firewall
    check_time_sync
    check_resource_limits

    print_summary
}

main "$@"