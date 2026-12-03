IMAGES ?= 10000
REPETITIONS ?= 20
IMAGES_LIST ?= 100,500,1000,2500,5000,10000,20000,30000,60000
CHECKPOINTS ?= 1,5,10,15,20,25,30
TIMEOUT_MS ?= 900000
WARMUP ?= $(or $(GPU_WARMUP),1)
EXPERIMENT := python3 DL/scripts/experimentos.py
ifeq ($(GPU_P),128)
GPU_P_BASIS ?= 128 work-items del grupo OpenCL
endif
GPU_EFFICIENCY = $(if $(GPU_P),--gpu-p $(GPU_P)) $(if $(GPU_P_BASIS),--gpu-p-basis "$(GPU_P_BASIS)")
benchmark-gpu scalability-gpu: MODEL_OPTIONS = $(GPU_EFFICIENCY)
OPTIONS = --images $(IMAGES) --epochs $(EPOCHS) --checkpoints $(CHECKPOINTS) \
	--timeout-ms $(TIMEOUT_MS) --warmup $(WARMUP) $(if $(RESTORE),--restore "$(RESTORE)") $(if $(SOF),--sof "$(SOF)")

.PHONY: benchmark-sequential benchmark-simd benchmark-fpga benchmark-gpu summarize-gpu scalability-sequential scalability-simd scalability-gpu scalability-fpga validate-fpga profile-sequential profile-simd profile-gpu validate-simd validate-gpu import-profile report
.NOTPARALLEL:

.PHONY: run-sequential run-simd run-gpu fpga-info fpga-load fpga-setup fpga-checksum
run-sequential run-simd run-gpu fpga-load fpga-setup: IMAGES = 1000
run-sequential run-simd run-gpu fpga-setup: EPOCHS = 2
fpga-checksum: TIMEOUT_MS = 120000

run-sequential:
	$(MAKE) -C DL/src main
	cd DL/src && DL_SEED=1 DL_SAMPLES=$(IMAGES) DL_NOSAVE=1 ./main $(EPOCHS)

run-simd:
	$(MAKE) -C DL/simd main_simd
	cd DL/simd && DL_SEED=1 DL_SAMPLES=$(IMAGES) ./main_simd $(EPOCHS)

run-gpu:
	$(MAKE) -C DL/gpu mlp_gpu
	cd DL/gpu && DL_SEED=1 DL_SAMPLES=$(IMAGES) ./mlp_gpu $(EPOCHS)

fpga-info:
	$(MAKE) -C DL/rtl fpga-info

fpga-load:
	$(MAKE) -C DL/rtl fpga-load-dataset DATASET_COUNT=$(IMAGES)

fpga-setup:
	$(MAKE) -C DL/rtl fpga-configure AUTO=0 IMAGES=$(IMAGES) EPOCHS=$(EPOCHS)

fpga-checksum:
	output_dir=$$(mktemp -d) && $(MAKE) -C DL/rtl fpga-results AUTO=0 \
		TIMEOUT_MS=$(TIMEOUT_MS) PARAMS_BIN="$$output_dir/parametros-fpga.bin"

benchmark-sequential benchmark-simd benchmark-fpga benchmark-gpu:
	$(EXPERIMENT) measure --model $(@:benchmark-%=%) $(OPTIONS) $(MODEL_OPTIONS) --repetitions $(REPETITIONS)

benchmark-sequential benchmark-simd benchmark-fpga benchmark-gpu: EPOCHS ?= 30
scalability-sequential scalability-simd scalability-gpu scalability-fpga: EPOCHS ?= 5
validate-fpga: EPOCHS ?= 1
scalability-sequential scalability-simd scalability-gpu scalability-fpga:
	$(EXPERIMENT) measure --model $(@:scalability-%=%) --experiment B $(OPTIONS) \
		--images-list $(IMAGES_LIST) $(MODEL_OPTIONS) --repetitions $(REPETITIONS)

validate-fpga: IMAGES = 1000
validate-fpga:
	$(EXPERIMENT) validate $(OPTIONS) --repetitions 1

summarize-gpu:
	@test -n "$(strip $(GPU_RESULTS))" || { echo "Indica GPU_RESULTS con la carpeta de la campaña." >&2; exit 1; }
	python3 DL/scripts/dlp_experimentos/gpu_scripts/resumir.py "$(GPU_RESULTS)"

report:
	$(EXPERIMENT) report


PERF_EVENTS ?= cycles,instructions,cache-references,cache-misses
CPU ?= 0
EXPERIMENT_GPU ?= A
profile-sequential profile-simd profile-gpu: EPOCHS ?= $(if $(filter B,$(EXPERIMENT_GPU)),5,30)
profile-sequential profile-simd profile-gpu:
	$(EXPERIMENT) profile --model $(@:profile-%=%) --experiment $(if $(filter profile-gpu,$@),$(EXPERIMENT_GPU),A) \
		$(OPTIONS) --images-list $(IMAGES_LIST) --repetitions $(REPETITIONS) --cpu $(CPU) \
		--perf-events "$(PERF_EVENTS)" $(if $(CAMPAIGN),--campaign "$(CAMPAIGN)") \
		$(if $(PROFILE_BIN),--profile-bin "$(PROFILE_BIN)") $(if $(VTUNE),--vtune "$(VTUNE)") \
		$(if $(filter 1,$(PROFILE_SMOKE)),--profile-smoke)

validate-simd validate-gpu: EPOCHS ?= 30
validate-simd validate-gpu:
	$(EXPERIMENT) validate --model $(@:validate-%=%) $(OPTIONS) --repetitions 1

import-profile:
	$(EXPERIMENT) import-profile --model "$(MODEL)" --campaign "$(CAMPAIGN)" --profile-csv "$(PROFILE_CSV)"
