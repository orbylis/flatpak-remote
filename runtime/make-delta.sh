#!/bin/bash
# Compute the Orbylis delta on top of Fedora's runtime layer.
#   make-delta.sh <base-oci-dir> <packages-file> <out-delta-dir> <out-updates-dir>
# Unpacks Fedora's (single) runtime layer, brings its packages up to date and installs the Orbylis packages over it
# (Fedora's rpmdb is in the layer, so dnf knows what's there), and keeps just the files that are new or changed:
# Fedora's updates in <out-updates-dir>, what Orbylis adds on top of them in <out-delta-dir>.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/../config.env"

base=${1:?usage: make-delta.sh <base-oci-dir> <packages-file> <out-delta-dir> <out-updates-dir>}
packages=${2:?}
out=${3:?}
updates_out=${4:?}
pantheon_repo=${ORBYLIS_REPO:-/repo}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
"$here/unpack-base.sh" "$base" "$work"

repo_opts=()
if [ -d "$pantheon_repo" ]; then
    repo_opts=(--repofrompath="orbylis-pantheon,file://$pantheon_repo" --setopt=orbylis-pantheon.gpgcheck=0)
fi

# Take only the Orbylis packages themselves. Letting dnf resolve dependencies would pull -devel packages and newer
# Fedora builds into the delta (Fedora's base image can lag the repos), diverging from Fedora's runtime. Scriptlets are
# skipped (they need a full system); dependencies are checked below instead.
mkdir -p "$work/rpms"
# Never Fedora's Cisco repository, which the build container enables: its openh264 obsoletes Fedora's noopenh264 stub, so
# an upgrade would put Cisco's H.264 codec in the image. Users' machines get it from Cisco, through the openh264 extension.
dnf() { command dnf --disablerepo=fedora-cisco-openh264 "$@"; }
dnf -y download --use-host-config --releasever="$FEDORA_RELEASE" "${repo_opts[@]}" --destdir="$work/rpms" \
    --arch="$ARCH" --arch=noarch $(grep -hv '^\s*#\|^\s*$' "$packages")
# Fedora ships malcontent too: taking its build would silently lose subdomain blocking
if grep -qx malcontent-libs "$packages" && ! compgen -G "$work/rpms/malcontent-libs-*.orbylis*.rpm" >/dev/null; then
    echo "malcontent-libs isn't the Orbylis build (is it in the Pantheon repo yet?)" >&2
    exit 1
fi
# Fedora ships glib2 too: taking its build would drop XDG Intents, which our apps need
if grep -qx glib2 "$packages" && ! compgen -G "$work/rpms/glib2-[0-9]*.orbylis*.rpm" >/dev/null; then
    echo "glib2 isn't the Orbylis build (is it in the Pantheon repo yet?)" >&2
    exit 1
fi
# The same for gstreamer1-plugins-base: Fedora's build brings back the NVIDIA video crash
if grep -qx gstreamer1-plugins-base "$packages" && ! compgen -G "$work/rpms/gstreamer1-plugins-base-[0-9]*.orbylis*.rpm" >/dev/null; then
    echo "gstreamer1-plugins-base isn't the Orbylis build (is it in the Pantheon repo yet?)" >&2
    exit 1
fi
# libportal: with Fedora's build, apps crash when they destroy a window from a portal request's callback
if grep -qx libportal "$packages" && ! compgen -G "$work/rpms/libportal-[0-9]*.orbylis*.rpm" >/dev/null; then
    echo "libportal isn't the Orbylis build (is it in the Pantheon repo yet?)" >&2
    exit 1
fi
# libgit2-glib: Fedora's build links libgit2 1.9, beside the 2.0 the runtime ships
if grep -qx libgit2-glib "$packages" && ! compgen -G "$work/rpms/libgit2-glib-[0-9]*.orbylis*.rpm" >/dev/null; then
    echo "libgit2-glib isn't the Orbylis build (is it in the Pantheon repo yet?)" >&2
    exit 1
fi
# rpm creates a package's users even with --noscripts, which fails in this tree (samba-common): skip that too
rpm_install() { rpm --root="$work/root" --define '__systemd_sysusers /bin/true' --nodeps --noscripts --nosignature "$@"; }
# Whether the base has a newer build of a downloaded Fedora package: Fedora's runtime images carry rebuilds of their own
# (release "2.fc45runtime1"), newer than the repositories' "2.fc45", which a dependency still downloads
base_is_newer() {
    local name arch have want
    name=$(rpm -qp --nosignature --qf '%{NAME}' "$1") arch=$(rpm -qp --nosignature --qf '%{ARCH}' "$1")
    have=$(rpm --root="$work/root" -q --qf '%{VERSION} %{RELEASE}\n' "$name.$arch" 2>/dev/null) || return 1
    want=$(rpm -qp --nosignature --qf '%{VERSION} %{RELEASE}' "$1")
    set -- $(tail -1 <<<"$have") $want
    [ "$(rpm --eval "%{lua:local v = rpm.vercmp('$1', '$3'); print(v ~= 0 and v or rpm.vercmp('$2', '$4'))}")" = 1 ]
}

