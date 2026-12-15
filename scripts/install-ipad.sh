#!/bin/bash
# Compatibilidad con scripts/install-ipad.sh [libreta|lienzo|lecturas|all]
set -eu
if [ "$#" -eq 0 ]; then set -- all; fi
exec python3 "$(dirname "$0")/install.py" --platform ipad "$@"
