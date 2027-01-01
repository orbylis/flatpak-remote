#!/bin/bash
# Install the RPMs of org.orbylis.Porthole.txt into /app (run by flatpak-builder, with the RPMs in the current directory):
# FreeRDP and libvncserver, what they need that the Platform lacks, and the headers Porthole is built against. The
# GStreamer plugin that takes AV1 out of RTP is in the Platform; a local build adds its RPM here.
# The manifest's cleanup removes /include and /lib/pkgconfig from the finished app.
set -euo pipefail
# Where the app is installed; only a test of this script sets it
APP=${APP:-/app}

# Files are owned by whoever builds, and setuid or setgid bits are dropped (as CI, running as root, would otherwise keep them)
TAR_FLAGS=(--no-same-owner --no-same-permissions)

mkdir -p root
for rpm in *.x86_64.rpm; do
    bsdtar "${TAR_FLAGS[@]}" -xf "$rpm" -C root
done

find root -perm /6000 -exec chmod ug-s {} +

mkdir -p "$APP/include" "$APP/lib/pkgconfig" "$APP/share/licenses"
cp -a root/usr/include/freerdp3 root/usr/include/winpr3 root/usr/include/rfb "$APP/include/"
cp -a root/usr/lib64/lib*.so* "$APP/lib/"
# A local build against a Platform without the plugin brings its own, where GStreamer looks for an app's plugins
if [ -e root/usr/lib64/gstreamer-1.0/libgstrsrtp.so ]; then
    mkdir -p "$APP/lib64/gstreamer-1.0"
    cp -a root/usr/lib64/gstreamer-1.0/libgstrsrtp.so "$APP/lib64/gstreamer-1.0/"
fi
# Porthole only connects to others: nothing that serves
rm -f "$APP"/lib/libfreerdp-server*.so* "$APP"/lib/libfreerdp-shadow*.so* "$APP"/lib/librdtk0.so* "$APP"/lib/libvncserver.so*
for pc in freerdp3 freerdp-client3 winpr3 libvncclient; do
    # Fedora's name /usr and lib64, some of them relative to where the file is
    sed -e "s|=/usr|=$APP|g" -e "s|^prefix=\${pcfiledir}/../..|prefix=$APP|" -e 's|lib64|lib|g' \
        "root/usr/lib64/pkgconfig/$pc.pc" > "$APP/lib/pkgconfig/$pc.pc"
done
if [ -d root/usr/share/licenses ]; then
    cp -a root/usr/share/licenses/. "$APP/share/licenses/"
fi
