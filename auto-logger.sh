#!/bin/bash
# ==============================================================================
# AUTO LOGGER - Tự động ghi logs cho EKS monitoring
# ==============================================================================
# Script này tự động thu thập metrics và logs mỗi 10 giây:
# - Pod status (Running, Pending, CrashLoopBackOff, etc.)
# - HPA metrics (current replicas, CPU utilization, desired replicas)
# - Resource usage (CPU, memory từ metrics-server)
# - Node status
#
# MỤC ĐÍCH:
# - Track autoscaling behavior theo thời gian
# - Debug issues (tại sao không scale? scale chậm?)
# - Tạo report sau khi test
# - So sánh actual vs expected behavior
#
# SỬ DỤNG:
#   chmod +x auto-logger.sh
#   ./auto-logger.sh
#   (Ctrl+C để stop)
#
# OUTPUT:
#   Tạo folder: eks-logs-20250107-143022/
#   ├── pods.log        # Pod status timeline
#   ├── hpa.log         # HPA metrics timeline
#   ├── resources.log   # CPU/memory usage timeline
#   └── nodes.log       # Node status timeline
# ==============================================================================

# ANSI colors cho terminal output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# ==============================================================================
# CONFIGURATION
# ==============================================================================
NAMESPACE="ml-demo"                                          # Kubernetes namespace
LOG_DIR="eks-logs-$(date +%Y%m%d-%H%M%S)"                  # Unique folder mỗi lần chạy
INTERVAL=5                                                   # Log interval (GIẢM 10s→5s để catch scaling nhanh)
SUMMARY_FILE="$LOG_DIR/summary.log"                        # File tổng hợp
SCALING_EVENTS_FILE="$LOG_DIR/scaling-events.log"          # File chỉ chứa scaling events

# Tạo log directory
mkdir -p "$LOG_DIR"

# Tạo summary header
{
    echo "================================================================================"
    echo "EKS AUTOSCALING TEST - DETAILED LOG SUMMARY"
    echo "================================================================================"
    echo "Start Time: $(date '+%Y-%m-%d %H:%M:%S')"
    echo "Namespace: $NAMESPACE"
    echo "Log Interval: ${INTERVAL}s"
    echo "================================================================================"
    echo ""
} > "$SUMMARY_FILE"
echo -e "${GREEN}[INFO]${NC} Log directory created: $LOG_DIR"
echo -e "${BLUE}[INFO]${NC} Logging every ${INTERVAL}s. Press Ctrl+C to stop."
echo ""

# ==============================================================================
# SIGNAL HANDLER - Cleanup khi Ctrl+C
# ==============================================================================
cleanup() {
    echo ""
    echo -e "${YELLOW}[INFO]${NC} Stopping logger..."
    echo -e "${GREEN}[INFO]${NC} Generating final summary..."

    # Tính toán statistics
    TOTAL_SNAPSHOTS=$(grep -c "^===" $LOG_DIR/pods.log 2>/dev/null || echo 0)
    MAX_PODS=$(grep -h "cpu-inference" $LOG_DIR/pods.log 2>/dev/null | wc -l | awk '{print int($1/'$TOTAL_SNAPSHOTS')}')

    # Extract scaling events
    kubectl get events -n "$NAMESPACE" --field-selector involvedObject.name=cpu-hpa \
        --sort-by='.lastTimestamp' 2>/dev/null > "$SCALING_EVENTS_FILE"

    # Append to summary
    {
        echo ""
        echo "================================================================================"
        echo "TEST COMPLETED - FINAL SUMMARY"
        echo "================================================================================"
        echo "End Time: $(date '+%Y-%m-%d %H:%M:%S')"
        echo "Total Snapshots: $TOTAL_SNAPSHOTS"
        echo "Max Pods Observed: $MAX_PODS"
        echo ""
        echo "--- Scaling Events ---"
        cat "$SCALING_EVENTS_FILE" 2>/dev/null || echo "No scaling events found"
        echo ""
        echo "--- Final HPA Status ---"
        kubectl get hpa -n "$NAMESPACE" 2>/dev/null
        echo ""
        echo "--- Final Pod Count ---"
        kubectl get pods -n "$NAMESPACE" --no-headers 2>/dev/null | wc -l
        echo ""
        echo "================================================================================"
        echo "LOG FILES:"
        echo "  - Summary:        $SUMMARY_FILE"
        echo "  - Pods:           $LOG_DIR/pods.log"
        echo "  - HPA:            $LOG_DIR/hpa.log"
        echo "  - Resources:      $LOG_DIR/resources.log"
        echo "  - Nodes:          $LOG_DIR/nodes.log"
        echo "  - Scaling Events: $SCALING_EVENTS_FILE"
        echo "================================================================================"
    } >> "$SUMMARY_FILE"

    echo -e "${GREEN}[INFO]${NC} Logs saved to: $LOG_DIR"
    echo ""
    echo "=== QUICK SUMMARY ==="
    cat "$SUMMARY_FILE" | grep -A 20 "TEST COMPLETED"
    exit 0
}

