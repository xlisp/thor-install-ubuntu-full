#!/usr/bin/env bash
# Post-flash Ubuntu 26.04 LTS phone provisioning script for Xiaomi 12S Ultra (thor).
#
# Run this ON THE PHONE as root (after copying phone-overlay/ to /tmp/phone-overlay):
#   scp -r phone-overlay scripts/provision-phone.sh root@169.254.42.1:/tmp/
#   ssh root@169.254.42.1 "bash /tmp/provision-phone.sh"

set -euo pipefail

OVERLAY="${OVERLAY:-/tmp/phone-overlay}"

if [ ! -d "$OVERLAY" ]; then
    echo "ERROR: $OVERLAY not found. Copy phone-overlay/ to /tmp/phone-overlay first." >&2
    exit 1
fi

echo "=== 1. Ensure ubuntu user exists (password: ubuntu) ==="
if ! id ubuntu >/dev/null 2>&1; then
    useradd -m -s /bin/bash -G sudo,adm,netdev,dialout,plugdev,video,input,audio ubuntu
    echo "ubuntu:ubuntu" | chpasswd
else
    usermod -aG dialout,plugdev ubuntu
fi
echo "root:thor" | chpasswd

echo "=== 2. Install desktop, touch keyboard, ADB, and developer tools ==="
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --reinstall ca-certificates
update-ca-certificates --fresh || true

apt-get install -y --no-install-recommends \
    xorg xserver-xorg-video-fbdev xserver-xorg-input-libinput \
    lightdm lightdm-gtk-greeter \
    xfce4 xfce4-terminal xfce4-power-manager \
    network-manager network-manager-applet \
    onboard at-spi2-core gir1.2-atspi-2.0 python3-gi gir1.2-gtk-3.0 \
    fonts-wqy-microhei fonts-dejavu-core dbus-x11 \
    adbd \
    iputils-ping net-tools dnsutils curl wget \
    git vim htop lsof tmux tree file unzip zip usbutils pciutils \
    python3 python3-pip python3-venv python3-dev \
    mesa-utils mesa-vulkan-drivers erofs-utils

echo "=== 3. Deploy phone-overlay files ==="
cp -a "$OVERLAY/." /

chmod 755 /usr/local/sbin/thor-usb-gadget /usr/local/sbin/thor-hw-bringup /usr/local/sbin/thor-usb-mount
chmod 755 /usr/local/bin/thor-wifi-ui /usr/local/bin/thor-start-onboard /usr/local/bin/thor-toggle-kb
chmod 755 /home/ubuntu/Desktop/*.desktop
mkdir -p /media/ubuntu
chown -R ubuntu:ubuntu /home/ubuntu/.config /home/ubuntu/Desktop /media/ubuntu

echo "=== 4. Create *.mdt -> *.mbn firmware symlinks (for qcom_q6v5_pas / ath11k) ==="
FW_DIR="/lib/firmware/qcom/sm8475/xiaomi/thor"
if [ -d "$FW_DIR" ]; then
    for mdt in "$FW_DIR"/*.mdt; do
        [ -e "$mdt" ] || continue
        mbn="${mdt%.mdt}.mbn"
        [ -e "$mbn" ] || ln -s "$(basename "$mdt")" "$mbn"
    done
fi

echo "=== 5. Enable systemd services ==="
systemctl daemon-reload
udevadm control --reload-rules 2>/dev/null || true
systemctl enable thor-usb-gadget.service 2>/dev/null || true
systemctl enable thor-hw-bringup.service
systemctl enable thor-adbd.service
systemctl enable NetworkManager
systemctl enable lightdm
systemctl disable thor-firmware-setup.service 2>/dev/null || true

echo "=== 6. Restart core services ==="
systemctl restart polkit 2>/dev/null || true
systemctl restart NetworkManager 2>/dev/null || true
/usr/local/sbin/thor-hw-bringup || true
systemctl restart thor-adbd.service || true
systemctl restart lightdm

echo "=== Provisioning complete! ==="
echo "  SSH (USB) : ssh root@169.254.42.1  (password: thor)"
echo "  ADB (TCP) : adb connect 169.254.42.1:5555"
echo "  Desktop   : XFCE4 autologin as ubuntu (password: ubuntu)"
