#!/bin/bash
# The Orbylis theme loads in the runtime as it was put together: widget apps get the orbylis style and Qt Quick apps the
# Orbylis Controls style. Its plugins use private parts of Qt, so this fails when the runtime has a newer Qt than
# orbylis-qt-theme was built for, and the runtime is not published until the package is rebuilt.
#   check-qt.sh <root>        <root>/usr holds the whole runtime. Run by make-delta.sh, in its container (chroot).
set -euo pipefail
root=${1:?usage: check-qt.sh <root>}
dnf -y -q install gcc-c++ pkgconf-pkg-config qt6-qtbase-devel qt6-qtdeclarative-devel >/dev/null
work=$(mktemp -d)
trap 'rm -rf "$work" "$root/tmp/orbylis-check-qt"' EXIT

cat > "$work/check.cpp" <<'CPP'
#include <QApplication>
#include <QPushButton>
#include <QQmlComponent>
#include <QQmlEngine>
#include <QStyle>
#include <cstdio>
#include <memory>
int main(int argc, char **argv) {
    QApplication app(argc, argv);
    QPushButton button(QStringLiteral("hello"));
    button.show();
    if (QApplication::style()->name() != QStringLiteral("orbylis") || button.grab().isNull()) {
        std::fprintf(stderr, "the widget style is %s, not orbylis\n", qPrintable(QApplication::style()->name()));
        return 1;
    }
    QQmlEngine engine;
    QQmlComponent component(&engine);
    component.setData("import QtQuick.Controls\nButton { }", QUrl());
    std::unique_ptr<QObject> control(component.create());
    // Only the Orbylis Button has this property
    if (!control || !control->property("suggested").isValid()) {
        std::fprintf(stderr, "Qt Quick Controls does not use the Orbylis style: %s\n", qPrintable(component.errorString()));
        return 1;
    }
    return 0;
}
CPP
g++ -fPIC "$work/check.cpp" -o "$work/check" $(pkg-config --cflags --libs Qt6Widgets Qt6Qml)
mkdir -p "$root/tmp/orbylis-check-qt" "$root/dev"
cp "$work/check" "$root/tmp/orbylis-check-qt/"
# Plain files do for these: a device node cannot be made in a rootless container
touch "$root/dev/null" "$root/dev/urandom"
env -i HOME=/tmp/orbylis-check-qt XDG_RUNTIME_DIR=/tmp/orbylis-check-qt PATH=/usr/bin QT_QPA_PLATFORM=offscreen \
    QT_QPA_PLATFORMTHEME=orbylis chroot "$root" /tmp/orbylis-check-qt/check
rm -f "$root/dev/null" "$root/dev/urandom"
echo "Qt: the Orbylis theme loads"
