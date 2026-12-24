#!/bin/sh
# Bootstrap a separate arm64 Debian userspace on Ubuntu 24.04.
set -eu
root=/opt/atlas-dot-browser
if [ ! -d "$root" ]; then
    debootstrap --variant=minbase --keyring=/usr/share/keyrings/debian-archive-keyring.gpg \
        --include=ca-certificates trixie "$root" https://deb.debian.org/debian
fi
test -x "$root/usr/bin/apt-get"
grep -q '^VERSION_CODENAME=trixie$' "$root/etc/os-release"
test ! -d "$root/debootstrap"
echo 'deb https://deb.debian.org/debian-security trixie-security main' > "$root/etc/apt/sources.list.d/security.list"
echo 'deb https://deb.debian.org/debian trixie main' > "$root/etc/apt/sources.list"
# Never launch installed daemons during package maintenance.
printf '#!/bin/sh\nexit 101\n' > "$root/usr/sbin/policy-rc.d"
chmod 755 "$root/usr/sbin/policy-rc.d"
export DEBIAN_FRONTEND=noninteractive
chroot "$root" apt-get --error-on=any update
chroot "$root" apt-get -o Dpkg::Use-Pty=0 install --no-install-recommends -y python3 chromium-headless-shell \
    chromium xvfb xauth libturbojpeg0 python3-pil python3-xlib libxtst6 fonts-noto-core \
    fonts-liberation fonts-dejavu-core fonts-noto-color-emoji ca-certificates
chroot "$root" apt-get clean
test -x "$root/usr/lib/chromium/chromium-headless-shell"
