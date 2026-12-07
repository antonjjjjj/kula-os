#!/usr/bin/bash
# Gör om Kula OS till en live-miljö med installationsprogram.
# Anpassad efter Titanoboas exempel för Bazzite (github.com/ublue-os/titanoboa).
set -exo pipefail

: "${AVBILDNING:?AVBILDNING måste anges}"
SKRIPTMAPP="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

mkdir -p "$(realpath /root)"
dnf -qy versionlock clear || :

# --- Live-uppstart: initramfs som kan starta från ISO -----------------------
dnf install -y dracut-live
kernel=$(kernel-install list --json pretty | jq -r '.[] | select(.has_kernel == true) | .version')
DRACUT_NO_XATTR=1 dracut -v --force --zstd --reproducible --no-hostonly \
    --add "dmsquash-live dmsquash-live-autooverlay" \
    "/usr/lib/modules/${kernel}/initramfs.img" "${kernel}"

# --- Live-användare som loggas in automatiskt i KDE --------------------------
dnf install -y livesys-scripts
sed -i "s/^livesys_session=.*/livesys_session=kde/" /etc/sysconfig/livesys
systemctl enable livesys.service livesys-late.service

# --- Installationsprogrammet (Anaconda) -------------------------------------
dnf install -qy --allowerasing anaconda-live libblockdev-{btrfs,lvm,dm} yad
mkdir -p /var/lib/rpm-state /etc/anaconda/profile.d

# Anaconda känner igen systemet via os-release (ID=bazzite) och använder då denna profil
cat >/etc/anaconda/profile.d/kula-os.conf <<'EOF'
[Profile]
profile_id = kula-os

[Profile Detection]
os_id = bazzite

[Network]
default_on_boot = FIRST_WIRED_WITH_LINK

[Bootloader]
efi_dir = fedora
menu_auto_hide = True

[Storage]
default_scheme = BTRFS
btrfs_compression = zstd:1
default_partitioning =
    /     (min 1 GiB, max 70 GiB)
    /home (min 500 MiB, free 50 GiB)
    /var  (btrfs)

[User Interface]
hidden_spokes =
    NetworkSpoke
    PasswordSpoke

hidden_webui_pages =
    root-password
    network

[Localization]
use_geolocation = False
EOF
echo "Kula OS" >/etc/system-release

# Vad som installeras: Kula OS hämtas från GitHub under installationen,
# så den installerade datorn får sina uppdateringar därifrån.
cat >>/usr/share/anaconda/interactive-defaults.ks <<EOF

# Ta bort gammal EFI-mapp (måste matcha efi_dir i profilen)
%pre-install --erroronfail
rm -rf /mnt/sysroot/boot/efi/EFI/fedora
%end

ostreecontainer --url=${AVBILDNING} --transport=registry --no-signature-verification

%post --log=/root/kula-os-post.log
systemctl disable flatpak-add-fedora-repos.service || :
%end
EOF

# Anaconda avbryter om systemd-tmpfiles för /var/home slutar med kod 73 (en mapp
# kunde inte skapas just då). Mapparna skapas ändå vid första uppstarten av
# systemd-tmpfiles-setup, så kod 73 godtas på samma sätt som 65 redan gör.
ANA_INST=$(ls /usr/lib*/python3*/site-packages/pyanaconda/modules/payloads/payload/rpm_ostree/installation.py | head -1)
sed -i 's/successful_return_codes=(0, 65)/successful_return_codes=(0, 65, 73)/' "$ANA_INST"
grep -q 'successful_return_codes=(0, 65, 73)' "$ANA_INST"

# --- Svenska och svenskt tangentbord i live-läget -----------------------------
dnf install -y glibc-langpack-sv || :
echo 'LANG=sv_SE.UTF-8' >/etc/locale.conf
echo 'KEYMAP=sv-latin1' >/etc/vconsole.conf
mkdir -p /etc/X11/xorg.conf.d
cat >/etc/X11/xorg.conf.d/00-keyboard.conf <<'EOF2'
Section "InputClass"
    Identifier "system-keyboard"
    MatchIsKeyboard "on"
    Option "XkbLayout" "se"
