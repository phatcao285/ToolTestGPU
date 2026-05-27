# GPU Test Tool 🔥

Công cụ CLI hoàn chỉnh để **scan, monitor, stress-test & benchmark GPU** trên Ubuntu Server.

Hỗ trợ **NVIDIA CUDA**, **AMD ROCm**, và **Intel Arc/UHD** — chạy được trên server headless (không cần GUI).

---

## 🚀 Quick Start (Ubuntu Server CLI)

**Cách 1 — Dùng git:**
```bash
git clone https://github.com/phatcao285/ToolTestGPU.git
cd ToolTestGPU
sudo bash gpu-test.sh
```

**Cách 2 — Không cần git, tải trực tiếp bằng `wget`:**
```bash
wget https://raw.githubusercontent.com/phatcao285/ToolTestGPU/main/gpu-test.sh
sudo bash gpu-test.sh
```

**Cách 3 — Dùng `curl`:**
```bash
curl -O https://raw.githubusercontent.com/phatcao285/ToolTestGPU/main/gpu-test.sh
sudo bash gpu-test.sh
```

> Chỉ cần 1 file `gpu-test.sh`, không cần cài thêm gì — tool sẽ tự kiểm tra và đề xuất cài dependencies.

---

## ✨ Tính năng

| # | Feature | Mô tả |
|---|---------|-------|
| 1 | **Scan All GPUs** | Phát hiện NVIDIA, AMD, Intel — phân loại `[DISPLAY]` / `[HEADLESS/COMPUTE]` |
| 2 | **GPU Info & Details** | VRAM, driver, CUDA/ROCm version, PCIe gen/width, UUID, kiến trúc |
| 3 | **Real-time Monitor** | Dashboard TUI cập nhật mỗi giây: nhiệt độ, power, utilization, processes |
| 4 | **Stress Test** | Quick (5 phút), Standard (30 phút), Custom — theo dõi throttling & ECC errors |
| 5 | **Benchmark** | Memory bandwidth, PCIe bandwidth, compute FLOPS estimation |
| 6 | **System Report** | Xuất full report ra `/tmp/gpu-report-<date>.txt` |

---

## 🚀 Cách chạy

```bash
# Cấp quyền thực thi
chmod +x gpu-test.sh

# Chạy (khuyên dùng sudo để có đầy đủ quyền)
sudo ./gpu-test.sh

# Hoặc
sudo bash gpu-test.sh
```

---

## 🖥️ UI Preview

```
  ╔═══════════════════════════════════════════════════════════════╗
  ║                                                               ║
  ║    ██████╗ ██████╗ ██╗   ██╗  ████████╗███████╗███████╗████████╗ ║
  ║   ██╔════╝ ██╔══██╗██║   ██║  ╚══██╔══╝██╔════╝██╔════╝╚══██╔══╝ ║
  ║   ██║  ███╗██████╔╝██║   ██║     ██║   █████╗  ███████╗   ██║    ║
  ║   ██║   ██║██╔═══╝ ██║   ██║     ██║   ██╔══╝  ╚════██║   ██║    ║
  ║   ╚██████╔╝██║     ╚██████╔╝     ██║   ███████╗███████║   ██║    ║
  ║    ╚═════╝ ╚═╝      ╚═════╝      ╚═╝   ╚══════╝╚══════╝   ╚═╝    ║
  ║                                                               ║
  ╚═══════════════════════════════════════════════════════════════╝

  ┌─────────────────────────────────────────┐
  │            MAIN MENU                    │
  ├─────────────────────────────────────────┤
  │  [1]  🔍  Scan All GPUs                │
  │  [2]  📋  GPU Information & Details     │
  │  [3]  📊  Real-time Monitor             │
  │  [4]  🔥  Stress Test / Burn-in Test    │
  │  [5]  ⚡  Benchmark                     │
  │  [6]  📄  System Report                 │
  │  [0]  🚪  Exit                          │
  └─────────────────────────────────────────┘
```

### Monitor Dashboard

```
╔══════════════════════════════════════════════════════════════════╗
║              GPU MONITOR  -  Press Q to exit                     ║
╠══════════════════════════════════════════════════════════════════╣
║ GPU 0: NVIDIA RTX 4090  [DISPLAY]          Driver: 535.86.10     ║
╠══════════════════════════════════════════════════════════════════╣
║ Utilization : [████████████░░░░░░░░]  62%                        ║
║ Memory      : [█████████░░░░░░░░░░░]  14.2 / 24.0 GB            ║
║ Temperature : 71°C  [WARN]                                       ║
║ Power       : 287W / 450W limit                                  ║
║ Fan Speed   : 65%                                                ║
║ Core Clock  : 2520 MHz                                           ║
║ Mem Clock   : 10501 MHz                                          ║
╠══════════════════════════════════════════════════════════════════╣
║ Processes:                                                       ║
║   PID 12345  python3          8192 MiB                           ║
╚══════════════════════════════════════════════════════════════════╝
```

---

## 📦 Dependencies

Tool sẽ **tự động kiểm tra và đề xuất cài đặt** các package cần thiết:

| Package | Mô tả |
|---------|-------|
| `pciutils` | Lệnh `lspci` để scan PCI devices |
| `bc` | Tính toán số học |
| `jq` | Xử lý JSON |
| `curl` | HTTP requests |
| `nvtop` | GPU monitor (optional) |
| `clinfo` | OpenCL info (optional) |
| `stress-ng` | Stress test fallback (optional) |
| `glmark2` | GPU benchmark offscreen (optional) |

### GPU Driver Tools

| Tool | Cần cho |
|------|---------|
| `nvidia-smi` | NVIDIA GPU — cài qua `nvidia-driver-xxx` |
| `rocm-smi` | AMD GPU — cài qua ROCm |
| `intel_gpu_top` | Intel GPU — cài qua `intel-gpu-tools` |

---

## ⚠️ Lưu ý

- **Headless server**: Tool hoạt động hoàn toàn qua CLI, không cần GUI/display
- **Sudo**: Một số tính năng cần quyền root (cài package, intel_gpu_top)
- **Stress test**: Đảm bảo hệ thống có tản nhiệt tốt trước khi chạy burn-in test
- **Multi-GPU**: Hỗ trợ chọn GPU cụ thể hoặc test tất cả

---

## 🔧 Troubleshooting

```bash
# Kiểm tra GPU qua lspci
lspci | grep -iE "VGA|3D|Display"

# Kiểm tra NVIDIA
nvidia-smi

# Kiểm tra AMD
rocm-smi

# Kiểm tra kernel modules
lsmod | grep -iE "nvidia|amdgpu|i915"
```

---

## 📄 License

MIT
