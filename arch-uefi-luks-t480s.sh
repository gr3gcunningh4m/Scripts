#!/usr/bin/env bash
set -euo pipefail

DISK="/dev/nvme0n1"
HOSTNAME="archlinux"
USERNAME="greg"
TIMEZONE="America/Los_Angeles"
LOCALE="en_US.UTF-8"

# Sync system clock
timedatectl set-ntp true

# Clean up previous state prior to re-running 
umount -R /mnt 2>/dev/null || true
cryptsetup close root 2>/dev/null || true

# Partition disk
wipefs -af "$DISK"
sgdisk -Z "$DISK"
sgdisk -n 1:0:+1G -t 1:ef00 -c 1:"EFI" "$DISK"
sgdisk -n 2:0:0   -t 2:8300 -c 2:"ROOT" "$DISK"
partprobe "$DISK"
udevadm settle

EFI_PART="${DISK}p1"
ROOT_PART="${DISK}p2"

# Encrypt root partition
cryptsetup luksFormat --type luks2 "$ROOT_PART"
cryptsetup open "$ROOT_PART" root

# Format the partitions 
mkfs.fat -F32 "$EFI_PART"
mkfs.ext4 /dev/mapper/root

# Mount file systems
mount /dev/mapper/root /mnt
mount --mkdir "$EFI_PART" /mnt/boot

# Create swapfile
dd if=/dev/zero of=/mnt/swapfile bs=1M count="$(free --mebi | awk '/^Mem:/{print $2}')" status=progress
chmod 600 /mnt/swapfile
mkswap /mnt/swapfile
swapon /mnt/swapfile

# Install system
pacstrap -K /mnt base base-devel linux linux-firmware intel-ucode mesa vulkan-intel grub efibootmgr cryptsetup networkmanager sudo neovim xorg-server pipewire pipewire-pulse wireplumber bluez bluez-utils nftables throttled fwupd reflector

# Generate fstab
genfstab -U /mnt >> /mnt/etc/fstab

# Chroot into linux installation
arch-chroot /mnt /bin/bash -e <<EOF
# Set timezone
ln -sf "/usr/share/zoneinfo/${TIMEZONE}" /etc/localtime
hwclock --systohc

# Set locales
sed -i "s/^#${LOCALE} UTF-8/${LOCALE} UTF-8/" /etc/locale.gen
locale-gen
echo "LANG=${LOCALE}" > /etc/locale.conf
echo "KEYMAP=us" > /etc/vconsole.conf

# Set hostname
echo "${HOSTNAME}" > /etc/hostname

cat > /etc/hosts <<EOS
127.0.0.1     localhost
::1           localhost
127.0.1.1     "${HOSTNAME}".localdomain        "${HOSTNAME}"
EOS ret

# Configure initramfs
sed -i 's/^\(HOOKS=([^)]*\)filesystems\([^)]*\))/\1encrypt filesystems\2)/' /etc/mkinitcpio.conf
mkinitcpio -P

# Create boot entry
efibootmgr --disk /dev/nvme0n1 --part 1 --create --label "Arch Linux" --loader /vmlinuz-linux --unicode "cryptdevice=UUID=$(blkid -s UUID -o value /dev/nvme0n1p2):root root=/dev/mapper/root resume=/dev/mapper/root resume_offset=$(filefrag -v /swapfile | awk '$1=="0:" {gsub(/\./,"",$4); print $4; exit}') rw initrd=\\intel-ucode.img initrd=\\initramfs-linux.img" --verbose

# Reflector configuration
cat > /etc/xdg/reflector/reflector.conf <<EOT
--save /etc/pacman.d/mirrorlist
--protocol https
--country "United States"
--sort rate
--latest 20
--age 12
EOT

# Add user
echo "%wheel ALL=(ALL:ALL) ALL" >> /etc/sudoers.d/wheel
useradd -m -G wheel greg
passwd greg

# Lock root
passwd --lock root

# Enable services
systemctl enable NetworkManager
systemctl enable bluetooth
systemctl enable systemd-timesyncd
systemctl enable nftables
systemctl enable throttled
systemctl enable fwupd
systemctl enable fstrim
systemctl enable reflector

# Reduce swappiness
echo 'vm.swappiness=10' | sudo tee /etc/sysctl.d/99-swappiness.conf
EOF

umount -R /mnt
echo ""
echo "Installation complete!"
