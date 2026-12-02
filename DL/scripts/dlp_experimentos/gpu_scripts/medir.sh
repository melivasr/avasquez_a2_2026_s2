#!/bin/bash
# Uso: bash medir.sh [imagenes [epocas [repeticiones]]]
set -eu
if [ "$#" -gt 3 ]; then
  echo "Uso: bash medir.sh [imagenes [epocas [repeticiones]]]" >&2
  exit 2
fi
dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
exec bash "$dir/metricas_gpu.sh" benchmark \
  "IMAGES=${1:-10000}" "EPOCHS=${2:-30}" "REPETITIONS=${3:-20}"
