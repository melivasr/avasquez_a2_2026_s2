IMAGES ?= 10000
REPETITIONS ?= 20
IMAGES_LIST ?= 100,500,1000,2500,5000,10000,20000,30000,60000
CHECKPOINTS ?= 1,5,10,15,20,25,30
TIMEOUT_MS ?= 900000
WARMUP ?= $(or $(GPU_WARMUP),1)
EXPERIMENT := python3 DL/scripts/experimentos.py
GPU_EFFICIENCY = $(if $(GPU_P),--gpu-p $(GPU_P)) $(if $(GPU_P_BASIS),--gpu-p-basis "$(GPU_P_BASIS)")
benchmark-gpu scalability-gpu: MODEL_OPTIONS = $(GPU_EFFICIENCY)
OPTIONS = --images $(IMAGES) --epochs $(EPOCHS) --checkpoints $(CHECKPOINTS) \
	--timeout-ms $(TIMEOUT_MS) --warmup $(WARMUP) $(if $(RESTORE),--restore "$(RESTORE)") $(if $(SOF),--sof "$(SOF)")

.PHONY: benchmark-sequential benchmark-simd benchmark-fpga benchmark-gpu summarize-gpu scalability-sequential scalability-simd scalability-gpu scalability-fpga validate-fpga profile-sequential profile-simd profile-gpu validate-simd validate-gpu import-profile report
.NOTPARALLEL:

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
PERF_FP64 ?= 0
profile-sequential profile-simd: EPOCHS ?= 30
profile-sequential profile-simd:
	$(EXPERIMENT) profile --model $(@:profile-%=%) $(OPTIONS) --repetitions $(REPETITIONS) \
		--perf-events "$(PERF_EVENTS)" $(if $(filter 1,$(PERF_FP64)),--perf-fp64) $(if $(CPU),--cpu $(CPU)) $(if $(CAMPAIGN),--campaign "$(CAMPAIGN)")


validate-simd validate-gpu: EPOCHS ?= 30
validate-simd validate-gpu:
	$(EXPERIMENT) validate --model $(@:validate-%=%) $(OPTIONS) --repetitions 1

EXPERIMENT_GPU ?= A
profile-gpu: EPOCHS ?= $(if $(filter B,$(EXPERIMENT_GPU)),5,30)
profile-gpu:
	$(EXPERIMENT) profile --model gpu --experiment $(EXPERIMENT_GPU) $(OPTIONS) \
		--images-list $(IMAGES_LIST) --repetitions $(REPETITIONS) $(if $(CAMPAIGN),--campaign "$(CAMPAIGN)")

import-profile:
	$(EXPERIMENT) import-profile --model "$(MODEL)" --campaign "$(CAMPAIGN)" --profile-csv "$(PROFILE_CSV)"
