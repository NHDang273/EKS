# ⚡ EKS Aggressive Autoscaling - Quick Start Guide

> **Mục tiêu:** Demo aggressive scaling từ 1 → 15 pods với logging đầy đủ

## 🎯 Cấu hình Aggressive

### Thay đổi so với bản gốc:

| Tham số | Bản gốc | Aggressive | Lý do |
|---------|---------|------------|-------|
| **HPA Target CPU** | 50% | **30%** | Scale sớm hơn |
| **Max Replicas** | 5 | **15** | Scale gap lớn (1→15 = 15x) |
| **Pod CPU Requests** | 200m | **100m** | % utilization cao hơn |
| **Scale Up Policy** | 100%/+2 pods | **200%/+5 pods** | Scale nhanh hơn |
| **Scale Up Period** | 15s | **10s** | Check nhanh hơn |
| **Load Test Requests** | 2000 | **5000** | Stress nhiều hơn |
| **Concurrent Users** | 100 | **300** | Load cao hơn |
| **Logging Interval** | 10s | **5s** | Catch events nhanh |

## 🚀 Setup Nhanh (3 Bước)

### Bước 1: Tạo Cluster (15-20 phút)

```bash
# Setup IAM (chỉ làm 1 lần)
aws iam create-policy \
  --policy-name EKSFullAccess \
  --policy-document file://eks-iam-policy.json

aws iam attach-user-policy \
  --user-name YOUR_USERNAME \
  --policy-arn arn:aws:iam::YOUR_ACCOUNT_ID:policy/EKSFullAccess

# Tạo cluster
eksctl create cluster -f eks-cpu-cluster.yaml

# Verify
kubectl get nodes
```

### Bước 2: Deploy App + HPA (2-3 phút)

```bash
# Deploy application
kubectl apply -f cpu-inference-app.yaml

# Wait for Load Balancer (2-3 phút)
kubectl get svc -n ml-demo --watch
# Đợi đến khi EXTERNAL-IP hiển thị (không còn <pending>)

# Install Metrics Server
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml

# Deploy HPA
kubectl apply -f hpa-autoscaler.yaml

# Verify (đợi 1-2 phút để metrics populate)
kubectl get hpa -n ml-demo
# NAME      REFERENCE                  TARGETS   MINPODS   MAXPODS   REPLICAS
# cpu-hpa   Deployment/cpu-inference   10%/30%   1         15        1
```

### Bước 3: Run Full Test (5-10 phút)

```bash
# 1 lệnh duy nhất - tự động chạy tất cả + save logs!
chmod +x run-full-test.sh
./run-full-test.sh

# Script sẽ:
# ✓ Start auto-logger (background)
# ✓ Run load test (300 concurrent users, 5000 requests)
# ✓ Monitor scaling realtime (5s intervals)
# ✓ Wait for scale down (5 min)
# ✓ Generate comprehensive report
# ✓ Save all logs to full-test-YYYYMMDD-HHMMSS/
```

## 📊 Expected Behavior

### Timeline Dự Kiến:

```
t=0s      1 pod (CPU ~10%)
          [auto-logger starts]

t=5s      Load test starts (300 concurrent users)
          Pod CPU → 500m (500% of 100m request!)

t=10s     HPA check:
          - Current: 500% (500m / 100m request)
          - Target: 30%
          - Calculation: ceil[1 * (500/30)] = 17 → scale to 15 (maxReplicas)
          [RAPID SCALE: 1 → 15 pods trong 10 giây!]

t=20s     Pods creating (ContainerCreating)
          Auto-logger capturing every 5s

t=30-60s  Pods coming online
          Traffic distributed across 15 pods
          CPU per pod drops to ~30-50m (30-50% of 100m)

t=90s     Load test complete
          CPU drops to ~5-10m per pod (5-10%)

t=390s    Stabilization window complete (5 minutes)
          HPA starts scale down: 15 → 14 → 13 → ...

t=1200s   Back to 1 pod (minReplicas)
          [auto-logger stops, generates report]
```

## 📁 Output Files

Sau khi chạy `./run-full-test.sh`, tất cả logs được lưu trong folder:

```
full-test-20250107-143022/
├── FINAL-REPORT.md              # 📊 Main report - ĐỌC FILE NÀY TRƯỚC!
├── summary.log                  # Timeline tổng hợp
├── scaling-events.log           # HPA scaling events
├── pods.log                     # Pod status (every 5s)
├── hpa.log                      # HPA metrics (every 5s)
├── resources.log                # CPU/memory usage (every 5s)
├── nodes.log                    # Node status (every 5s)
├── load-test-results-*.txt      # Load test output
├── initial-state.txt            # State trước test
├── final-state.txt              # State sau test
└── logger-output.txt            # Auto-logger console output
```

### Đọc logs:

```bash
# Main report (Markdown formatted)
cat full-test-*/FINAL-REPORT.md

# Timeline scaling
cat full-test-*/summary.log | grep "HPA Replicas"

# HPA events
cat full-test-*/scaling-events.log

# Load test metrics
cat full-test-*/load-test-results-*.txt | grep "Requests per second\|Time per request"
```

## 🔍 Monitoring Realtime

### Terminal 1: Run test
```bash
./run-full-test.sh
```

### Terminal 2: Watch HPA
```bash
kubectl get hpa -n ml-demo --watch
```

### Terminal 3: Watch Pods
```bash
kubectl get pods -n ml-demo --watch
```

### Terminal 4: Watch Resources
```bash
watch -n 5 kubectl top pods -n ml-demo
```

## 📈 Verify Aggressive Scaling

### Check metrics sau test:

```bash
# Max replicas reached
grep "HPA Replicas=" full-test-*/summary.log | \
  awk -F'=' '{print $NF}' | cut -d',' -f1 | sort -n | tail -1
# Expected: 15

# Scale up events
grep "ScaledUp" full-test-*/scaling-events.log | wc -l
# Expected: 2-3 events (1→7→15 hoặc 1→5→10→15)

# Scale down events
grep "ScaledDown" full-test-*/scaling-events.log | wc -l
# Expected: ~14 events (15→1)

# Load test throughput
grep "Requests per second" full-test-*/load-test-results-*.txt
# Expected: 30-50 req/sec (phụ thuộc vào số pods)

# Average response time
grep "Time per request.*mean" full-test-*/load-test-results-*.txt
# Expected: 2000-4000ms (CPU-intensive workload)
```

## 🎨 Visualize Results

### Plot scaling timeline (Python):

```bash
# Tạo file plot.py
cat > plot.py << 'EOF'
import pandas as pd
import matplotlib.pyplot as plt
import sys

# Read summary.log
log_file = sys.argv[1] if len(sys.argv) > 1 else 'full-test-*/summary.log'

data = []
with open(log_file) as f:
    for line in f:
        if 'HPA Replicas=' in line:
            # Parse: [2025-01-07_14:30:22] ... HPA Replicas=5, Target=45%/30%
            parts = line.split()
            time = parts[0].strip('[]').split('_')[1]  # Extract time only
            replicas = int([p for p in parts if 'Replicas=' in p][0].split('=')[1].replace(',', ''))
            target = [p for p in parts if 'Target=' in p][0].split('=')[1]
            data.append({'time': time, 'replicas': replicas, 'target': target})

df = pd.DataFrame(data)
print(f"Data points: {len(df)}")
print(df.head())

# Plot
fig, ax = plt.subplots(figsize=(14, 7))
ax.plot(df['time'], df['replicas'], marker='o', linewidth=2, markersize=6)
ax.axhline(y=15, color='r', linestyle='--', label='Max Replicas (15)')
ax.axhline(y=1, color='g', linestyle='--', label='Min Replicas (1)')
ax.fill_between(range(len(df)), 1, 15, alpha=0.1)

ax.set_xlabel('Time', fontsize=12)
ax.set_ylabel('Number of Pods', fontsize=12)
ax.set_title('EKS HPA Aggressive Scaling Timeline (1 → 15 pods)', fontsize=14, fontweight='bold')
ax.legend(fontsize=10)
ax.grid(True, alpha=0.3)
plt.xticks(rotation=45)
plt.tight_layout()

output_file = 'scaling-timeline.png'
plt.savefig(output_file, dpi=150)
print(f"\n✓ Chart saved: {output_file}")
plt.show()
EOF

# Run
python3 plot.py full-test-*/summary.log
```

