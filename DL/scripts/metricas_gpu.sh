#!/bin/bash
# metricas_gpu.sh (v2) -- mide baseline y GPU y escribe CSV para resumir.py
# Ejecutar DESDE la carpeta de los binarios (donde existe ../data/mnist):
#   cd src && OUT=../resultados BASE=./main GPU=./mlp_gpu ../scripts/metricas_gpu.sh
#
# Protocolo (por los dos regimenes de velocidad de la iGPU, ver notas):
#   * calentamiento de WARM_S segundos antes de medir (el DPM tarda ~4-5 s en subir)
#   * R rondas; en cada ronda se corre CADA configuracion una vez, en orden
#     aleatorio reproducible (SHUFFLE=1), para que ninguna config quede atada a un regimen
#   * cada corrida se guarda con su marca de tiempo; el regimen se clasifica en resumir.py
#   * valida secuencial == paralelo (diferencia maxima de parametros) y un
#     entrenamiento largo (VAL_E epocas) donde el accuracy si sube
# Variables: E R WARM_S NS PS GS HS N_REF VAL_E PROFILE SHUFFLE OUT BASE GPU
#   HS = pares "H1,H2" de ancho de capas ocultas (def. 784-H1-H2-10)
set -u
export LC_ALL=C
BASE=${BASE:-./main}; GPU=${GPU:-./mlp_gpu}
E=${E:-5}; R=${R:-5}; WARM_S=${WARM_S:-6}
NS=${NS:-"100 500 1000 2000"}; PS=${PS:-"32 64 128 256"}; GS=${GS:-"1 10 100"}
HS=${HS:-"32,16 64,32 128,64 256,128 512,256"}
N_REF=${N_REF:-100}; VAL_E=${VAL_E:-30}; PROFILE=${PROFILE:-0}; SHUFFLE=${SHUFFLE:-1}
OUT=${OUT:-resultados}; mkdir -p "$OUT"
export RUSTICL_ENABLE=${RUSTICL_ENABLE:-radeonsi} DL_QUIET=1 DL_SYNC=1 DL_NOSAVE=1
D1=128; D2=64

# ---------- estado del sistema (para declararlo en el paper) ----------
{
  echo "fecha: $(date -Is)"
  echo "kernel: $(uname -r)"
  echo "ac_online: $(cat /sys/class/power_supply/AC*/online 2>/dev/null | tr '\n' ' ')"
  echo "governor: $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null)"
  echo "perfil: $(powerprofilesctl get 2>/dev/null)"
  echo "dpm_level: $(cat /sys/class/drm/card*/device/power_dpm_force_performance_level 2>/dev/null | tr '\n' ' ')"
  echo "binarios: BASE=$BASE GPU=$GPU"
  echo "params: E=$E R=$R WARM_S=$WARM_S NS=$NS PS=$PS GS=$GS HS=$HS N_REF=$N_REF VAL_E=$VAL_E PROFILE=$PROFILE SHUFFLE=$SHUFFLE"
  echo "git: $(git rev-parse --short HEAD 2>/dev/null)"
} > "$OUT/meta.txt"
grep -q "dpm_level: .*high" "$OUT/meta.txt" || echo "AVISO: power_dpm_force_performance_level no es 'high'" >&2

CRUDO="$OUT/crudo.csv"; VAL="$OUT/validacion.csv"
echo "ts,ronda,exp,version,N,epocas,P,G,H1,H2,tiempo_us,kernel_us" > "$CRUDO"
echo "N,H1,H2,epocas,mse_cpu,acc_cpu,mse_gpu,acc_gpu,max_diff,ok_1e-5" > "$VAL"

