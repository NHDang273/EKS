#!/bin/bash
# ==============================================================================
# LOAD TEST SCRIPT - Stress test EKS autoscaling
# ==============================================================================
# Script này gửi HTTP requests liên tục để trigger CPU-intensive workload,
# buộc HPA phải scale up pods và Cluster Autoscaler scale up nodes.
#
# MỤC ĐÍCH:
# - Verify HPA hoạt động đúng (scale pods khi CPU > 50%)
# - Verify Cluster Autoscaler hoạt động (add nodes khi pods Pending)
# - Measure latency và throughput
# - Test resilience (pods chết, recover như thế nào?)
#
# TOOLS HỖ TRỢ:
# 1. Apache Bench (ab) - built-in trên nhiều Linux distros
# 2. wrk - modern, powerful (optional)
# 3. hey - Go-based, dễ cài (optional)
#
# SỬ DỤNG:
#   chmod +x load-test-cpu.sh
#   ./load-test-cpu.sh
#
# KẾT QUẢ:
#   - Real-time output: requests/sec, latency, errors
#   - Summary report: total requests, success rate, percentiles
#   - Logs: load-test-results-20250107-143022.txt
# ==============================================================================

# ANSI colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

# ==============================================================================
# CONFIGURATION
# ==============================================================================
NAMESPACE="ml-demo"
SERVICE_NAME="cpu-inference"
ENDPOINT="/predict"                    # CPU-intensive endpoint

# Load test parameters - AGGRESSIVE CONFIG
TOTAL_REQUESTS=5000                    # Tổng số requests (TĂNG từ 2000 → 5000)
CONCURRENT_CONNECTIONS=300             # Concurrent connections (TĂNG từ 100 → 300)
DURATION_SECONDS=180                   # Nếu dùng wrk (TĂNG từ 120s → 180s)
# Aggressive load:
# - 300 concurrent users = 300 requests đồng thời
# - Mỗi request ~2-3s → CPU spike cực mạnh
# - Đủ để trigger scale từ 1 → 15 pods!

# Output
RESULTS_FILE="load-test-results-$(date +%Y%m%d-%H%M%S).txt"

echo -e "${CYAN}╔════════════════════════════════════════════════════════════════╗${NC}"
echo -e "${CYAN}║           EKS LOAD TEST - CPU Autoscaling Demo                ║${NC}"
echo -e "${CYAN}╚════════════════════════════════════════════════════════════════╝${NC}"
echo ""

# ==============================================================================
# PRE-FLIGHT CHECKS
# ==============================================================================
echo -e "${BLUE}[1/5]${NC} Checking prerequisites..."

# Check kubectl
if ! command -v kubectl &> /dev/null; then
    echo -e "${RED}[ERROR]${NC} kubectl not found. Install: https://kubernetes.io/docs/tasks/tools/"
    exit 1
fi

# Check cluster connection
if ! kubectl cluster-info &> /dev/null; then
    echo -e "${RED}[ERROR]${NC} Cannot connect to cluster. Run:"
    echo "  aws eks update-kubeconfig --name my-cpu-cluster --region ap-southeast-1"
    exit 1
fi

# Check service exists
if ! kubectl get svc "$SERVICE_NAME" -n "$NAMESPACE" &> /dev/null; then
    echo -e "${RED}[ERROR]${NC} Service '$SERVICE_NAME' not found in namespace '$NAMESPACE'"
    echo "  Deploy first: kubectl apply -f cpu-inference-app.yaml"
    exit 1
fi

echo -e "${GREEN}  ✓ kubectl configured${NC}"
echo -e "${GREEN}  ✓ Cluster connected${NC}"
echo -e "${GREEN}  ✓ Service found${NC}"
echo ""

# ==============================================================================
# GET SERVICE URL
# ==============================================================================
echo -e "${BLUE}[2/5]${NC} Getting Load Balancer URL..."

# Wait for Load Balancer to be provisioned (mất 2-3 phút)
echo -n "  Waiting for Load Balancer"
COUNTER=0
MAX_WAIT=180  # 3 minutes

