#!/bin/bash
# Builds Paper for Windows or Linux (it also builds on a Mac, for testing).
# Needs Go 1.22+ and a C compiler, plus on Linux the GTK 3 and WebKitGTK
# development packages (see the README).
#   desktop/build.sh      → build/paper (Linux) or build/Paper.exe (Windows)
set -euo pipefail
cd "$(dirname "$0")"
cp ../web/index.html index.html
mkdir -p ../build

# webview_go asks pkg-config for webkit2gtk-4.0, which newer distributions no
# longer ship. 4.1 has the same API, so point 4.0 at it when 4.0 is missing.
if [[ "$(uname -s)" == Linux ]] && ! pkg-config --exists webkit2gtk-4.0 && pkg-config --exists webkit2gtk-4.1; then
  pc="$(mktemp -d)"
  printf 'Name: webkit2gtk-4.0\nDescription: alias for webkit2gtk-4.1\nVersion: 2.0\nRequires: webkit2gtk-4.1\n' > "$pc/webkit2gtk-4.0.pc"
  export PKG_CONFIG_PATH="$pc${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
fi

case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*)
    (cd icons && windres -O coff -o ../rsrc_windows_amd64.syso paper.rc)   # the icon, linked into the .exe
    go build -trimpath -ldflags "-s -w -H windowsgui" -o ../build/Paper.exe .
    echo "Built build/Paper.exe" ;;
  *)
    go build -trimpath -ldflags "-s -w" -o ../build/paper .
    echo "Built build/paper" ;;
esac