# Fedora's base images lag its repositories: update every package in them, as `dnf upgrade` would. The Pantheon
# packages are left out by name, so Fedora's builds of them never replace ours. The updates get their own layer.
ours=$(rpm -qp --qf '%{NAME},' "$work"/rpms/*.rpm)
mkdir -p "$work/updates"
dnf -y upgrade --use-host-config --releasever="$FEDORA_RELEASE" --installroot="$work/root" \
    --setopt=install_weak_deps=False --exclude="${ours%,}" --destdir="$work/updates"
# A glibc update brings every language pack with it: gigabytes, as hardlinked locale files are copied one by one.
# The base's own stay.
rm -f "$work"/updates/glibc-all-langpacks-*.rpm "$work"/updates/glibc-langpack-*.rpm
if compgen -G "$work/updates/*.rpm" >/dev/null; then
    rpm_install -Uvh "$work"/updates/*.rpm
fi
# dnf skips an update whose dependencies it can't meet: say which, so the build log shows what stayed behind
behind=$(dnf -q repoquery --use-host-config --releasever="$FEDORA_RELEASE" --installroot="$work/root" --upgrades \
    --latest-limit=1 --exclude="${ours}glibc-all-langpacks,glibc-langpack-*" --queryformat '%{name}-%{evr}.%{arch}\n')
[ -z "$behind" ] || printf 'warning: still behind Fedora:\n%s\n' "$behind" >&2
# glibc's iconv cache is filled by a scriptlet: the update leaves it empty
iconvconfig --prefix="$work/root"
# The same could happen to any file a scriptlet writes
(cd "$work/base/files" && find . -type f -size +0) | while IFS= read -r f; do
    if [ -f "$work/root/usr/$f" ] && [ ! -s "$work/root/usr/$f" ]; then
        echo "warning: the update emptied /usr/${f#./}" >&2
    fi
done
# The updated runtime, before anything of ours: what the Orbylis layer is compared with
cp -a "$work/root/usr" "$work/updated"

# Extra Fedora packages for this runtime kind (e.g. -devel libraries in the SDK). Resolved against the updated base's rpmdb,
# so only what the runtime lacks is downloaded.
fedora_list="$here/orbylis-${RUNTIME_KIND:-platform}-fedora-packages.txt"
if [ -f "$fedora_list" ] && grep -qv '^\s*#\|^\s*$' "$fedora_list"; then
    dnf -y download --resolve --use-host-config --releasever="$FEDORA_RELEASE" --installroot="$work/root" \
        --arch="$ARCH" --arch=noarch \
        --destdir="$work/rpms" $(grep -hv '^\s*#\|^\s*$\|^!' "$fedora_list")
    # "!name" lines: take just that package, without dependency resolution (its dependency is met by a differently
    # named package the base already has, e.g. lash-devel wants jack-audio-connection-kit-devel, the base has pipewire's)
    if grep -q '^!' "$fedora_list"; then
        dnf -y download --use-host-config --releasever="$FEDORA_RELEASE" --installroot="$work/root" \
            --arch="$ARCH" --arch=noarch \
            --destdir="$work/rpms" $(grep -h '^!' "$fedora_list" | tr -d '!')
    fi
fi
# 32-bit development packages (the SDK only), for apps that build i686 helpers with gcc -m32
i686_list="$here/orbylis-${RUNTIME_KIND:-platform}-i686-packages.txt"
if [ -f "$i686_list" ]; then
    dnf -y download --resolve --use-host-config --releasever="$FEDORA_RELEASE" --installroot="$work/root" \
        --arch=i686 --arch=noarch --destdir="$work/rpms" $(grep -hv '^\s*#\|^\s*$' "$i686_list")
fi
# The downloads above can bring language packs too; as above, the base's own stay
rm -f "$work"/rpms/glibc-all-langpacks-*.rpm "$work"/rpms/glibc-langpack-*.rpm
# Packages the base already has at this exact version (listed explicitly, so dnf still downloaded them) are left alone,
# but only if the base really has their libraries: Fedora's SDK image can record a package in its rpmdb while the files
# were left out (llvm-libs), and then the package has to be taken after all
replace=()
for f in "$work"/rpms/*.rpm; do
    # One of ours that the base has overtaken is left for rpm to refuse: it needs a rebuild
    if [[ $f != *.orbylis* ]] && base_is_newer "$f"; then
        echo "the base has a newer build: $(basename "$f")"
        rm -f "$f"
    elif rpm --root="$work/root" -q "$(rpm -qp --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}' "$f")" >/dev/null 2>&1; then
        absent=""
        while IFS= read -r lib; do
            [ -e "$work/root$lib" ] || { absent=$lib; break; }
        done < <(rpm -qpl "$f" | grep -E '^/usr/lib(64)?/[^/]+\.so\.[0-9][0-9.]*$')
        if [ -z "$absent" ]; then
            echo "already in the base: $(basename "$f")"
            rm -f "$f"
        else
            echo "in the base's rpmdb but $absent is missing, taking $(basename "$f")"
            replace+=(--replacepkgs)
        fi
    fi
done
rpm_install "${replace[@]:0:1}" -Uvh "$work"/rpms/*.rpm

if rpm --root="$work/root" -q openh264 >/dev/null 2>&1; then
    echo "Cisco's openh264 is in the runtime: its codec must not be published, only noopenh264" >&2
    exit 1
fi

# Scriptlets were skipped, so recompile the GSettings schema cache here: packages like evolution-data-server add schemas
# that apps can't load (GLib aborts "Settings schema ... is not installed") until gschemas.compiled lists them
glib-compile-schemas "$work/root/usr/share/glib-2.0/schemas"

# Icon caches too: GTK believes a theme's cache over its folders, so beside Fedora's cache an icon we add (Marble's
# ai-ask) does not exist
for cache in "$work"/root/usr/share/icons/*/icon-theme.cache; do
    [ -f "$cache" ] && gtk-update-icon-cache --force --quiet "${cache%/*}"
done

# 32-bit support for apps that mount Fedora's i686 userspace (org.orbylis.Platform.Compat.i386) at
# /app/lib/i386-linux-gnu: those libraries have /usr/lib/<name> compiled in, so the names point there. The links dangle
# in other apps. They are relative, so they also resolve under /run/parent.
for name in $(grep -v '^\s*#\|^\s*$' "$here/i386-links.txt"); do
    if [ -e "$work/root/usr/lib/$name" ] || [ -L "$work/root/usr/lib/$name" ]; then
        # The SDK has real 32-bit files there (its i686 packages); the platform must not
        [ -f "$i686_list" ] && continue
        echo "/usr/lib/$name is already in the runtime; it can't become a link into the i386 extension" >&2
        exit 1
    fi
    ln -s "../../app/lib/i386-linux-gnu/$name" "$work/root/usr/lib/$name"
done
ln -sfn ../../app/lib/i386-linux-gnu "$work/root/usr/lib/i386-linux-gnu"

# Which package owns each header, kept in the SDK for app builds to read (scripts/app-deps.py): an app is rebuilt when
# Fedora releases a new build of a package whose headers it read, even one with the same version and libraries
if [ "${RUNTIME_KIND:-}" = sdk ]; then
    mkdir -p "$work/root/usr/share/orbylis"
    rpm --root="$work/root" -qa --qf '[%{FILENAMES}\t%{=NAME}\n]' | { grep -P '^/usr/[^\t]*include/' || true; } \
        | sort -u > "$work/root/usr/share/orbylis/sdk-headers"
fi

# Versions of everything in the resulting runtime (Fedora's base plus our additions): apps use them to decide whether a
# bundled library can be replaced by Fedora's
if [ -n "${VERSIONS_OUT:-}" ]; then
    rpm --root="$work/root" -qa --qf '%{NAME} %{VERSION} %{RELEASE}\n' | sort -u > "$VERSIONS_OUT"
fi

# A hash of each library in the resulting runtime: an app is rebuilt when one it links to changes
if [ -n "${LIBS_OUT:-}" ]; then
    python3 "$here/list-libs.py" "$work/root/usr" "$LIBS_OUT"
fi

# The Orbylis theme for Qt loads in this runtime: it is built against one Qt's private parts
"$here/check-qt.sh" "$work/root"

mkdir -p "$out/files" "$updates_out/files"
python3 "$here/tree-delta.py" "$work/base/files" "$work/updated" "$updates_out/files"
python3 "$here/tree-delta.py" "$work/updated" "$work/root/usr" "$out/files"

# Every shared library the new binaries need must exist in Fedora's runtime or in one of our layers
missing=0
while IFS= read -r elf; do
    for lib in $(readelf -d "$elf" 2>/dev/null | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p'); do
        if ! find "$work/root/usr/lib64" "$work/root/usr/lib" -name "$lib" -print -quit 2>/dev/null | grep -q .; then
            echo "missing dependency: $elf needs $lib" >&2
            missing=1
        fi
    done
done < <(find "$updates_out/files" "$out/files" -type f \( -name '*.so*' -o -perm -u+x \) -exec sh -c 'for f; do head -c4 "$f" | grep -q "ELF" && echo "$f"; done' sh {} +)
[ "$missing" -eq 0 ] || exit 1

for tree in "$updates_out" "$out"; do
    echo "$(basename "$tree"): $(find "$tree/files" -type f | wc -l) files, $(du -sh "$tree" | cut -f1)"
done
