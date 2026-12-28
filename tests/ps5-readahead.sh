#!/bin/bash
# readahead with real files: what is in memory gets listed, and comes back from the drive
set -euo pipefail
python3 -B "$(dirname "$0")/test-readahead.py"
