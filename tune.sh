#!/usr/bin/env bash
# tune.sh — Ubuntu optimisation script for Intel Celeron J4105 (Gemini Lake)
# Must be run as root.
set -euo pipefail

# ── helpers ────────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
info()  { echo -e "${GREEN}[INFO]${NC}  $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error() { echo -e "${RED}[ERROR]${NC} $*" >&2; }

if [[ $EUID -ne 0 ]]; then
    error "Please run as root: sudo $0"
    exit 1
fi

# ── 1. CPU governor ─────────────────────────────────────────────────────────
info "=== 1. CPU governor ==="
# intel_pstate is the preferred scaling driver for Gemini Lake.
if [[ -f /sys/devices/system/cpu/cpu0/cpufreq/scaling_driver ]]; then
    DRIVER=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_driver)
    info "Active scaling driver: ${DRIVER}"
fi

# Use 'schedutil' (kernel-integrated, good balance) for all CPUs.
for cpu in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_governor; do
    [[ -f "$cpu" ]] || continue
    echo schedutil > "$cpu"
    info "Set schedutil on ${cpu%%/cpufreq/*}"
done

# Persist via cpufrequtils / cpupower (if installed).
if command -v cpupower &>/dev/null; then
    cpupower frequency-set -g schedutil &>/dev/null || true
fi

# Drop an override for next boot via cpufrequtils.
if dpkg -l cpufrequtils &>/dev/null 2>&1; then
    cat > /etc/default/cpufrequtils <<'EOF'
GOVERNOR="schedutil"
EOF
    info "Persisted governor via cpufrequtils"
fi

# ── 2. Intel energy-performance bias ────────────────────────────────────────
info "=== 2. Intel energy-performance bias ==="
# EPB 0 = max performance … 15 = max power-saving.
# 4 is a common balanced value; tune lower (e.g. 0) for pure performance.
EPB=4
if [[ -f /sys/devices/system/cpu/cpu0/power/energy_perf_bias ]]; then
    for f in /sys/devices/system/cpu/cpu*/power/energy_perf_bias; do
        echo "$EPB" > "$f"
    done
    info "Set energy_perf_bias to ${EPB} on all cores"
elif command -v x86_energy_perf_policy &>/dev/null; then
    x86_energy_perf_policy "$EPB" || true
    info "Set energy_perf_bias via x86_energy_perf_policy"
else
    warn "energy_perf_bias not available – install linux-tools-common"
fi