Output: `scaling-timeline.png` - Đồ thị timeline scaling từ 1 → 15 → 1 pods

## ⚠️ Troubleshooting

### Issue 1: Không scale lên 15 pods

**Kiểm tra:**
```bash
# 1. HPA có đang active không?
kubectl get hpa -n ml-demo
# TARGETS phải hiển thị CPU %, không phải <unknown>

# 2. Metrics Server hoạt động chưa?
kubectl top pods -n ml-demo
# Phải show CPU usage, không error

# 3. Load test có chạy không?
ps aux | grep load-test-cpu.sh
# Phải có process đang chạy

# 4. CPU có spike không?
kubectl top pods -n ml-demo
# CPU phải > 100m (> 100% of 100m request) để trigger scale
```

**Fix:**
```bash
# Restart metrics-server
kubectl rollout restart deployment metrics-server -n kube-system

# Re-run load test với more aggressive settings
# Edit load-test-cpu.sh: CONCURRENT_CONNECTIONS=500
```

### Issue 2: Pods Pending (không đủ node resources)

**Expected behavior:** t3.medium có ~1600m allocatable CPU, mỗi pod request 100m → fit ~16 pods

**Nếu pods Pending:**
```bash
# Check node capacity
kubectl describe node | grep -A 5 "Allocated resources"

# Option 1: Scale nodes manually
eksctl scale nodegroup --cluster=my-cpu-cluster --name=cpu-nodes --nodes=2

# Option 2: Install Cluster Autoscaler (xem SETUP-GUIDE.md)
```

### Issue 3: Load Balancer không accessible

```bash
# Check service
kubectl get svc -n ml-demo
# EXTERNAL-IP phải là hostname, không phải <pending>

# Test connectivity
LB_URL=$(kubectl get svc cpu-inference -n ml-demo -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
curl http://$LB_URL/health
# Should return: {"status":"healthy","device":"cpu"}

# Nếu fail, đợi thêm 2-3 phút để LB provision
```

## 🧹 Cleanup (QUAN TRỌNG!)

```bash
# Xóa toàn bộ cluster (tránh tốn tiền)
eksctl delete cluster -f eks-cpu-cluster.yaml

# Verify deleted
aws eks list-clusters --region ap-southeast-1
# Should return: {"clusters": []}

# Check EC2 instances terminated
aws ec2 describe-instances \
  --filters "Name=tag:alpha.eksctl.io/cluster-name,Values=my-cpu-cluster" \
  --query "Reservations[].Instances[].State.Name"
# Should return: ["terminated"] or []
```

**Chi phí:** ~$0.19/hour × test duration (5-10 minutes) = **~$0.03-0.05 per test**

## 📚 Tài liệu tham khảo

- Full setup guide: [SETUP-GUIDE.md](SETUP-GUIDE.md)
- HPA config chi tiết: [hpa-autoscaler.yaml](hpa-autoscaler.yaml)
- Deployment config: [cpu-inference-app.yaml](cpu-inference-app.yaml)
- Load test script: [load-test-cpu.sh](load-test-cpu.sh)
- Auto-logger script: [auto-logger.sh](auto-logger.sh)

## ✅ Success Checklist

- [ ] Cluster created (1 t3.medium node)
- [ ] App deployed và Load Balancer ready
- [ ] Metrics Server installed và working
- [ ] HPA showing CPU metrics (not <unknown>)
- [ ] `run-full-test.sh` executed successfully
- [ ] Logs saved to `full-test-YYYYMMDD-HHMMSS/`
- [ ] **FINAL-REPORT.md** generated và reviewed
- [ ] Observed scaling: 1 → 15 → 1 pods
- [ ] **Cluster deleted** (most important!)

---

🎉 **Chúc mừng!** Bạn đã thấy aggressive autoscaling hoạt động với scale gap 15x!

Đọc `full-test-*/FINAL-REPORT.md` để hiểu rõ timeline và metrics.
