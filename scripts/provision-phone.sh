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
    useradd -m -s /bin/bash -G sudo,adm,netdev,dialout,plugdev,video,render,input,audio ubuntu
    echo "ubuntu:ubuntu" | chpasswd
else
    usermod -aG dialout,plugdev,audio,video,render,input,netdev ubuntu 2>/dev/null || true
fi
echo "root:thor" | chpasswd

echo "=== 2. Install Phosh mobile shell, ADB, and developer tools ==="
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --reinstall ca-certificates
update-ca-certificates --fresh || true

apt-get install -y --no-install-recommends \
    phosh-core phosh-mobile-settings phosh-plugins \
    gnome-console nautilus xwayland kbd grim \
    xdg-desktop-portal-gtk xdg-desktop-portal-wlr \
    feedbackd-device-themes sound-theme-phosh \
    bluez rfkill libspa-0.2-bluetooth \
    network-manager \
    at-spi2-core gir1.2-atspi-2.0 python3-gi gir1.2-gtk-3.0 \
    fonts-wqy-microhei fonts-dejavu-core \
    adbd \
    iputils-ping net-tools dnsutils curl wget \
    git vim htop lsof tmux tree file unzip zip usbutils pciutils \
    python3 python3-pip python3-venv python3-dev \
    mesa-utils mesa-vulkan-drivers erofs-utils \
    rmtfs tqftpserv qrtr-tools modemmanager libqmi-utils mobile-broadband-provider-info \
    alsa-utils alsa-ucm-conf m4 libnotify-bin dbus-user-session

usermod -aG feedbackd,bluetooth ubuntu 2>/dev/null || true

echo "=== 3. Deploy phone-overlay files ==="
cp -a "$OVERLAY/." /

chmod 755 /usr/local/sbin/thor-usb-gadget /usr/local/sbin/thor-hw-bringup /usr/local/sbin/thor-usb-mount \
          /usr/local/sbin/thor-imsd /usr/local/sbin/thor-speaker-protection /usr/local/sbin/thor-bt-addr
chmod 755 /usr/local/libexec/thor-voice-pcm /usr/local/libexec/thor-voice-call /usr/local/libexec/thor-resuspend \
          /usr/lib/systemd/system-sleep/thor-resuspend
chmod 755 /usr/local/bin/thor-wifi-ui /usr/local/bin/thor-5g-ui \
          /usr/local/bin/thor-toggle-kb /usr/local/bin/thor-callaudio /usr/local/bin/thor-phone-ui \
          /usr/local/bin/thor-sms-ui /usr/local/bin/thor-telephony-notify /usr/local/bin/thor-gen-sounds \
          /usr/local/bin/thor-power