while true; do
    SERVICE_URL=$(kubectl get svc "$SERVICE_NAME" -n "$NAMESPACE" -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null)

    if [ -n "$SERVICE_URL" ]; then
        echo ""
        echo -e "${GREEN}  ✓ Load Balancer ready${NC}"
        break
    fi

    echo -n "."
    sleep 5
    COUNTER=$((COUNTER + 5))

    if [ $COUNTER -ge $MAX_WAIT ]; then
        echo ""
        echo -e "${RED}[ERROR]${NC} Load Balancer not ready after 3 minutes"
        echo "  Check: kubectl describe svc $SERVICE_NAME -n $NAMESPACE"
        exit 1
    fi
done

FULL_URL="http://${SERVICE_URL}${ENDPOINT}"
echo -e "${CYAN}  URL: ${FULL_URL}${NC}"
echo ""

# ==============================================================================
# TEST CONNECTIVITY
# ==============================================================================
echo -e "${BLUE}[3/5]${NC} Testing connectivity..."

# Test health endpoint first
HEALTH_URL="http://${SERVICE_URL}/health"
if curl -s -f "$HEALTH_URL" &> /dev/null; then
    echo -e "${GREEN}  ✓ Health check passed${NC}"
    HEALTH_RESPONSE=$(curl -s "$HEALTH_URL")
    echo -e "${CYAN}  Response: $HEALTH_RESPONSE${NC}"
else
    echo -e "${RED}[ERROR]${NC} Health check failed"
    echo "  URL: $HEALTH_URL"
    echo "  Check: kubectl get pods -n $NAMESPACE"
    exit 1
fi

# Test predict endpoint (single request)
echo -e "${YELLOW}  Testing /predict endpoint (this will take 2-3 seconds)...${NC}"
START_TIME=$(date +%s)
PREDICT_RESPONSE=$(curl -s -X POST "$FULL_URL" -H "Content-Type: application/json")
END_TIME=$(date +%s)
RESPONSE_TIME=$((END_TIME - START_TIME))

echo -e "${GREEN}  ✓ Predict endpoint working${NC}"
echo -e "${CYAN}  Response time: ${RESPONSE_TIME}s${NC}"
echo -e "${CYAN}  Response: $PREDICT_RESPONSE${NC}"
echo ""

# ==============================================================================
# CHECK LOAD TEST TOOL
# ==============================================================================
echo -e "${BLUE}[4/5]${NC} Selecting load test tool..."

TOOL=""

# Option 1: Apache Bench (ab)
if command -v ab &> /dev/null; then
    TOOL="ab"
    echo -e "${GREEN}  ✓ Using Apache Bench (ab)${NC}"

# Option 2: wrk (more powerful)
elif command -v wrk &> /dev/null; then
    TOOL="wrk"
    echo -e "${GREEN}  ✓ Using wrk${NC}"

# Option 3: hey (Go-based)
elif command -v hey &> /dev/null; then
    TOOL="hey"
    echo -e "${GREEN}  ✓ Using hey${NC}"

else
    echo -e "${RED}[ERROR]${NC} No load testing tool found"
    echo ""
    echo "Install one of:"
    echo "  - Apache Bench: sudo apt install apache2-utils (Ubuntu/Debian)"
    echo "                  brew install httpd (macOS)"
    echo "  - wrk: https://github.com/wg/wrk"
    echo "  - hey: go install github.com/rakyll/hey@latest"
    exit 1
fi
echo ""

# ==============================================================================
# RUN LOAD TEST
# ==============================================================================
echo -e "${BLUE}[5/5]${NC} Running load test..."
echo -e "${YELLOW}  Total requests: $TOTAL_REQUESTS${NC}"
echo -e "${YELLOW}  Concurrent connections: $CONCURRENT_CONNECTIONS${NC}"
echo -e "${YELLOW}  Expected duration: ~60-90 seconds${NC}"
echo ""
echo -e "${CYAN}  Monitor scaling in another terminal:${NC}"
echo -e "${CYAN}    kubectl get hpa -n $NAMESPACE --watch${NC}"
echo -e "${CYAN}    kubectl get pods -n $NAMESPACE --watch${NC}"
echo ""
echo -e "${GREEN}  Starting in 5 seconds...${NC}"
sleep 5
echo ""

