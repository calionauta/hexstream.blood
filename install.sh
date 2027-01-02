#!/bin/sh
set -eu

REPO="${HEXSTREAM_REPO:-calionauta/hexstream.blood}"
VERSION="${HEXSTREAM_VERSION:-latest}"
INSTALL_DIR="${HEXSTREAM_INSTALL_DIR:-$HOME/.local/bin}"
NO_TRAY="${HEXSTREAM_NO_TRAY:-0}"

case "$NO_TRAY" in
  1|true|TRUE|yes|YES) no_tray=1 ;;
  *) no_tray=0 ;;
esac

os="$(uname -s)"
arch="$(uname -m)"

case "$os/$arch" in
  Darwin/arm64|Darwin/aarch64)
    target="aarch64-apple-darwin"
    sha_check() { shasum -a 256 -c -; }
    ;;
  Darwin/x86_64)
    echo "error: prebuilt macOS x86_64 binaries are unavailable (Blood 0.0.30 only publishes macos-arm64)." >&2
    exit 1
    ;;
  Linux/x86_64|Linux/amd64)
    target="x86_64-unknown-linux-gnu"
    sha_check() { sha256sum -c -; }
    ;;
  Linux/aarch64|Linux/arm64)
    target="aarch64-unknown-linux-gnu"
    sha_check() { sha256sum -c -; }
    ;;
  *)
    echo "error: unsupported platform $os/$arch" >&2
    exit 1
    ;;
esac

if [ "$VERSION" = "latest" ]; then
  base_url="https://github.com/${REPO}/releases/latest/download"
else
  case "$VERSION" in
    v*) tag="$VERSION" ;;
    *) tag="v$VERSION" ;;
  esac
  base_url="https://github.com/${REPO}/releases/download/${tag}"
fi

tarball="hexstream-${target}.tar.gz"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp" "${INSTALL_DIR}/hexstream.tmp.$$" "${INSTALL_DIR}/hexstream-tray.tmp.$$"' EXIT

echo "Downloading ${tarball}..."
curl -fsSL -o "${tmp}/${tarball}" "${base_url}/${tarball}"
curl -fsSL -o "${tmp}/SHA256SUMS.txt" "${base_url}/SHA256SUMS.txt"

entry="$(awk -v f="$tarball" '$2 == f || $2 == "*"f || $2 == "./"f { print $1 "  " f }' "${tmp}/SHA256SUMS.txt")"
if [ -z "$entry" ]; then
  echo "error: ${tarball} missing from SHA256SUMS.txt" >&2
  exit 1
fi

(cd "$tmp" && printf '%s\n' "$entry" | sha_check)
tar -xzf "${tmp}/${tarball}" -C "$tmp"

mkdir -p "$INSTALL_DIR"
mv "${tmp}/hexstream" "${INSTALL_DIR}/hexstream.tmp.$$"
chmod 0755 "${INSTALL_DIR}/hexstream.tmp.$$"
mv "${INSTALL_DIR}/hexstream.tmp.$$" "${INSTALL_DIR}/hexstream"
echo "Installed ${INSTALL_DIR}/hexstream"

if [ "$no_tray" -eq 1 ]; then
  if [ -f "${INSTALL_DIR}/hexstream-tray" ]; then
    echo "Note: existing ${INSTALL_DIR}/hexstream-tray found; remove it for a CLI-only install."
  fi
elif [ -f "${tmp}/hexstream-tray" ]; then
  mv "${tmp}/hexstream-tray" "${INSTALL_DIR}/hexstream-tray.tmp.$$"
  chmod 0755 "${INSTALL_DIR}/hexstream-tray.tmp.$$"
  mv "${INSTALL_DIR}/hexstream-tray.tmp.$$" "${INSTALL_DIR}/hexstream-tray"
  echo "Installed ${INSTALL_DIR}/hexstream-tray"
fi

case ":${PATH}:" in
  *":${INSTALL_DIR}:"*) ;;
  *)
    echo "Note: add ${INSTALL_DIR} to your PATH (for example: export PATH=\"${INSTALL_DIR}:\$PATH\")"
    ;;
esac

if [ "$os" = "Darwin" ]; then
  service_file="$HOME/Library/LaunchAgents/io.hexstream.bridge.plist"
else
  service_file="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/hexstream.service"
fi

echo "Next steps:"
if [ -f "$service_file" ]; then
  echo "  ${INSTALL_DIR}/hexstream service restart"
elif [ "$no_tray" -eq 1 ] && [ "$os" = "Darwin" ]; then
  echo "  ${INSTALL_DIR}/hexstream pair --url <SERVER_URL> --code <PAIR_CODE>"
  echo "  ${INSTALL_DIR}/hexstream service install --only remote --headless"
else
  echo "  ${INSTALL_DIR}/hexstream pair --url <SERVER_URL> --code <PAIR_CODE>"
  echo "  ${INSTALL_DIR}/hexstream service install --only remote"
fi
