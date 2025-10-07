# 🧪 EKS Autoscaling Test Suite

> **Mục đích:** Test aggressive HPA autoscaling từ 1 → 15 pods với logging đầy đủ

## 📁 Cấu trúc folder

```
test/
├── README.md                    # File này - hướng dẫn chạy test
├── AGGRESSIVE-SETUP.md          # Setup guide chi tiết
│
├── eks-cpu-cluster.yaml         # ✨ CLEAN - EKS cluster config
├── cpu-inference-app.yaml       # ✨ CLEAN - Deployment + Service
├── hpa-autoscaler.yaml          # ✨ CLEAN - HPA aggressive
│
├── auto-logger.sh               # Script logging metrics mỗi 5s
├── load-test-cpu.sh             # Script load test
├── run-full-test.sh             # Master script - chạy tất cả
│
└── [output folders]             # Generated khi test
    ├── full-test-YYYYMMDD-HHMMSS/
    └── eks-logs-YYYYMMDD-HHMMSS/
```

> **📖 Muốn hiểu config?** Đọc annotated versions ở folder cha:
> - [../eks-cpu-cluster.annotated.yaml](../eks-cpu-cluster.annotated.yaml) - Giải thích chi tiết từng dòng
> - [../cpu-inference-app.annotated.yaml](../cpu-inference-app.annotated.yaml) - Giải thích chi tiết từng dòng
> - [../hpa-autoscaler.annotated.yaml](../hpa-autoscaler.annotated.yaml) - Giải thích chi tiết từng dòng

## 🚀 Quick Start

### Prerequisites
```bash
# Configure AWS credentials
aws configure

# Setup IAM (nếu chưa có - xem ../README.md)
```

### Run Test (Tất cả trong folder test/)

```bash
# Bước 1: Tạo cluster
eksctl create cluster -f eks-cpu-cluster.yaml
# (Mất 15-20 phút)

# Bước 2: Deploy app + HPA
kubectl apply -f cpu-inference-app.yaml
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml
kubectl apply -f hpa-autoscaler.yaml

# Bước 3: Đợi Load Balancer ready (2-3 phút)
kubectl get svc -n ml-demo --watch
# (Ctrl+C khi EXTERNAL-IP hiện)

# Bước 4: RUN FULL TEST
chmod +x *.sh
./run-full-test.sh

# Bước 5: CLEANUP (QUAN TRỌNG!)
eksctl delete cluster -f eks-cpu-cluster.yaml
```

## 📊 Output

Tất cả logs được lưu trong folder: `full-test-YYYYMMDD-HHMMSS/`

```
full-test-20250107-143022/
├── FINAL-REPORT.md          ← ĐỌC FILE NÀY TRƯỚC!
├── summary.log              ← Timeline scaling
├── scaling-events.log       ← HPA events
├── pods.log                 ← Pod status (5s intervals)
├── hpa.log                  ← HPA metrics (5s intervals)
├── resources.log            ← CPU/memory usage
├── nodes.log                ← Node status
├── load-test-results-*.txt  ← Load test metrics
├── initial-state.txt        ← State trước test
└── final-state.txt          ← State sau test
```

## ⚙️ Test Configuration

| Parameter | Value | Purpose |
|-----------|-------|---------|
| **Min Replicas** | 1 | Baseline |
| **Max Replicas** | 15 | Aggressive scale |
| **Target CPU** | 30% | Trigger scale sớm |
| **Pod CPU Requests** | 100m | High utilization % |
| **Scale Up Policy** | 200%/+5 pods every 10s | Rapid scaling |
| **Load Test Requests** | 5000 | Heavy load |
| **Concurrent Users** | 300 | Stress test |
| **Logging Interval** | 5s | Catch events fast |

## 📈 Expected Timeline

```
t=0s    → 1 pod (baseline)
t=10s   → 7 pods (first scale up)
t=20s   → 15 pods (MAX - aggressive!)
t=90s   → Load test complete
t=390s  → Scale down starts (after 5min stabilization)
t=600s  → Back to 1 pod
```

**Scale gap: 1 → 15 = 15x trong 20 giây!**

## 🧹 Cleanup

```bash
# Xóa namespace (pods, services, hpa)
kubectl delete namespace ml-demo

# Xóa cluster (từ folder cha)
cd ..
eksctl delete cluster -f eks-cpu-cluster.yaml
```

## 📚 Documentation

- **AGGRESSIVE-SETUP.md** - Setup chi tiết, troubleshooting
- **../SETUP-GUIDE.md** - EKS concepts, deep dive
- **../EKS_demo.md** - EKS overview (bài học chính)

## ⚠️ Important Notes

1. **Chi phí:** ~$0.19/hour, 1 test (10 phút) = ~$0.03
2. **Cluster:** Cần tạo từ folder cha trước
3. **Metrics Server:** Phải install trước khi test
4. **Load Balancer:** Đợi 2-3 phút provisioning
5. **Cleanup:** NHỚ xóa cluster sau khi test!

## 🔗 Quick Commands

```bash
# Check cluster
kubectl get nodes

# Check app deployed
kubectl get all -n ml-demo

# Check HPA metrics
kubectl get hpa -n ml-demo

# Manual load test
./load-test-cpu.sh

# Manual logging
./auto-logger.sh

# Full automated test
./run-full-test.sh
```

---

**✨ Tip:** Đọc file `AGGRESSIVE-SETUP.md` để hiểu chi tiết config và cách visualize kết quả!
