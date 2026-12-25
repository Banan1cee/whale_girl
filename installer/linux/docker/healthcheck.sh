#!/bin/sh
set -eu

export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/whale-girl}"
export WHALE_CONFIG_HOME="${WHALE_CONFIG_HOME:-/config}"
export WHALE_DATA_HOME="${WHALE_DATA_HOME:-/data}"

python3 -B -m bridge_linux.cli status
