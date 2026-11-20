#!/bin/bash
#
# fetch-wgpu.sh — CWGPU.xcframework now lives in the WGPUKit package (../WGPUKit); this forwards to its script.
#
set -euo pipefail
KIT="$(cd "$(dirname "$0")/../../WGPUKit" && pwd)"
exec bash "${KIT}/Scripts/fetch-wgpu.sh" "$@"