# Register cleanup function để chạy khi Ctrl+C
trap cleanup SIGINT SIGTERM

# ==============================================================================
# PRE-FLIGHT CHECKS
# ==============================================================================
echo -e "${BLUE}[CHECK]${NC} Verifying cluster connection..."

# Check kubectl configured
if ! kubectl cluster-info &> /dev/null; then
    echo -e "${RED}[ERROR]${NC} Cannot connect to cluster. Run:"
    echo "  aws eks update-kubeconfig --name my-cpu-cluster --region ap-southeast-1"
    exit 1
fi

# Check namespace exists
if ! kubectl get namespace "$NAMESPACE" &> /dev/null; then
    echo -e "${RED}[ERROR]${NC} Namespace '$NAMESPACE' not found. Run:"
    echo "  kubectl create namespace $NAMESPACE"
    exit 1
fi

# Check metrics-server installed
if ! kubectl top nodes &> /dev/null; then
    echo -e "${YELLOW}[WARNING]${NC} Metrics server not responding. Resource usage logs will fail."
    echo "  Install: kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml"
fi

echo -e "${GREEN}[OK]${NC} Cluster connection verified"
echo ""

# ==============================================================================
# LOGGING LOOP
# ==============================================================================
ITERATION=0

while true; do
    ITERATION=$((ITERATION + 1))
    TIMESTAMP=$(date +%Y-%m-%d_%H:%M:%S)

    echo -e "${BLUE}[${TIMESTAMP}]${NC} Logging iteration #${ITERATION}..."

    # --------------------------------------------------------------------------
    # 1. LOG PODS
    # --------------------------------------------------------------------------
    # Thông tin: pod name, status, node, IP, restarts, age
    {
        echo "=== $TIMESTAMP ==="
        kubectl get pods -n "$NAMESPACE" -o wide 2>&1
        echo ""
    } >> "$LOG_DIR/pods.log"

    # Giải thích output:
    # NAME                             READY   STATUS    RESTARTS   AGE     IP           NODE
    # cpu-inference-78d4f9c8b5-abcde   1/1     Running   0          2m15s   192.168.1.5  ip-192-168-1-100
    #                                  ^       ^         ^          ^       ^            ^
    #                                  |       |         |          |       |            |
    #                               ready  running   crashes  uptime  pod IP    worker node
    #
    # Status values:
    # - Pending: chờ schedule (không đủ resources trên nodes)
    # - ContainerCreating: pulling image, starting container
    # - Running: healthy
    # - CrashLoopBackOff: container crash liên tục, exponential backoff
    # - Error: container exit code != 0
    # - ImagePullBackOff: không pull được image (wrong name, private repo)
    # - Terminating: đang xóa pod (graceful shutdown)

    # --------------------------------------------------------------------------
    # 2. LOG HPA
    # --------------------------------------------------------------------------
    # Thông tin: target ref, current/target metrics, min/max/current replicas
    {
        echo "=== $TIMESTAMP ==="
        kubectl get hpa -n "$NAMESPACE" 2>&1
        echo ""

        # Detailed HPA info (conditions, events)
        echo "--- HPA Details ---"
        kubectl describe hpa -n "$NAMESPACE" 2>&1 | grep -A 10 "Conditions:\|Events:"
        echo ""
    } >> "$LOG_DIR/hpa.log"

    # Giải thích output:
    # NAME      REFERENCE                  TARGETS   MINPODS   MAXPODS   REPLICAS   AGE
    # cpu-hpa   Deployment/cpu-inference   45%/50%   1         5         2          10m
    #                                      ^     ^
    #                                      |     |
    #                                   current target
    #
    # TARGETS explained:
    # - 45%/50%: current CPU 45%, target 50% → NO SCALE (within tolerance)
    # - 80%/50%: current CPU 80%, target 50% → SCALE UP
    # - 20%/50%: current CPU 20%, target 50% → SCALE DOWN (after stabilization window)
    # - <unknown>/50%: metrics not available yet (wait 1-2 min)
    #
    # REPLICAS:
    # - REPLICAS = current pods running
    # - Compare with TARGETS để predict next scale action

    # --------------------------------------------------------------------------
    # 3. LOG RESOURCE USAGE
    # --------------------------------------------------------------------------
    # Thông tin: CPU, memory usage per pod (từ metrics-server)
    {
        echo "=== $TIMESTAMP ==="
        kubectl top pods -n "$NAMESPACE" 2>&1
        echo ""

        # Node-level resources
        echo "--- Node Resources ---"
        kubectl top nodes 2>&1
        echo ""
    } >> "$LOG_DIR/resources.log"

    # Giải thích output:
    # NAME                             CPU(cores)   MEMORY(bytes)
    # cpu-inference-78d4f9c8b5-abcde   180m         250Mi
    #                                  ^            ^
    #                                  |            |
    #                              0.18 CPU      250 MiB RAM
    #
    # So sánh với requests/limits:
    # - requests: 200m CPU, 256Mi memory
    # - current:  180m CPU, 250Mi memory
    # - utilization: 180/200 = 90% CPU (sẽ trigger scale up!)
    #
    # Node resources:
    # NAME                          CPU(cores)   CPU%   MEMORY(bytes)   MEMORY%
    # ip-192-168-1-100.ec2.internal 800m         40%    2048Mi          51%
    #                               ^            ^
    #                               |            |
    #                         total used    % of capacity
    # t3.medium: 2000m CPU, 4096Mi memory
    # → Còn 1200m CPU, 2048Mi memory available

    # --------------------------------------------------------------------------
    # 4. LOG NODES
    # --------------------------------------------------------------------------
    # Thông tin: node status, roles, age, version
    {
        echo "=== $TIMESTAMP ==="
        kubectl get nodes -o wide 2>&1
        echo ""

        # Node conditions (Ready, DiskPressure, MemoryPressure, etc.)
        echo "--- Node Conditions ---"
        kubectl describe nodes 2>&1 | grep -A 5 "Conditions:\|Allocated resources:"
        echo ""
    } >> "$LOG_DIR/nodes.log"

    # Giải thích output:
    # NAME                          STATUS   ROLES    AGE   VERSION
    # ip-192-168-1-100.ec2.internal Ready    <none>   15m   v1.30.0-eks-123456
    #                               ^
    #                               |
    #                          Ready = healthy
    #
    # STATUS values:
    # - Ready: node healthy, accepting pods
    # - NotReady: kubelet not responding (network issue, crashed)
    # - SchedulingDisabled: cordoned (kubectl cordon)
    #
    # Allocated resources:
    # - Shows total requests vs capacity
    # - If requests > capacity → pods Pending (trigger Cluster Autoscaler)

    # --------------------------------------------------------------------------
    # 5. CONSOLE OUTPUT - Summary
    # --------------------------------------------------------------------------
    # Print summary to console (không vào log files)
    POD_COUNT=$(kubectl get pods -n "$NAMESPACE" --no-headers 2>/dev/null | wc -l)
    RUNNING_COUNT=$(kubectl get pods -n "$NAMESPACE" --no-headers 2>/dev/null | grep -c Running)

    echo -e "  ${GREEN}✓${NC} Pods: $RUNNING_COUNT/$POD_COUNT running"

    # HPA current replicas
    if kubectl get hpa -n "$NAMESPACE" &> /dev/null; then
        HPA_REPLICAS=$(kubectl get hpa -n "$NAMESPACE" --no-headers 2>/dev/null | awk '{print $6}')
        HPA_TARGET=$(kubectl get hpa -n "$NAMESPACE" --no-headers 2>/dev/null | awk '{print $4}')
        echo -e "  ${GREEN}✓${NC} HPA: $HPA_REPLICAS replicas, target: $HPA_TARGET"

        # Ghi vào summary file
        {
            echo "[$TIMESTAMP] Iteration #$ITERATION: Pods=$POD_COUNT, Running=$RUNNING_COUNT, HPA Replicas=$HPA_REPLICAS, Target=$HPA_TARGET"
        } >> "$SUMMARY_FILE"
    fi

    echo ""

    # --------------------------------------------------------------------------
    # Wait before next iteration
    # --------------------------------------------------------------------------
    sleep "$INTERVAL"
