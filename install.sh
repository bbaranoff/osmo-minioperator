#!/usr/bin/env bash
# Copyright (C) 2026 Bastien Baranoff
# SPDX-License-Identifier: GPL-3.0-or-later
# install.sh - osmo-minioperator, install from the release .debs (Ubuntu 24.04)
# ─────────────────────────────────────────────────────────────────────────────
# The SAME script builds the Docker image (Dockerfile) and installs natively:
# nothing is compiled. Everything comes from one release of osmo-operator,
# pinned by SHA-256 in debs.lock:
#
#   Osmocom network stack  OBS osmocom:latest packages, frozen in the release
#   /opt/GSM/qosmo         QEMU Calypso (qemu-system-arm, qosmo) + qosmocon
#   /opt/GSM/c54x_exe      the C54x outside QEMU (c54x_exe, dspcon, harvard.sh, tic54x binutils)
#   /opt/GSM/firmware      the osmocom-bb layer1 firmware (ELF + sources for gdb)
#   /opt/GSM/osmocom-bb    mobile, osmocon
# then the DSP mask-ROM (TI code, not in any .deb), then the frozen configs.
#
#   sudo bash install.sh                 everything
#   sudo bash install.sh --no-configs    everything but step 5 (Docker: configs in a later layer)
#   sudo bash install.sh --configs-only  step 5 only
# Variables: DEB_URL (release to download from), DEB_DIR (directory already holding
# the .debs: no download), ROM_MIRRORS, ROM_DUMP (local dsp-rom-3606-dump.txt).
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT=/opt/GSM
DEB_URL=${DEB_URL:-https://github.com/bbaranoff/osmo-operator/releases/download/debs-17042026}
DEB_DIR=${DEB_DIR:-}
# DSP ROM 3606 dump (published by FreeCalypso): URLs tried in order; the first
# one with the right SHA-256 wins, so the source does not matter.
ROM_MIRRORS=${ROM_MIRRORS:-https://gist.githubusercontent.com/bbaranoff/ba2746dd4fe6117475d95f791bf7df35/raw/16a4e486776315ecdf6c8972c58e877fa19785c5/calypso_dsp.txt https://www.freecalypso.org/pub/GSM/Calypso/dsp-rom-3606-dump.txt}
ROM_DUMP=${ROM_DUMP:-}
CALYPSO_DSP_SHA256=${CALYPSO_DSP_SHA256:-e35798f50fd0a29aa61cd53e417c010d7f172582c7bc055211daab8af1e05470}
export DEBIAN_FRONTEND=noninteractive

ETAPES=all
case "${1:-}" in
    --no-configs)   ETAPES=paquets ;;
    --configs-only) ETAPES=configs ;;
    "") ;;
    -h|--help) sed -n '4,22p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
esac

log() { echo -e "\n\033[1;36m== $* ==\033[0m"; }

if [ "$(id -u)" -ne 0 ]; then
    echo "Run as root (sudo bash install.sh)." >&2
    exit 1
fi

if [ "$ETAPES" != configs ]; then
# ── 1. Ubuntu packages: runtime of the release binaries + the stack's tools ──
# The osmo-build-* and c54x-exe .debs declare no dependency: their runtime
# libraries are listed here (the direct NEEDED entries of qemu-system-arm, qosmocon,
# c54x_exe, dspcon, isa_test, mobile, osmocon, libosmogapk and the tic54x binutils;
# step 3 checks that nothing is missing).
log "Ubuntu packages"
apt-get update
apt-get install -y --no-install-recommends \
    ca-certificates curl python3 python3-numpy python3-scipy \
    libasound2t64 libbz2-1.0 libcurl3t64-gnutls libglib2.0-0t64 libgnutls30t64 libgsm1 \
    libjack-jackd2-0 libpixman-1-0 libpng16-16t64 libpulse0 libsasl2-2 libsdl2-2.0-0 \
    libslirp0 libsnappy1v5 libsndio7.0 libtalloc2 libudev1 liburing2 libusb-1.0-0 \
    libzstd1 zlib1g \
    iproute2 procps psmisc util-linux socat telnet tmux gdb-multiarch ttyd \
    asterisk asterisk-core-sounds-en pulseaudio pulseaudio-utils