EndSection
EOF2
mkdir -p /etc/skel/.config
printf '[Layout]\nLayoutList=se\nUse=true\n' >/etc/skel/.config/kxkbrc

# --- Saker som inte ska köras i live-miljön ----------------------------------
(
    set +e
    for s in rpm-ostree-countme.service tailscaled.service bazzite-hardware-setup.service \
             bootloader-update.service brew-upgrade.timer brew-update.timer brew-setup.service \
             rpm-ostreed-automatic.timer uupd.timer ublue-guest-user.service \
             ublue-os-media-automount.service ublue-system-setup.service check-sb-key.service \
             kula-uppdateringskalla.service greenboot-healthcheck.service greenboot-status.service \
             greenboot-task-runner.service greenboot-grub2-set-counter.service greenboot-rpm-ostree-grub2-check-fallback.service \
             redboot-auto-reboot.service; do
        systemctl disable "$s" || :
    done
    for s in ublue-flatpak-manager.service podman-auto-update.timer ublue-user-setup.service; do
        systemctl --global disable "$s" || :
    done
)
rm -vf /etc/skel/.config/autostart/steam*.desktop
mkdir -p /etc/skel/.config
printf '[Wallet]\nEnabled=false\n' >/etc/skel/.config/kwalletrc

# --- "Installera Kula OS" i dockan och en välkomstruta -----------------------
if [[ -f /usr/share/applications/liveinst.desktop ]]; then
    sed -i 's/^Name=.*/Name=Installera Kula OS/; s|^Icon=.*|Icon=/usr/share/kula-os/start.svg|' \
        /usr/share/applications/liveinst.desktop
fi
sed -i 's|<default>preferred://filemanager,|<default>applications:liveinst.desktop,preferred://filemanager,|' \
    /usr/share/plasma/plasmoids/se.kulaos.docka/contents/config/main.xml || :

cat >/usr/bin/kula-live-valkommen <<'EOF'
#!/usr/bin/bash
yad --on-top --center --title="Välkommen till Kula OS" \
    --image=/usr/share/kula-os/start.svg --text-align=center --buttons-layout=center \
    --text="\n<big><b>Välkommen till Kula OS!</b></big>\n\nDu kör Kula OS direkt från USB-minnet.\nTitta runt så länge du vill – inget sparas på datorn.\n\nNär du är redo klickar du på <b>Installera Kula OS</b>.\n(Datorn behöver vara ansluten till internet.)\n" \
    --button="Installera Kula OS":10 --button="Titta runt först":0
[[ $? -eq 10 ]] && { liveinst & disown; }
EOF
chmod +x /usr/bin/kula-live-valkommen
mkdir -p /etc/skel/.config/autostart
cat >/etc/skel/.config/autostart/kula-live-valkommen.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=Välkommen till Kula OS
Exec=/usr/bin/kula-live-valkommen
Icon=/usr/share/kula-os/start.svg
EOF

# --- Det Titanoboa behöver för att bygga ISO:n -------------------------------
dnf install -y grub2-efi-x64-cdboot xorriso isomd5sum
mkdir -p /boot/efi
cp -av /usr/lib/efi/*/*/EFI /boot/efi/
cp -v /boot/efi/EFI/fedora/grubx64.efi /boot/efi/EFI/BOOT/fbx64.efi || :

rm -f /etc/localtime
systemd-firstboot --timezone Europe/Stockholm

# Live-systemet har lite plats under /run; ge /var/tmp ett större tmpfs
rm -rf /var/tmp || :
mkdir -p /var/tmp
cat >/etc/systemd/system/var-tmp.mount <<'EOF'
[Unit]
Description=Större tmpfs för /var/tmp i live-miljön

[Mount]
What=tmpfs
Where=/var/tmp
Type=tmpfs
Options=size=50%%,nr_inodes=1m,x-systemd.graceful-option=usrquota

[Install]
WantedBy=local-fs.target
EOF
systemctl enable var-tmp.mount

mkdir -p /usr/lib/bootc-image-builder
cp "$SKRIPTMAPP/iso.yaml" /usr/lib/bootc-image-builder/iso.yaml

dnf clean all
