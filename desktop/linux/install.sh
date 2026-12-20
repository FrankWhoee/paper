#!/bin/sh
# Installs Paper for this user: ~/.local/bin/paper and a menu entry.
# Run it from the unpacked folder:  ./install.sh   (./install.sh --uninstall removes it)
set -e
cd "$(dirname "$0")"
BIN="$HOME/.local/bin"
DATA="${XDG_DATA_HOME:-$HOME/.local/share}"
APPS="$DATA/applications"
ICON="$DATA/icons/hicolor/512x512/apps/paper.png"

if [ "${1:-}" = "--uninstall" ]; then
  rm -f "$BIN/paper" "$APPS/paper.desktop" "$ICON"
  echo "Paper removed. Your documents are still in ~/Documents/Paper."
  exit 0
fi

mkdir -p "$BIN" "$APPS"
install -m 755 paper "$BIN/paper"
mkdir -p "$(dirname "$ICON")" && install -m 644 paper.png "$ICON"
command -v gtk-update-icon-cache >/dev/null 2>&1 && gtk-update-icon-cache -q -t "$DATA/icons/hicolor" 2>/dev/null || true
sed "s|^Exec=paper|Exec=$BIN/paper|" paper.desktop > "$APPS/paper.desktop"
command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$APPS" 2>/dev/null || true
echo "Installed. Open Paper from your applications menu, or run: paper"

# Paper draws with WebKitGTK 4.1, which most desktops already have.
if command -v ldconfig >/dev/null 2>&1 && ! ldconfig -p 2>/dev/null | grep -q libwebkit2gtk-4.1; then
  echo
  echo "Paper also needs WebKitGTK, which isn't installed yet:"
  if command -v apt-get >/dev/null 2>&1; then echo "  sudo apt install libwebkit2gtk-4.1-0"
  elif command -v dnf >/dev/null 2>&1; then echo "  sudo dnf install webkit2gtk4.1"
  elif command -v pacman >/dev/null 2>&1; then echo "  sudo pacman -S webkit2gtk-4.1"
  elif command -v zypper >/dev/null 2>&1; then echo "  sudo zypper install libwebkit2gtk-4_1-0"
  else echo "  install your distribution's WebKitGTK 4.1 package"
  fi
fi
case ":$PATH:" in *":$BIN:"*) ;; *) echo; echo "(Add $BIN to your PATH to run 'paper' from a terminal.)";; esac