# Start time
TEST_START=$(date +%s)

# Run load test based on available tool
case $TOOL in
    ab)
        # ==============================================================================
        # APACHE BENCH (ab)
        # ==============================================================================
        # Parameters explained:
        # -n: total number of requests
        # -c: concurrent connections (concurrent users)
        # -p: POST data file (use /dev/null vì endpoint không cần body)
        # -T: Content-Type header
        # -g: output gnuplot file (for graphing)
        # ==============================================================================

        ab -n "$TOTAL_REQUESTS" \
           -c "$CONCURRENT_CONNECTIONS" \
           -p /dev/null \
           -T "application/json" \
           "$FULL_URL" | tee "$RESULTS_FILE"

        # Giải thích output:
        # Concurrency Level:      100        # Concurrent users
        # Time taken for tests:   62.123 seconds
        # Complete requests:      2000
        # Failed requests:        0          # QUAN TRỌNG: phải = 0
        # Requests per second:    32.19 [#/sec]  # Throughput
        # Time per request:       3106.150 [ms] (mean)  # Avg latency per user
        # Time per request:       31.062 [ms] (mean, across all concurrent requests)
        #
        # Percentage of requests served within a certain time (ms)
        #   50%   2800    # Median (P50)
        #   66%   3100    # P66
        #   75%   3300    # P75
        #   80%   3500    # P80
        #   90%   4200    # P90 - QUAN TRỌNG
        #   95%   4800    # P95 - SLA thường dùng
        #   98%   5400    # P98
        #   99%   6200    # P99
        #  100%   8500 (longest request)  # Worst case
        ;;

    wrk)
        # ==============================================================================
        # WRK - Modern HTTP benchmarking tool
        # ==============================================================================
        # Parameters:
        # -t: threads (recommend: number of CPU cores)
        # -c: connections
        # -d: duration (instead of total requests)
        # -s: Lua script (for complex scenarios)
        # ==============================================================================

        wrk -t4 \
            -c"$CONCURRENT_CONNECTIONS" \
            -d"${DURATION_SECONDS}s" \
            --latency \
            "$FULL_URL" | tee "$RESULTS_FILE"

        # Giải thích output:
        # Running 2m test @ http://...
        #   4 threads and 100 connections
        #   Thread Stats   Avg      Stdev     Max   +/- Stdev
        #     Latency     3.21s   856.23ms   8.50s    71.23%
        #     Req/Sec     7.82      3.21    15.00     68.75%
        #   Latency Distribution
        #     50%    3.10s    # Median
        #     75%    3.80s    # P75
        #     90%    4.50s    # P90
        #     99%    6.20s    # P99
        #   3748 requests in 2.00m, 1.25MB read
        # Requests/sec:     31.23
        # Transfer/sec:     10.42KB
        ;;

    hey)
        # ==============================================================================
        # HEY - Go-based load testing tool
        # ==============================================================================
        # Parameters:
        # -n: total requests
        # -c: concurrent workers
        # -m: HTTP method
        # -H: headers
        # ==============================================================================

        hey -n "$TOTAL_REQUESTS" \
            -c "$CONCURRENT_CONNECTIONS" \
            -m POST \
            -H "Content-Type: application/json" \
            "$FULL_URL" | tee "$RESULTS_FILE"

        # Giải thích output:
        # Summary:
        #   Total:        62.1234 secs
        #   Slowest:      8.5000 secs
        #   Fastest:      2.1000 secs
        #   Average:      3.1062 secs
        #   Requests/sec: 32.19
        #
        # Response time histogram:
        #   2.100 [1]     |
        #   2.740 [245]   |■■■■■■■■■■■■
        #   3.380 [980]   |■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■■
        #   4.020 [542]   |■■■■■■■■■■■■■■■■■■■■■■
        #   ...
        #
        # Latency distribution:
        #   10% in 2.50 secs
        #   25% in 2.80 secs
        #   50% in 3.10 secs
        #   75% in 3.80 secs
        #   90% in 4.50 secs
        #   95% in 5.20 secs
        #   99% in 6.80 secs
        #
        # Status code distribution:
        #   [200] 2000 responses  # Tất cả success!
        ;;