chmod 440 /etc/sudoers.d/thor-power
chmod 755 /home/ubuntu/Desktop/*.desktop /home/ubuntu/.local/share/applications/*.desktop
mkdir -p /media/ubuntu /usr/share/sounds/thor
/usr/local/bin/thor-gen-sounds || true
glib-compile-schemas /usr/share/glib-2.0/schemas/
chown -R ubuntu:ubuntu /home/ubuntu/.config /home/ubuntu/.local /home/ubuntu/Desktop /media/ubuntu
update-desktop-database /home/ubuntu/.local/share/applications 2>/dev/null || true

echo "=== 3b. Configure 10G swapfile and Mesa/Wayland UBWC workaround ==="
grep -q '^FD_MESA_DEBUG=' /etc/environment 2>/dev/null || echo 'FD_MESA_DEBUG=noubwc' >> /etc/environment
grep -q '^WLR_DRM_NO_MODIFIERS=' /etc/environment 2>/dev/null || echo 'WLR_DRM_NO_MODIFIERS=1' >> /etc/environment
grep -q '^GMOBILE_DT_COMPATIBLES=' /etc/environment 2>/dev/null || echo 'GMOBILE_DT_COMPATIBLES=xiaomi,daisy' >> /etc/environment
if [ ! -f /swapfile ]; then
    fallocate -l 10G /swapfile
    chmod 600 /swapfile
    mkswap /swapfile
    swapon /swapfile || true
fi
grep -q '^/swapfile ' /etc/fstab || echo '/swapfile	none	swap	sw	0	0' >> /etc/fstab
echo 'vm.swappiness=10' > /etc/sysctl.d/99-swap.conf
sysctl -p /etc/sysctl.d/99-swap.conf 2>/dev/null || true

echo "=== 4. Create *.mdt -> *.mbn firmware symlinks and extract modem_pr / *.jsn ==="
FW_DIR="/lib/firmware/qcom/sm8475/xiaomi/thor"
if [ -d "$FW_DIR" ]; then
    for mdt in "$FW_DIR"/*.mdt; do
        [ -e "$mdt" ] || continue
        mbn="${mdt%.mdt}.mbn"
        [ -e "$mbn" ] || ln -s "$(basename "$mdt")" "$mbn"
    done
    if [ ! -d "$FW_DIR/modem_pr" ] && [ -e /dev/disk/by-partlabel/modem_b ]; then
        mkdir -p /tmp/mnt_modem_prov
        if mount -o ro /dev/disk/by-partlabel/modem_b /tmp/mnt_modem_prov 2>/dev/null; then
            [ -d /tmp/mnt_modem_prov/image/modem_pr ] && cp -a /tmp/mnt_modem_prov/image/modem_pr "$FW_DIR/"
            cp -a /tmp/mnt_modem_prov/image/*.jsn "$FW_DIR/" 2>/dev/null || true
            umount /tmp/mnt_modem_prov
        fi
        rmdir /tmp/mnt_modem_prov 2>/dev/null || true
    fi
fi

# Bluetooth firmware (QCA6490 / WCN6855) from bluetooth_b partition
if [ ! -f /lib/firmware/qca/thor/hpbtfw21.tlv ] && [ -e /dev/disk/by-partlabel/bluetooth_b ]; then
    mkdir -p /tmp/mnt_bt_prov /lib/firmware/qca/thor
    if mount -o ro /dev/disk/by-partlabel/bluetooth_b /tmp/mnt_bt_prov 2>/dev/null; then
        cp -a /tmp/mnt_bt_prov/image/hpbtfw21.tlv /tmp/mnt_bt_prov/image/hpnv21* /lib/firmware/qca/thor/ 2>/dev/null || true
        cp -a /tmp/mnt_bt_prov/image/hpbtfw21.tlv /tmp/mnt_bt_prov/image/hpnv21* /lib/firmware/qca/ 2>/dev/null || true
        umount /tmp/mnt_bt_prov
    fi
    rmdir /tmp/mnt_bt_prov 2>/dev/null || true
fi
if [ -f /etc/bluetooth/main.conf ]; then
    sed -i 's/^#AutoEnable=true/AutoEnable=true/' /etc/bluetooth/main.conf
    sed -i 's/^#FastConnectable = false/FastConnectable = true/' /etc/bluetooth/main.conf
fi

echo "=== 5. Enable systemd services ==="
systemctl daemon-reload
udevadm control --reload-rules 2>/dev/null || true
systemctl enable thor-usb-gadget.service 2>/dev/null || true
systemctl enable thor-hw-bringup.service
systemctl enable tqftpserv.service
systemctl enable thor-imsd.service
systemctl enable rmtfs.service
systemctl enable ModemManager.service
systemctl enable thor-speaker-protection.service
systemctl enable thor-voice-call.service
systemctl disable thor-adbd.service ollama.service rustdesk.service nginx.service 2>/dev/null || true
systemctl enable NetworkManager
systemctl enable thor-bt-addr.service bluetooth.service upower.service thor-power.service 2>/dev/null || true
systemctl enable phosh.service
systemctl disable lightdm.service 2>/dev/null || true
systemctl disable 81voltd.service 2>/dev/null || true
systemctl disable thor-firmware-setup.service 2>/dev/null || true

echo "=== 6. Restart core services ==="
systemctl restart polkit 2>/dev/null || true
systemctl restart NetworkManager 2>/dev/null || true
/usr/local/sbin/thor-hw-bringup || true
systemctl restart tqftpserv.service 2>/dev/null || true
systemctl restart thor-imsd.service 2>/dev/null || true
systemctl restart rmtfs.service 2>/dev/null || true
systemctl restart ModemManager.service 2>/dev/null || true
systemctl restart thor-speaker-protection.service 2>/dev/null || true
systemctl restart thor-voice-call.service 2>/dev/null || true
systemctl restart thor-power.service 2>/dev/null || true
systemctl restart phosh.service

echo "=== Provisioning complete! ==="
echo "  SSH (USB) : ssh root@169.254.42.1  (password: thor)"
echo "  ADB (TCP) : adb connect 169.254.42.1:5555"
echo "  Desktop   : Phosh Wayland shell (unlocked session as ubuntu, password: ubuntu)"
