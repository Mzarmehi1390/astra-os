#!/bin/bash
# Build a realistic existing second operating-system disk image for the
# dual-boot QEMU test. Runs inside a privileged Debian trixie container
# (debootstrap + chroot + losetup + GRUB EFI installation are required).
#
# Output disk layout (8 GiB raw GPT):
#   1: 512 MiB FAT32 EFI System Partition (existing OS GRUB + fallback)
#   2: 3 GiB ext4 Debian root (kernel, initramfs, proof service)
#   3: unallocated space for Astra free-space installation (~4.5 GiB)
#
# Usage: build-dualboot-os.sh <output-disk.img>
set -euo pipefail

OUT="${1:-/work/build/dualboot/disk.img}"
export DEBIAN_FRONTEND=noninteractive

apt-get update
apt-get install -y --no-install-recommends \
  debootstrap ca-certificates wget gnupg e2fsprogs dosfstools parted util-linux \
  >/dev/null

WORK="$(mktemp -d)"
LOOP=""
cleanup() {
  set +e
  if mountpoint -q "$WORK/root" 2>/dev/null; then
    umount -R "$WORK/root" 2>/dev/null || true
  fi
  if [ -n "$LOOP" ]; then
    losetup -d "$LOOP" 2>/dev/null || true
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT

mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
truncate -s 8G "$OUT"
parted -s "$OUT" mklabel gpt
parted -s "$OUT" mkpart ESP fat32 1MiB 513MiB
parted -s "$OUT" set 1 esp on
parted -s "$OUT" mkpart other-root ext4 513MiB 3585MiB
# Record the existing partition layout before shipping the image for tests.
parted -m -s "$OUT" unit MiB print > "$(dirname "$OUT")/existing-layout.txt"

LOOP="$(losetup --find --show --partscan "$OUT")"
for _ in $(seq 1 40); do
  [ -b "${LOOP}p1" ] && [ -b "${LOOP}p2" ] && break
  sleep 0.5
done
[ -b "${LOOP}p1" ] && [ -b "${LOOP}p2" ] || { echo "loop partitions did not appear" >&2; exit 1; }
mkfs.vfat -F 32 -n OTHERESP "${LOOP}p1" >/dev/null
mkfs.ext4 -F -q -L OTHERROOT "${LOOP}p2"

ROOT="$WORK/root"
mkdir -p "$ROOT"
mount "${LOOP}p2" "$ROOT"
debootstrap --variant=minbase --arch=amd64 trixie "$ROOT" https://deb.debian.org/debian

# Prevent package maintainer scripts from trying to start services in chroot.
mkdir -p "$ROOT/usr/sbin"
printf '#!/bin/sh\nexit 101\n' > "$ROOT/usr/sbin/policy-rc.d"
chmod +x "$ROOT/usr/sbin/policy-rc.d"

mkdir -p "$ROOT/dev" "$ROOT/proc" "$ROOT/sys" "$ROOT/run" "$ROOT/boot/efi"
mount --bind /dev "$ROOT/dev"
mount -t proc proc "$ROOT/proc"
mount -t sysfs sysfs "$ROOT/sys"
mount -t tmpfs tmpfs "$ROOT/run"
cp /etc/resolv.conf "$ROOT/etc/resolv.conf"
mount "${LOOP}p1" "$ROOT/boot/efi"

chroot "$ROOT" apt-get update
chroot "$ROOT" apt-get install -y --no-install-recommends \
  systemd-sysv linux-image-amd64 initramfs-tools \
  grub-common grub2-common grub-efi-amd64-bin
rm -f "$ROOT/usr/sbin/policy-rc.d"
chroot "$ROOT" apt-get clean
rm -rf "$ROOT/var/lib/apt/lists/"*

# Basic identity and serial console configuration.
printf 'other-os\n' > "$ROOT/etc/hostname"
printf '127.0.0.1 localhost\n127.0.1.1 other-os\n' > "$ROOT/etc/hosts"
printf 'other-os-marker\n' > "$ROOT/etc/other-os-marker"

cat > "$ROOT/usr/local/sbin/other-os-proof.sh" <<'EOF'
#!/bin/sh
echo "OTHER-OS-BOOT: PASS marker=$(cat /etc/other-os-marker)" > /dev/ttyS0
sleep 1
sync
systemctl --no-block poweroff
EOF
chmod 0755 "$ROOT/usr/local/sbin/other-os-proof.sh"
cat > "$ROOT/etc/systemd/system/other-os-proof.service" <<'EOF'
[Unit]
Description=Existing OS dual-boot boot proof
After=local-fs.target
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/other-os-proof.sh
[Install]
WantedBy=multi-user.target
EOF
mkdir -p "$ROOT/etc/systemd/system/multi-user.target.wants"
ln -sf /etc/systemd/system/other-os-proof.service \
  "$ROOT/etc/systemd/system/multi-user.target.wants/other-os-proof.service"

# Install the existing OS's own GRUB EFI loader on the ESP, plus its removable
# fallback path (which Astra must preserve in free-space dual-boot installs).
chroot "$ROOT" grub-install --target=x86_64-efi --efi-directory=/boot/efi \
  --bootloader-id=debian --no-nvram --recheck
ROOT_UUID="$(blkid -s UUID -o value "${LOOP}p2")"
[ -n "$ROOT_UUID" ] || { echo "cannot read existing OS root UUID" >&2; exit 1; }
printf 'UUID=%s / ext4 errors=remount-ro 0 1\n' "$ROOT_UUID" > "$ROOT/etc/fstab"
KERNEL="$(basename "$(ls "$ROOT"/boot/vmlinuz-* | head -n 1)")"
INITRD="$(basename "$(ls "$ROOT"/boot/initrd.img-* | head -n 1)")"
mkdir -p "$ROOT/boot/grub" "$ROOT/boot/efi/EFI/debian" "$ROOT/boot/efi/EFI/BOOT"
cat > "$ROOT/boot/grub/grub.cfg" <<EOF
set default=0
set timeout=1
menuentry 'Debian GNU/Linux (existing OS)' {
  search --no-floppy --fs-uuid --set=root $ROOT_UUID
  linux /boot/$KERNEL root=UUID=$ROOT_UUID ro console=ttyS0,115200n8
  initrd /boot/$INITRD
}
EOF
cat > "$ROOT/boot/efi/EFI/debian/grub.cfg" <<EOF
search.fs_uuid $ROOT_UUID root
set prefix=(\$root)/boot/grub
configfile (\$root)/boot/grub/grub.cfg
EOF
cp "$ROOT/boot/efi/EFI/debian/grub.cfg" "$ROOT/boot/efi/EFI/BOOT/grub.cfg"
cp "$ROOT/boot/efi/EFI/debian/grubx64.efi" "$ROOT/boot/efi/EFI/BOOT/BOOTX64.EFI"

# The existing OS layout was recorded right after partitioning.
echo "==> Existing Debian OS disk image ready: $OUT"
echo "==> Existing root UUID: $ROOT_UUID, kernel: $KERNEL"
