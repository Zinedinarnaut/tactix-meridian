#!/bin/sh
# Run from this directory after prepare.sh and a verified atlas-dot installation.
set -eu
root=/opt/atlas-dot-browser
test -x "$root/usr/lib/chromium/chromium-headless-shell"
test -x "$root/usr/lib/chromium/chromium"
test -x "$root/usr/bin/Xvfb"
test -f /etc/systemd/system/atlas-dot.service
getent group atlas-dot-access >/dev/null || groupadd --system atlas-dot-access
if ! getent passwd atlas-dot-web >/dev/null; then
    useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin --user-group atlas-dot-web
fi
test "$(id -u atlas-dot-web)" -gt 0
id -Gn atlas-dot-web | grep -qx atlas-dot-web
# A matching identity inside the chroot for browser libraries using getpwuid.
if ! chroot "$root" getent passwd atlas-dot-web >/dev/null; then
    chroot "$root" groupadd --system -g "$(id -g atlas-dot-web)" atlas-dot-web
    chroot "$root" useradd --system --no-create-home -u "$(id -u atlas-dot-web)" -g atlas-dot-web \
        --home-dir /nonexistent --shell /usr/sbin/nologin atlas-dot-web
fi
unitdir=/etc/systemd/system
install -d -m755 "$root/usr/local/lib/atlas-dot" /usr/local/lib/atlas-dot
test -d "$unitdir/atlas-dot.service.d" || install -d -m700 "$unitdir/atlas-dot.service.d"
install -m644 engine.py desktop.py framebuffer.py fastjpeg.py broker.py egress.py "$root/usr/local/lib/atlas-dot/"
install -d -m755 "$root/usr/local/lib/atlas-dot/noca"
install -m644 noca/__init__.py noca/lite.py noca/LICENSE noca/NOTICE "$root/usr/local/lib/atlas-dot/noca/"
install -d -m755 "$root/etc/chromium/policies/managed"
install -m644 managed.json "$root/etc/chromium/policies/managed/atlas.json"
install -m644 egress.py /usr/local/lib/atlas-dot/
install -m644 atlas-dot-*.service atlas-dot-*.socket "$unitdir/"
install -m644 browser.conf "$unitdir/atlas-dot.service.d/browser.conf"
install -m644 atlas-dot-chromium /etc/apparmor.d/
apparmor_parser -r /etc/apparmor.d/atlas-dot-chromium
systemctl daemon-reload
systemctl enable --now atlas-dot-browser.socket
systemctl is-active atlas-dot-browser.socket atlas-dot-egress.socket