# ── 3. I/O scheduler ────────────────────────────────────────────────────────
info "=== 3. I/O scheduler ==="
# mq-deadline is well-suited for eMMC/SSD on low-CPU-count systems.
# For NVMe drives the kernel defaults to none (passthrough), which is fine.
for queue in /sys/block/*/queue/scheduler; do
    [[ -f "$queue" ]] || continue
    DISK=$(echo "$queue" | awk -F'/' '{print $4}')
    ROTATIONAL=$(cat "/sys/block/${DISK}/queue/rotational" 2>/dev/null || echo 1)
    # Prefer mq-deadline on non-rotational; bfq on rotational
    if [[ "$ROTATIONAL" == "0" ]]; then
        if grep -q 'mq-deadline' "$queue" 2>/dev/null; then
            echo mq-deadline > "$queue"
            info "Set mq-deadline on /dev/${DISK} (SSD/eMMC)"
        fi
    else
        if grep -q 'bfq' "$queue" 2>/dev/null; then
            echo bfq > "$queue"
            info "Set bfq on /dev/${DISK} (HDD)"
        fi
    fi
done

# Persist via udev rule.
UDEV_RULE=/etc/udev/rules.d/60-ioscheduler.rules
cat > "$UDEV_RULE" <<'EOF'
# I/O scheduler tuning for J4105
# SSD / eMMC → mq-deadline
ACTION=="add|change", KERNEL=="sd[a-z]|mmcblk[0-9]*", ATTR{queue/rotational}=="0", \
    ATTR{queue/scheduler}="mq-deadline"
# HDD → bfq
ACTION=="add|change", KERNEL=="sd[a-z]", ATTR{queue/rotational}=="1", \
    ATTR{queue/scheduler}="bfq"
EOF
info "Wrote ${UDEV_RULE}"

# ── 4. Virtual memory / swap ─────────────────────────────────────────────────
info "=== 4. Virtual memory / swap ==="
SYSCTL_CONF=/etc/sysctl.d/99-j4105-tuning.conf
cat > "$SYSCTL_CONF" <<'EOF'
# ── VM ──────────────────────────────────────────────────────────────────────
# Reduce swappiness – prefer RAM; tolerate a little swapping to avoid OOM.
vm.swappiness = 10
# Reduce vfs_cache_pressure – keep directory / inode caches longer.
vm.vfs_cache_pressure = 50
# Larger dirty write-back window – good for burst writes on eMMC.
vm.dirty_ratio = 20
vm.dirty_background_ratio = 5
vm.dirty_expire_centisecs = 3000
vm.dirty_writeback_centisecs = 1500
# Reduce overcommit overhead for small-RAM machines.
vm.overcommit_memory = 1

# ── Network ─────────────────────────────────────────────────────────────────
# Use BBR congestion control (requires kernel ≥ 4.9).
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
# Increase socket buffers for better throughput.
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.core.rmem_default = 262144
net.core.wmem_default = 262144
net.ipv4.tcp_rmem = 4096 87380 16777216
net.ipv4.tcp_wmem = 4096 65536 16777216
# Keep connections alive longer.
net.ipv4.tcp_keepalive_time = 300
net.ipv4.tcp_keepalive_intvl = 30
net.ipv4.tcp_keepalive_probes = 5
# Reduce TIME_WAIT state overhead.
net.ipv4.tcp_tw_reuse = 1
net.ipv4.tcp_fin_timeout = 15
# Enlarge listen backlog for busy services.
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 4096
EOF
sysctl -p "$SYSCTL_CONF" >/dev/null
info "Applied sysctl settings from ${SYSCTL_CONF}"

# ── 5. Intel GPU (UHD 600 / i915) ───────────────────────────────────────────
info "=== 5. Intel i915 GPU ==="
I915_OPTS=/etc/modprobe.d/i915-j4105.conf
cat > "$I915_OPTS" <<'EOF'
# Enable frame-buffer compression and panel self-refresh for J4105 (UHD 600).
options i915 enable_fbc=1 enable_psr=1 fastboot=1
EOF
info "Wrote ${I915_OPTS}"

# ── 6. Boot / GRUB parameters ───────────────────────────────────────────────
info "=== 6. GRUB kernel parameters ==="
GRUB_DEFAULT=/etc/default/grub

if [[ -f "$GRUB_DEFAULT" ]]; then
    # Build the extra parameters we want to add.
    # Note: processor.max_cstate is deprecated on modern kernels; intel_idle.max_cstate
    # is the only effective way to limit C-states on Gemini Lake (J4105).
    EXTRA_PARAMS="intel_idle.max_cstate=1 iommu=pt intel_iommu=igfx_off"

    # Read current GRUB_CMDLINE_LINUX_DEFAULT, strip our params if already present.
    CURRENT=$(grep '^GRUB_CMDLINE_LINUX_DEFAULT=' "$GRUB_DEFAULT" | sed 's/GRUB_CMDLINE_LINUX_DEFAULT="\(.*\)"/\1/')
    # Remove params we manage (including the legacy processor.max_cstate) so we
    # don't accumulate duplicates across repeated runs.
    for PARAM in intel_idle.max_cstate processor.max_cstate iommu intel_iommu; do
        CURRENT=$(echo "$CURRENT" | sed "s/[[:space:]]*${PARAM}=[^[:space:]\"]*//g")
    done
    # Trim and append.
    CURRENT=$(echo "$CURRENT" | tr -s ' ' | sed 's/^ //;s/ $//')
    NEW_CMDLINE="${CURRENT} ${EXTRA_PARAMS}"
    NEW_CMDLINE=$(echo "$NEW_CMDLINE" | tr -s ' ' | sed 's/^ //;s/ $//')

    # Write back.
    sed -i "s|^GRUB_CMDLINE_LINUX_DEFAULT=.*|GRUB_CMDLINE_LINUX_DEFAULT=\"${NEW_CMDLINE}\"|" "$GRUB_DEFAULT"
    info "Updated GRUB_CMDLINE_LINUX_DEFAULT: ${NEW_CMDLINE}"

    if command -v update-grub &>/dev/null; then
        update-grub 2>/dev/null && info "GRUB updated" || warn "update-grub failed"
    elif command -v grub-mkconfig &>/dev/null; then
        grub-mkconfig -o /boot/grub/grub.cfg 2>/dev/null && info "GRUB config written" || warn "grub-mkconfig failed"
    fi
