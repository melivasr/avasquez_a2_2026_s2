# Makefile principal del proyecto Craft21/DL

ROOT := $(abspath ../..)
RTL := $(abspath .)
SCRIPTS := $(ROOT)/DL/scripts/fpga
JTAG_TCL := $(RTL)/Jtag/leer_resultados_jtag.tcl
BOARD := $(RTL)/board
DATASET_DIR ?= $(ROOT)/DL/data/mnist
REF_DIR ?= $(ROOT)/DL/resultados-generados/referencia
QUARTUS_BIN ?= $(shell \
	for d in /opt/intelFPGA_lite/*/quartus/bin /opt/altera/*/quartus/bin \
		/home/melissa/intelFPGA_lite/*/quartus/bin /home/melissa/altera/*/quartus/bin; do \
		[ -x "$$d/quartus_stp" ] && { echo "$$d"; break; }; \
	done)
PATH := $(QUARTUS_BIN):$(PATH)
export PATH

EPOCHS ?= 1
IMAGES ?= 2
DATASET_COUNT ?= 60000
TRAIN_DIR ?= $(REF_DIR)/m$(IMAGES)_hist
INSTANCE ?= 0
TIMEOUT_MS ?= 5000
RESTORE ?= $(REF_DIR)/m2_hist/m2_hist
CSV ?=
CHECKSUM ?= 0
EXPECTED ?=
PARAMS_BIN ?=
LFSR_BIN ?=
JTAG_MODE ?= bloque
AUTO ?= 0
RESET ?= 0
VERIFY ?= 0

.PHONY: all fpga-prep fpga-sim-train fpga-sim-placa fpga-compile \
	fpga-info fpga-load-dataset fpga-configure fpga-sdram-test fpga-results clean

all: fpga-info

# Genera pesos, vectores y precargas de la FPGA.
fpga-prep:
	mkdir -p "$(REF_DIR)"
	bash -lc 'set -euo pipefail; \
		repo="$(ROOT)"; rtl="$(RTL)"; work="$(REF_DIR)"; \
		mkdir -p "$$work/src" "$$work/sim"; \
		ln -sfn "$(ROOT)/DL/data" "$$work/data"; \
		cp "$(ROOT)/DL/src/"*.cpp "$(ROOT)/DL/src/"*.h "$(ROOT)/DL/src/Makefile" "$$work/src/"; \
		git -C "$(ROOT)" show 2a05695:DL/src/pesos_iniciales.bin > "$$work/src/pesos_iniciales.bin"; \
		make -C "$$work/src" emulador >/dev/null; \
		cd "$$work/sim"; \
		../src/emulador fixed 1 --n=$(IMAGES) --pesos=../src/pesos_iniciales.bin --redondeo=estocastico --vectores=m$(IMAGES)_hist > m$(IMAGES)_hist_emulador.log; \
		python3 "$(SCRIPTS)/gen_craft21_train.py" m$(IMAGES)_hist "$$work/m$(IMAGES)_hist" $(IMAGES); \
		cp m$(IMAGES)_hist_* "$$work/m$(IMAGES)_hist/"; \
		python3 "$(SCRIPTS)/preparar_craft21_quartus.py" "$$work/m$(IMAGES)_hist"'

# Simula el entrenamiento completo del CPU y el acelerador.
fpga-sim-train:
	@bash -lc 'set -euo pipefail; \
		work="$(REF_DIR)"; mkdir -p "$$work/src" "$$work/sim"; ln -sfn "$(ROOT)/DL/data" "$$work/data"; \
		cp "$(ROOT)/DL/src/"*.cpp "$(ROOT)/DL/src/"*.h "$(ROOT)/DL/src/Makefile" "$$work/src/"; \
		git -C "$(ROOT)" show 2a05695:DL/src/pesos_iniciales.bin > "$$work/src/pesos_iniciales.bin"; \
		make -C "$$work/src" emulador >/dev/null; \
		cd "$$work/sim"; \
		../src/emulador fixed 1 --n=$(IMAGES) --pesos=../src/pesos_iniciales.bin --redondeo=estocastico --vectores=m$(IMAGES)_hist > m$(IMAGES)_hist_emulador.log; \
		python3 "$(SCRIPTS)/gen_craft21_train.py" m$(IMAGES)_hist "$$work/m$(IMAGES)_hist" $(IMAGES); \
		cp m$(IMAGES)_hist_* "$$work/m$(IMAGES)_hist/"; \
		iverilog -g2012 -s tb_craft21_train -Ptb_craft21_train.N=$(IMAGES) "-Ptb_craft21_train.PRE=\"m$(IMAGES)_hist\"" -o "$$work/m$(IMAGES)_hist/train.vvp" \
			"$(RTL)"/cpu/{TOP,DE,IF,MEM,utils}/*.sv \
			"$(RTL)"/acelerador/{dl_periph,dl_avalon,motor_dl,lane_mac,rom_dataset,delta_out,sigmoide_lut}.sv \
			"$(RTL)/craft21_dl_top.sv" "$(RTL)/cpu/tb/tb_craft21_train.sv"; \
		cd "$$work/m$(IMAGES)_hist"; timeout 60s vvp train.vvp | tee simulacion.log'

