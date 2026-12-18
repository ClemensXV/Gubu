#!/bin/bash
# Copy and move across volume borders, as a grid: every source volume against
# every destination volume (internal disk, APFS, case-sensitive APFS, HFS+,
# exFAT, FAT32). The volumes are small disk images made for the run; no
# administrator rights are needed and nothing shows up in the Finder.
#
# Usage: Scripts/volume-test.sh
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
swift run -c release GubuSelfTest --volumes
