CXX ?= g++
EIGEN_INC ?= /usr/include/eigen3
SRC := ../src
BUILD_DIR ?= .
CXXFLAGS += -std=c++17 -O2 -Wall -Wextra -I$(EIGEN_INC) -I$(SRC)

.PHONY: all clean
all: $(BUILD_DIR)/mlp_gpu

$(BUILD_DIR)/mlp_gpu: gpu_main.cpp opencl_profile.h $(SRC)/lector.cpp $(SRC)/mnist.h $(SRC)/runtime.h $(SRC)/checksum.h
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $(LDFLAGS) gpu_main.cpp $(SRC)/lector.cpp -o $@ $(LDLIBS) -lOpenCL

clean:
	rm -f "$(BUILD_DIR)/mlp_gpu"

$(BUILD_DIR)/roofline_gpu: roofline_gpu.cpp
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) $(LDFLAGS) $< -o $@ $(LDLIBS) -lOpenCL