# ---------- configuraciones: exp version N P G H1 H2 ----------
CONF=()
add() { CONF+=("$*"); }
for n in $NS; do add N cpu $n 1 1 $D1 $D2; add N gpu $n 128 100 $D1 $D2; done
add P cpu $N_REF 1 1 $D1 $D2
for p in $PS; do add P gpu $N_REF $p 100 $D1 $D2; done
add G cpu $N_REF 1 1 $D1 $D2
for g in $GS; do add G gpu $N_REF 128 $g $D1 $D2; done
for h in $HS; do add H cpu $N_REF 1 1 ${h%,*} ${h#*,}; add H gpu $N_REF 128 100 ${h%,*} ${h#*,}; done

# ---------- una corrida: devuelve fila CSV ----------
run_cfg() {  # exp ver N P G H1 H2 ronda
  local exp=$1 ver=$2 n=$3 p=$4 g=$5 h1=$6 h2=$7 r=$8
  local bin=$BASE envs=(DL_SAMPLES=$n DL_H1=$h1 DL_H2=$h2)
  if [ "$ver" = gpu ]; then
    bin=$GPU; envs+=(DL_LOCAL=$p DL_GROUP=$g)
    [ "$PROFILE" = 1 ] && envs+=(DL_PROFILE=1)
  fi
  local err out t k; err=$(mktemp)
  out=$(env "${envs[@]}" "$bin" "$E" 2>"$err")
  t=$(echo "$out" | awk '/Tiempo/ {print $3}')
  k=$(grep -o 'suma kernels: [0-9.e+]*' "$err" | awk '{print $3}')
  [ -z "$t" ] && echo "FALLO: $exp $ver N=$n P=$p G=$g H=$h1,$h2" >&2
  rm -f "$err"
  echo "$(date +%s),$r,$exp,$ver,$n,$E,$p,$g,$h1,$h2,${t:-NA},${k:-NA}" >> "$CRUDO"
}

calentar() {
  local fin=$((SECONDS + WARM_S))
  while [ $SECONDS -lt $fin ]; do
    env DL_SAMPLES=100 "$GPU" 2 >/dev/null 2>&1
    env DL_SAMPLES=100 "$BASE" 2 >/dev/null 2>&1
  done
}

echo "Calentando ${WARM_S}s..." >&2; calentar
for r in $(seq "$R"); do
  echo "Ronda $r/$R (${#CONF[@]} configuraciones)" >&2
  if [ "$SHUFFLE" = 1 ]; then
    mapfile -t ORD < <(printf '%s\n' "${CONF[@]}" | shuf --random-source=<(yes "$r"))
  else
    ORD=("${CONF[@]}")
  fi
  for c in "${ORD[@]}"; do run_cfg $c "$r"; done
done

# ---------- validacion secuencial == paralelo ----------
valida() {  # N H1 H2 epocas
  local n=$1 h1=$2 h2=$3 e=$4
  local ref="$OUT/ref_${n}_${h1}_${h2}.bin" c g d ok gout
  c=$(env -u DL_QUIET DL_SAMPLES=$n DL_H1=$h1 DL_H2=$h2 DL_PARAMS="$ref" "$BASE" "$e" 2>/dev/null \
      | awk '/MSE promedio/ {m=$3; a=$6} END {sub("%","",a); print m","a}')
  gout=$(env -u DL_QUIET DL_SAMPLES=$n DL_H1=$h1 DL_H2=$h2 DL_REF="$ref" DL_LOCAL=128 DL_GROUP=100 "$GPU" "$e" 2>/dev/null)
  g=$(echo "$gout" | awk '/MSE promedio/ {m=$3; a=$6} END {sub("%","",a); print m","a}')
  d=$(echo "$gout" | awk '/^  [Wb][123]:/ {if ($2+0>m) m=$2+0; n++} END {print (n? m : "NA")}')
  ok=$(awk -v d="$d" 'BEGIN {print (d!="NA" && d+0<1e-5)?1:0}')
  echo "$n,$h1,$h2,$e,$c,$g,$d,$ok" >> "$VAL"
  [ "$h1,$h2" = "$D1,$D2" ] || rm -f "$ref"     # solo se conservan las referencias de ancho por defecto
}
for n in $NS; do valida $n $D1 $D2 $E; done
for h in $HS; do valida $N_REF ${h%,*} ${h#*,} $E; done
valida $N_REF $D1 $D2 $VAL_E

echo "Listo: $CRUDO $VAL $OUT/meta.txt (siguiente: python3 resumir.py $OUT)" >&2