# ── 2. The release .debs, checked against debs.lock, installed in one go ─────
log "release .debs ($DEB_URL)"
LOCK="$HERE/debs.lock"
[ -r "$LOCK" ] || { echo "missing: $LOCK" >&2; exit 1; }
TMP_DEBS="$(mktemp -d)"
trap 'rm -rf "$TMP_DEBS"' EXIT
while read -r sum nom; do
    case "$sum" in ''|\#*) continue ;; esac
    if [ -n "$DEB_DIR" ] && [ -r "$DEB_DIR/$nom" ]; then
        cp "$DEB_DIR/$nom" "$TMP_DEBS/"
    else
        echo "  $nom"
        curl -fsSL --retry 2 -o "$TMP_DEBS/$nom" "$DEB_URL/$nom"
    fi
done < "$LOCK"
( cd "$TMP_DEBS" && grep -v '^#' "$LOCK" | sha256sum -c --quiet - ) \
    || { echo "a .deb does not match debs.lock - giving up" >&2; exit 1; }
echo "  $(grep -vc '^#' "$LOCK") .debs: SHA-256 as in debs.lock"
apt-get install -y --no-install-recommends "$TMP_DEBS"/*.deb
rm -rf "$TMP_DEBS"; trap - EXIT
rm -rf /var/lib/apt/lists/*
# osmocom-bb installs nothing in the PATH: expose `mobile`.
ln -sf "$ROOT/osmocom-bb/src/host/layer23/src/mobile/mobile" /usr/local/bin/mobile
ldconfig

# ── 3. Every binary of the chain finds its libraries ─────────────────────────
log "libraries of the chain"
manque=0
for b in /usr/local/bin/qemu-system-arm "$ROOT/qosmo/build/tools/qosmocon/qosmocon" \
         "$ROOT/c54x_exe/c54x_exe" "$ROOT/c54x_exe/dspcon" /usr/local/bin/mobile \
         "$ROOT/osmocom-bb/src/host/osmocon/osmocon" "$ROOT/c54x_exe/build-tic54x/binutils/objdump"; do
    [ -x "$b" ] || { echo "  MISSING: $b"; manque=1; continue; }
    if ldd "$b" | grep -q 'not found'; then
        echo "  $b:"; ldd "$b" | grep 'not found'; manque=1
    fi
done
[ "$manque" = 0 ] || { echo "the chain is incomplete (above)" >&2; exit 1; }
echo "  all found"

# ── 4. DSP mask-ROM 3606 (TI code, published by FreeCalypso) ────────────────
log "DSP ROM 3606"
ROM_SRC="$(mktemp -d)"; ok=0
if [ -n "$ROM_DUMP" ]; then
    cp "$ROM_DUMP" "$ROM_SRC/dsp-rom-3606-dump.txt"
    echo "$CALYPSO_DSP_SHA256  $ROM_SRC/dsp-rom-3606-dump.txt" | sha256sum -c - && ok=1
else
    for url in $ROM_MIRRORS; do
        echo "DSP ROM: trying $url"
        curl -fsSL --retry 2 -o "$ROM_SRC/dsp-rom-3606-dump.txt" "$url" \
            && echo "$CALYPSO_DSP_SHA256  $ROM_SRC/dsp-rom-3606-dump.txt" | sha256sum -c - \
            && { ok=1; break; } || true
    done
fi
[ "$ok" = 1 ] || { echo "DSP ROM: no copy with the expected SHA-256 (${ROM_DUMP:-$ROM_MIRRORS}) - giving up" >&2; exit 1; }
FREECALYPSO_URL="file://$ROM_SRC" bash "$ROOT/c54x_exe/rom/fetch-rom.sh" --dest "$ROOT" --dest "$ROOT/c54x_exe/rom"
mv "$ROM_SRC/dsp-rom-3606-dump.txt" "$ROOT/calypso_dsp.txt"; rmdir "$ROM_SRC"
cp "$ROOT/calypso_dsp.txt" "$ROOT/c54x_exe/rom/calypso_dsp.txt"
fi

# ── 5. Frozen configs (single operator) ──────────────────────────────────────
if [ "$ETAPES" != paquets ]; then
log "Frozen configs -> /etc/osmocom, /etc/asterisk"
install -d /etc/osmocom /var/lib/osmocom /var/log/osmocom /root/.osmocom/bb /etc/asterisk
cp "$HERE/configs/"*.cfg /etc/osmocom/
cp "$HERE/configs/mobile.cfg" /root/.osmocom/bb/mobile.cfg
cp "$HERE/configs/asterisk/"* /etc/asterisk/
chmod +x "$HERE"/*.sh "$HERE/pont/norf.py" 2>/dev/null || true
log "Done. Start the operator in DSP mode: $HERE/run-dsp.sh"
fi