else
    warn "/etc/default/grub not found – skipping GRUB step"
fi

# ── 7. IRQ balance ───────────────────────────────────────────────────────────
info "=== 7. IRQ affinity ==="
if systemctl is-active --quiet irqbalance 2>/dev/null; then
    # Let irqbalance handle it; tweak its policy for lower latency.
    IRQBALANCE_OPTS=/etc/default/irqbalance
    if [[ -f "$IRQBALANCE_OPTS" ]]; then
        sed -i 's/^#\?OPTIONS=.*/OPTIONS="--powerthresh=1"/' "$IRQBALANCE_OPTS" || true
        systemctl restart irqbalance
        info "irqbalance restarted with --powerthresh=1"
    fi
else
    info "irqbalance not active – IRQ affinity left at kernel default"
fi

# ── 8. Hugepages (transparent) ───────────────────────────────────────────────
info "=== 8. Transparent hugepages ==="
THP=/sys/kernel/mm/transparent_hugepage/enabled
if [[ -f "$THP" ]]; then
    echo madvise > "$THP"
    info "Set transparent_hugepage = madvise"
fi

# Persist THP setting via rc.local or systemd.
RC_LOCAL=/etc/rc.local
if [[ -f "$RC_LOCAL" ]]; then
    grep -q 'transparent_hugepage' "$RC_LOCAL" || \
        sed -i '/^exit 0/i echo madvise > /sys/kernel/mm/transparent_hugepage/enabled' "$RC_LOCAL"
else
    # Drop a small systemd service instead.
    cat > /etc/systemd/system/thp-madvise.service <<'EOF'
[Unit]
Description=Set Transparent HugePages to madvise
After=local-fs.target

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'echo madvise > /sys/kernel/mm/transparent_hugepage/enabled'
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable --now thp-madvise.service
    info "Enabled thp-madvise.service"
fi

# ── 9. systemd optimisations ─────────────────────────────────────────────────
info "=== 9. systemd boot optimisations ==="

# Disable unnecessary services that slow boot on headless/small boards.
DISABLE_SERVICES=(
    apt-daily.service
    apt-daily-upgrade.service
    apt-daily.timer
    apt-daily-upgrade.timer
    motd-news.service
    motd-news.timer
    fstrim.timer          # we'll run fstrim manually or via cron
)

for SVC in "${DISABLE_SERVICES[@]}"; do
    if systemctl list-unit-files --state=enabled "$SVC" 2>/dev/null | grep -q "$SVC"; then
        systemctl disable --now "$SVC" 2>/dev/null || true
        info "Disabled ${SVC}"
    fi
done

# Run fstrim weekly via cron instead of the systemd timer.
CRON_WEEKLY=/etc/cron.weekly/fstrim
if [[ ! -f "$CRON_WEEKLY" ]]; then
    cat > "$CRON_WEEKLY" <<'EOF'
#!/bin/sh
/sbin/fstrim -av
EOF
    chmod +x "$CRON_WEEKLY"
    info "Added weekly fstrim cron job"
fi

# ── 10. Intel microcode ──────────────────────────────────────────────────────
info "=== 10. Intel microcode ==="
if ! dpkg -l intel-microcode &>/dev/null 2>&1; then
    info "Installing intel-microcode ..."
    apt-get install -y intel-microcode &>/dev/null && info "intel-microcode installed" || \
        warn "Failed to install intel-microcode"
else
    info "intel-microcode already installed"
fi

# ── 11. Thermald ────────────────────────────────────────────────────────────
info "=== 11. thermald (Intel thermal daemon) ==="
if ! dpkg -l thermald &>/dev/null 2>&1; then
    info "Installing thermald ..."
    apt-get install -y thermald &>/dev/null && info "thermald installed" || \
        warn "Failed to install thermald"
else
    info "thermald already installed"
fi

if systemctl list-unit-files thermald.service &>/dev/null 2>/dev/null | grep -q thermald; then
    systemctl enable --now thermald.service
    info "thermald enabled & started"
fi

# ── Done ─────────────────────────────────────────────────────────────────────
echo ""
info "All optimisations applied. A reboot is recommended."
