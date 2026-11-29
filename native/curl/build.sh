#!/usr/bin/env bash
# Build a patched libcurl with TLS session resumption for FTP data
# connections, and install it into native/linux/<arch>/.
#
# Why: some FTPS servers (e.g. vsftpd 3.0.3 on Bambu Lab printers) require
# TLS session reuse on data connections and refuse full handshakes with
# "SSL connection failed: session reuse required". Stock libcurl (OpenSSL
# or GnuTLS) does not resume sessions on FTP data connections, so the
# bundled libcurl carries ftp-session-resume.patch.
#
# Usage:
#   ./build.sh                     # build for the host architecture
#   ./build.sh x86_64 arm64        # build for a specific architecture
set -euo pipefail

CURL_VERSION=8.21.0
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)
SRC_DIR=$(mktemp -d)
trap 'rm -rf "$SRC_DIR"' EXIT

targets=("$@")
if [ ${#targets[@]} -eq 0 ]; then
  targets=($(uname -m))
fi

for arch in "${targets[@]}"; do
  case "$arch" in
    x86_64|amd64) cc=gcc; cxx=g++; ;;
    arm64|aarch64)
      cc=aarch64-linux-gnu-gcc
      cxx=aarch64-linux-gnu-g++
      ;;
    *) echo "unsupported arch: $arch" >&2; exit 1 ;;
  esac

  echo "==> $arch: downloading curl-$CURL_VERSION"
  curl -fsSL "https://curl.se/download/curl-$CURL_VERSION.tar.xz" \
    -o "$SRC_DIR/curl.tar.xz"
  tar -xf "$SRC_DIR/curl.tar.xz" -C "$SRC_DIR"

  echo "==> $arch: applying ftp-session-resume.patch"
  patch -d "$SRC_DIR/curl-$CURL_VERSION" \
    -p1 < "$SCRIPT_DIR/ftp-session-resume.patch"

  echo "==> $arch: configuring (OpenSSL backend)"
  (
    cd "$SRC_DIR/curl-$CURL_VERSION"
    CC="$cc" CXX="$cxx" ./configure \
      --prefix="$SRC_DIR/install-$arch" \
      --with-openssl \
      --disable-manual \
      --disable-examples \
      --without-libpsl \
      --without-zlib \
      --disable-ldap \
      --disable-ldaps
    make -j"$(nproc)"
    make install
  )

  out_dir="$REPO_ROOT/native/linux/$arch"
  mkdir -p "$out_dir"
  install -m 0755 \
    "$SRC_DIR/install-$arch/lib/libcurl.so.4.8.0" \
    "$out_dir/libcurl.so"
  echo "==> installed $out_dir/libcurl.so"
done