done

# ==============================================================================
# POST-PROCESSING (Optional)
# ==============================================================================
# Sau khi stop script, có thể analyze logs:
#
# 1. Extract HPA timeline:
#    grep "cpu-hpa" eks-logs-*/hpa.log | awk '{print $1, $7}'
#    Output: timestamp + replicas
#
# 2. Extract CPU metrics timeline:
#    grep "cpu-inference" eks-logs-*/resources.log | awk '{print $1, $2}'
#    Output: timestamp + CPU usage
#
# 3. Count scale events:
#    grep "ScaledUp\|ScaledDown" eks-logs-*/hpa.log | wc -l
#
# 4. Find max replicas:
#    grep "cpu-hpa" eks-logs-*/hpa.log | awk '{print $7}' | sort -n | tail -1
#
# 5. Calculate average CPU:
#    grep "cpu-inference" eks-logs-*/resources.log | awk '{sum+=$2; count++} END {print sum/count}'
#
# ==============================================================================
# VISUALIZATION (Advanced)
# ==============================================================================
# Convert logs to CSV và plot với Python:
#
# import pandas as pd
# import matplotlib.pyplot as plt
#
# # Parse HPA log
# data = []
# with open('eks-logs-xxx/hpa.log') as f:
#     for line in f:
#         if 'cpu-hpa' in line:
#             parts = line.split()
#             timestamp = parts[1]
#             replicas = int(parts[6])
#             data.append({'time': timestamp, 'replicas': replicas})
#
# df = pd.DataFrame(data)
# df.plot(x='time', y='replicas', kind='line')
# plt.title('HPA Scaling Timeline')
# plt.xlabel('Time')
# plt.ylabel('Replicas')
# plt.savefig('hpa-timeline.png')
#
# ==============================================================================