# Simula el top de placa y el JTAG.
fpga-sim-placa:
	@bash -lc 'set -euo pipefail; \
		work="$(REF_DIR)/placa-simulacion"; mkdir -p "$$work"; \
		cd "$(BOARD)"; mapfile -t sources < <(grep "^set_global_assignment" de1_soc_craft21.qsf | grep "SYSTEMVERILOG_FILE" | cut -d" " -f4); \
		iverilog -g2012 -DSYNTHESIS=1 -s tb_de1_soc_craft21 -o "$$work/placa.vvp" "$${sources[@]}" ../cpu/tb/tb_de1_soc_craft21.sv; \
		tclsh "$(JTAG_TCL)" --self-test; \
		for caso in "1 2" "2 1"; do read -r epocas imagenes <<< "$$caso"; \
			cd "$(BOARD)"; timeout 60s vvp "$$work/placa.vvp" "+EPOCAS=$$epocas" "+IMAGENES=$$imagenes" | tee "$$work/e$$epocas-n$$imagenes.log"; \
		done'

fpga-compile:
	cd "$(BOARD)" && quartus_sh --flow compile de1_soc_craft21 -c de1_soc_craft21
	cd "$(BOARD)" && sha256sum -c --quiet output_files/compilacion.sha256

fpga-info:
	quartus_stp -t "$(JTAG_TCL)" --instancia $(INSTANCE) --info 1 --reset-run $(RESET) --jtag-mode $(JTAG_MODE)

fpga-load-dataset:
	quartus_stp -t "$(JTAG_TCL)" --instancia $(INSTANCE) --timeout-ms $(TIMEOUT_MS) \
		--load-dataset 1 --dataset-dir "$(DATASET_DIR)" --dataset-count $(DATASET_COUNT) \
		--verify-dataset $(VERIFY) --jtag-mode $(JTAG_MODE)

# MNIST ya debe estar en SDRAM. Tcl restaura antes de habilitar la corrida.
fpga-configure:
	@test -n "$(strip $(RESTORE))" || { echo "Indique RESTORE con el prefijo de las precargas del SOF." >&2; exit 1; }
	quartus_stp -t "$(JTAG_TCL)" --instancia $(INSTANCE) --timeout-ms $(TIMEOUT_MS) \
		--epochs $(EPOCHS) --images $(IMAGES) --restore "$(RESTORE)" \
		--reset-run $(AUTO) --start $(AUTO) --jtag-mode $(JTAG_MODE)

fpga-sdram-test:
	quartus_stp -t "$(JTAG_TCL)" --instancia $(INSTANCE) --timeout-ms $(TIMEOUT_MS) --sdram-test 1 --jtag-mode $(JTAG_MODE)

fpga-results:
	quartus_stp -t "$(JTAG_TCL)" --instancia $(INSTANCE) --timeout-ms $(TIMEOUT_MS) \
		$(if $(CSV),--csv "$(CSV)") $(if $(CHECKSUM),--checksum $(CHECKSUM)) \
		$(if $(EXPECTED),--expected "$(EXPECTED)") $(if $(PARAMS_BIN),--params-bin "$(PARAMS_BIN)") \
		$(if $(LFSR_BIN),--lfsr-bin "$(LFSR_BIN)") --automated $(AUTO) --jtag-mode $(JTAG_MODE)

clean:
	rm -f "$(REF_DIR)/m$(IMAGES)_hist/"train.vvp \
		"$(REF_DIR)/placa-simulacion/"placa.vvp
