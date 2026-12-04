# syntax=docker/dockerfile:1
# osmo-minioperator: Osmocom stack + qosmo + c54x_exe + osmocom-bb, DSP run.
# Copyright (C) 2026 Bastien Baranoff
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Nothing is compiled: install.sh installs the .debs of one osmo-operator
# release, pinned by SHA-256 in debs.lock, then the DSP ROM. The same
# install.sh installs natively (sudo bash install.sh).

FROM ubuntu:24.04
ARG DEBIAN_FRONTEND=noninteractive
# Release the .debs come from (debs.lock holds their SHA-256).
ARG DEB_URL=https://github.com/bbaranoff/osmo-operator/releases/download/debs-17042026
# DSP ROM 3606 dump: full URLs, tried in order; the first one with the right SHA-256 wins.
ARG ROM_MIRRORS="https://gist.githubusercontent.com/bbaranoff/ba2746dd4fe6117475d95f791bf7df35/raw/16a4e486776315ecdf6c8972c58e877fa19785c5/calypso_dsp.txt https://www.freecalypso.org/pub/GSM/Calypso/dsp-rom-3606-dump.txt"
ENV container=docker \
    OSMO_IMAGE=1
SHELL ["/bin/bash", "-c"]

# Packages and ROM: only install.sh and debs.lock, so that a change of a script
# or a config does not download the .debs again.
COPY install.sh debs.lock /opt/GSM/osmo-minioperator/
RUN DEB_URL="$DEB_URL" ROM_MIRRORS="$ROM_MIRRORS" bash /opt/GSM/osmo-minioperator/install.sh --no-configs

# Frozen configs (single operator) + DSP bridge + scripts.
COPY configs/ /opt/GSM/osmo-minioperator/configs/
COPY pont/ /opt/GSM/osmo-minioperator/pont/
COPY lib/ /opt/GSM/osmo-minioperator/lib/
COPY run-dsp.sh start.sh verif.sh consoles.sh echotest.py echo-tmux.sh verif_rom.sh /opt/GSM/osmo-minioperator/
RUN bash /opt/GSM/osmo-minioperator/install.sh --configs-only

# The Osmocom versions are those of debs.lock; configs/versions-verifiees.txt is the
# list of the last verification: a difference is reported (STRICT_VERSIONS=1: fails).
ARG STRICT_VERSIONS=0
RUN grep -v '^#' /opt/GSM/osmo-minioperator/configs/versions-verifiees.txt | sort > /tmp/v-ref \
    && dpkg-query -W -f '${Package} ${Version}\n' $(cut -d' ' -f1 /tmp/v-ref) | sort > /tmp/v-img \
    && cp /tmp/v-img /opt/GSM/osmo-minioperator/versions-image.txt \
    && if diff -u /tmp/v-ref /tmp/v-img; then echo "versions: identical to the verified ones"; \
       else echo "WARNING: versions differ from the last verification (see above)"; \
            [ "$STRICT_VERSIONS" != 1 ]; fi \
    && rm -f /tmp/v-ref /tmp/v-img

# gdb console (consoles.sh): the layer1 ELF must have its symbols and sources.
# DW_AT_comp_dir = /opt/GSM/osmocom-bb/src/target/firmware; the ELF's sources
# are those of the firmware .deb (same commit): substitute-path. The build fails otherwise.
RUN gdb-multiarch -q -nx -batch \
        -iex 'set substitute-path /opt/GSM/osmocom-bb/src/target/firmware /opt/GSM/firmware' \
        -ex 'list l1a_l23_handler' -ex 'info source' \
        /opt/GSM/firmware/board/compal_e88/layer1.highram.elf | tee /tmp/gdb-list.txt \
    && grep -q 'void l1a_l23_handler(void)' /tmp/gdb-list.txt \
    && grep -q 'Located in /opt/GSM/firmware/layer1/l23_api.c' /tmp/gdb-list.txt \
    && rm -f /tmp/gdb-list.txt

# Audio: the host PulseAudio socket is mounted here by docker-run.sh.
ENV PULSE_SERVER=unix:/run/pulse/native

WORKDIR /opt/GSM/osmo-minioperator
ENTRYPOINT ["/opt/GSM/osmo-minioperator/start.sh"]
# Default: a shell, nothing starts (no tmux). tmux consoles: ./consoles.sh; echo test: ./echo-tmux.sh.
CMD ["/bin/bash"]