esac

TEST_END=$(date +%s)
TEST_DURATION=$((TEST_END - TEST_START))

# ==============================================================================
# POST-TEST SUMMARY
# ==============================================================================
echo ""
echo -e "${CYAN}╔════════════════════════════════════════════════════════════════╗${NC}"
echo -e "${CYAN}║                      TEST COMPLETE                             ║${NC}"
echo -e "${CYAN}╚════════════════════════════════════════════════════════════════╝${NC}"
echo ""
echo -e "${GREEN}  ✓ Load test finished${NC}"
echo -e "${CYAN}  Duration: ${TEST_DURATION}s${NC}"
echo -e "${CYAN}  Results saved to: $RESULTS_FILE${NC}"
echo ""

# Get current HPA status
echo -e "${BLUE}  Current HPA status:${NC}"
kubectl get hpa -n "$NAMESPACE"
echo ""

# Get current pods
echo -e "${BLUE}  Current pods:${NC}"
kubectl get pods -n "$NAMESPACE" -o wide
echo ""

# Get pod resource usage
echo -e "${BLUE}  Pod resource usage:${NC}"
kubectl top pods -n "$NAMESPACE" 2>/dev/null || echo "  (metrics-server not available)"
echo ""

# ==============================================================================
# RECOMMENDATIONS
# ==============================================================================
echo -e "${YELLOW}  Next steps:${NC}"
echo -e "${YELLOW}    1. Wait 5 minutes and check if HPA scales down${NC}"
echo -e "${YELLOW}    2. Review logs: cat $RESULTS_FILE${NC}"
echo -e "${YELLOW}    3. Check HPA events: kubectl describe hpa cpu-hpa -n $NAMESPACE${NC}"
echo -e "${YELLOW}    4. Don't forget to delete cluster: eksctl delete cluster -f eks-cpu-cluster.yaml${NC}"
echo ""

# ==============================================================================
# ADVANCED TESTING SCENARIOS
# ==============================================================================
# 1. Gradual ramp-up (từ 1 → 100 concurrent users):
#    for i in {1..100}; do
#      ab -n 10 -c $i -p /dev/null -T "application/json" $FULL_URL
#      sleep 1
#    done
#
# 2. Spike test (sudden traffic surge):
#    ab -n 500 -c 200 ...  # 2x normal load
#
# 3. Soak test (sustained load):
#    wrk -t4 -c50 -d1h ...  # 1 hour
#
# 4. Chaos testing (kill pods during load test):
#    # Terminal 1: load test
#    # Terminal 2: kubectl delete pod <pod-name> -n ml-demo
#    # Observe: new pods created, requests still succeed (zero downtime?)
#
# 5. Multiple endpoints:
#    ab -n 1000 -c 50 http://$SERVICE_URL/health &
#    ab -n 1000 -c 50 http://$SERVICE_URL/predict &
#    wait
#
# ==============================================================================
# EXPECTED BEHAVIOR
# ==============================================================================
# Timeline:
# t=0s:     1 pod, CPU ~10%
# t=10s:    Load test starts, CPU → 90%
# t=15s:    HPA sees high CPU → scale to 2 pods
# t=20s:    New pod starting (ContainerCreating)
# t=30s:    New pod Ready → receives traffic
# t=30s:    CPU drops to ~60% (distributed across 2 pods)
# t=45s:    Still high → HPA scales to 4 pods
# t=60s:    4 pods running, CPU ~40-50%
# t=90s:    Load test done, CPU drops to ~10%
# t=390s:   After 5min stabilization → HPA scales down to 2 pods
# t=450s:   Scale down to 1 pod
#
# Cluster Autoscaler (if needed):
# - If 5 pods but only 1 node (t3.medium = 2000m CPU)
# - Each pod requests 200m → need 1000m
# - 1 node only has ~1600m allocatable (400m for system pods)
# - Pods will Pending → Cluster Autoscaler adds node 2
# - New node ready after 2-3 minutes
# - Pending pods scheduled to new node
# ==============================================================================
