#!/usr/bin/env bash
# Copyright (c) 2026 Ekorau LLC
# nodus/host/build-envelope.sh — builds a no-jaguar firmware envelope whose sole
# boot container is the Porta supervisor.
#
# Produces firmware-esp32.envelope at the nodus package root with the supervisor
# installed (trigger=boot, default). The envelope carries NO gateway address — the
# supervisor reads it from firmware.config["porta"], which is PROVISIONED AT FLASH
# TIME (alongside WiFi), not baked into the envelope.
#
# IMPORTANT (HW-verified 2026-06-03): `jag flash` overwrites the device config with
# its own (WiFi + jag identity), so a baked envelope property does NOT survive it.
# Provision the gateway address + WiFi together via the firmware tool's --config
# channel (the same channel `nodus flash` will use). Create a device.json:
#
#   { "wifi":  { "wifi.ssid": "<SSID>", "wifi.password": "<PW>" },
#     "porta": { "gateway.host": "192.168.0.175", "gateway.port": 6969 } }
#
# then flash:
#
#   toit tool firmware -e build/firmware-esp32.envelope flash \
#     --config device.json --port /dev/ttyUSB0
#
# (A plain `jag flash … --wifi-ssid … --wifi-password …` brings up WiFi but leaves
#  the node UNPROVISIONED for the gateway, so it logs "not provisioned" and sleeps.)
#
# Requires toit + jag on PATH at SDK v2.0.0-alpha.192 (the envelope is matched to
# that SDK; a mismatch fails at install or boot).
#
# Word size: classic ESP32 (Xtensa) images are 32-bit here — confirmed empirically
# (a -m64 image is rejected by `container install` on this SDK's firmware-esp32).
set -euo pipefail

SDK_VERSION="v2.0.0-alpha.192"
# All build artifacts go under build/ (gitignored) to keep the repo root clean.
BUILD_DIR="build"
ENV="$BUILD_DIR/firmware-esp32.envelope"

# Run from the nodus package root (parent of host/), regardless of invocation dir
# or whether nodus is a subdir of a monorepo or its own repo.
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -p "$BUILD_DIR"

# 1. Prebuilt, SDK-matched envelope (downloaded once; reused if present).
if [ ! -f "$ENV" ]; then
  echo "downloading $ENV ($SDK_VERSION)..."
  curl -fL -o "$ENV.gz" \
    "https://github.com/toitlang/envelopes/releases/download/$SDK_VERSION/firmware-esp32.envelope.gz"
  gunzip -f "$ENV.gz"
fi

# 2. Supervisor → 32-bit binary image (classic ESP32 is 32-bit). Keep the
#    snapshot for crash decoding (`toit decode -s build/supervisor.snapshot <blob>`).
toit compile -s -o "$BUILD_DIR/supervisor.snapshot" src/supervisor.toit
toit tool snapshot-to-image -m32 --format=binary -o "$BUILD_DIR/supervisor.image" "$BUILD_DIR/supervisor.snapshot"

# 3. Install the supervisor as a boot container (default trigger=boot).
toit tool firmware -e "$ENV" container install supervisor "$BUILD_DIR/supervisor.image"

# 4. Show contents (expect 'supervisor' present, no 'jaguar').
toit tool firmware -e "$ENV" show

echo
echo "Built $ENV (under $BUILD_DIR/). Provision the gateway address + WiFi at flash time via --config"
echo "(jag flash drops baked properties). See the header of this script for device.json."
