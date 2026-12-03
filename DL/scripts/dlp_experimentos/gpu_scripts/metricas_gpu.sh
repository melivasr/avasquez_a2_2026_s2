#!/bin/bash
# Usa las mismas campañas que el Makefile raíz.
set -eu
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../../.." && pwd)
case "${1:-benchmark}" in
  benchmark|scalability) modo=${1:-benchmark}; if [ "$#" -gt 0 ]; then shift; fi ;;
  *) echo "Uso: bash metricas_gpu.sh [benchmark|scalability] [VARIABLE=valor ...]" >&2; exit 2 ;;
esac
exec make -C "$root" "$modo-gpu" "$@"
