# ubuntu-j4105-tuning

Ubuntu optimisation script for the **Intel Celeron J4105** (Gemini Lake) processor.

## What it does

| # | Area | Detail |
|---|------|--------|
| 1 | **CPU governor** | Sets `schedutil` on every core for kernel-integrated, responsive scaling |
| 2 | **Energy-performance bias** | Sets EPB to `4` (balanced) via `energy_perf_bias` |
| 3 | **I/O scheduler** | `mq-deadline` for SSD/eMMC, `bfq` for HDD; persisted via a udev rule |
| 4 | **VM & network sysctl** | Tuned swappiness, dirty ratios, BBR TCP congestion control, larger socket buffers |
| 5 | **Intel i915 GPU** | Enables frame-buffer compression (`enable_fbc`), panel self-refresh (`enable_psr`), and fast boot |
| 6 | **GRUB kernel params** | Adds `intel_idle.max_cstate=1`, `iommu=pt`, `intel_iommu=igfx_off` |
| 7 | **IRQ balance** | Restarts `irqbalance` with lower-latency policy |
| 8 | **Transparent hugepages** | Sets THP to `madvise`; persisted via a systemd one-shot service |
| 9 | **systemd boot** | Disables noisy background timers (`apt-daily`, `motd-news`); adds weekly `fstrim` cron |
| 10 | **Intel microcode** | Ensures `intel-microcode` package is installed |
| 11 | **thermald** | Ensures Intel thermal daemon is installed and enabled |

## Requirements

* Ubuntu 20.04 LTS or newer (22.04 / 24.04 recommended)
* Root / sudo access

## Usage

```bash
git clone https://github.com/alreadyburned/ubuntu-j4105-tuning.git
cd ubuntu-j4105-tuning
sudo bash tune.sh
sudo reboot
```

> **Tip:** Review and adjust the variables at the top of each section in `tune.sh`
> before running (e.g. change `EPB=4` to `EPB=0` for maximum performance,
> or `EPB=15` for maximum power-saving).

## After reboot

Verify the settings took effect:

```bash
# CPU governor
cat /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor

# Energy-performance bias
cat /sys/devices/system/cpu/cpu*/power/energy_perf_bias

# I/O scheduler  (replace sda / mmcblk0 with your device)
cat /sys/block/sda/queue/scheduler

# Active sysctl values
sysctl vm.swappiness vm.vfs_cache_pressure
sysctl net.ipv4.tcp_congestion_control

# Transparent hugepages
cat /sys/kernel/mm/transparent_hugepage/enabled
```
