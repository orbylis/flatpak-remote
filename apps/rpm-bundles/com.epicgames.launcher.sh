#!/bin/bash
# Install the RPMs of com.epicgames.launcher.txt into /app (run by flatpak-builder, with the RPMs in the current directory).
set -euo pipefail
# Where the app is installed; only a test of this script sets it
APP=${APP:-/app}

# Run as root (as CI does), bsdtar restores each file's owner and mode, and fails on setgid files when it cannot set the group.
# Neither belongs in /app: files are owned by whoever builds, and setuid or setgid bits are dropped
TAR_FLAGS=(--no-same-owner --no-same-permissions)

mkdir -p root
for rpm in *.x86_64.rpm; do
    bsdtar "${TAR_FLAGS[@]}" -xf "$rpm" -C root
done

find root -perm /6000 -exec chmod ug-s {} +

mkdir -p "$APP/lib"
cp -a root/usr/lib64/*.so.* "$APP/lib/"
# Fedora keeps this library's license with its documentation
mkdir -p "$APP/share/licenses/libappindicator-gtk3"
cp -a root/usr/share/doc/libappindicator-gtk3/COPYING* "$APP/share/licenses/libappindicator-gtk3/"
