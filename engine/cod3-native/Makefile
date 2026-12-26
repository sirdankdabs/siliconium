# Siliconium COD3 Native ARM64 Engine — Zero-External-Dependency Makefile
# Compiles strictly with Apple Clang + native macOS frameworks (no Xcode MetalToolchain needed).

CXX      := clang++
PYTHON   := python3 -B

BUILD_DIR := build
OBJ_DIR   := $(BUILD_DIR)/obj
GEN_DIR   := $(BUILD_DIR)/generated
BIN_DIR   := $(BUILD_DIR)/bin

MINOS_FLAGS       ?= -mmacosx-version-min=15.0
FILE_PREFIX_FLAGS ?= -ffile-prefix-map=$(CURDIR)=.
ARCH_FLAGS        := -arch arm64 $(MINOS_FLAGS)
OPT_FLAGS         ?= -O3 -fno-omit-frame-pointer
WARN_FLAGS        := -Wall -Wextra -Wno-unused-parameter
COMMON_INC        := -Iinclude -I$(GEN_DIR)

CXXFLAGS    := $(ARCH_FLAGS) $(FILE_PREFIX_FLAGS) -std=c++20 $(OPT_FLAGS) $(WARN_FLAGS) $(COMMON_INC)
OBJCXXFLAGS := $(ARCH_FLAGS) $(FILE_PREFIX_FLAGS) -std=c++20 -fobjc-arc $(OPT_FLAGS) $(WARN_FLAGS) $(COMMON_INC)

FRAMEWORKS_GS := -framework Metal -framework MetalFX -framework Foundation -framework QuartzCore \
                 -framework CoreGraphics -framework ImageIO
FRAMEWORKS_ALL := $(FRAMEWORKS_GS) -framework Cocoa -framework AudioToolbox \
                  -framework GameController -framework CoreHaptics -framework IOKit -lz

HEADERS := $(wildcard include/cod3/*.hpp)
SHADER_SRC := src/shaders.metal
SHADER_HDR := $(GEN_DIR)/shaders_metal_src.hpp

# Subsystem object files
OBJ_MEM      := $(OBJ_DIR)/memory.o
OBJ_EE       := $(OBJ_DIR)/ee_interp.o $(OBJ_DIR)/ee_jit_arm64.o
OBJ_VU_BUS   := $(OBJ_DIR)/vu_interp.o $(OBJ_DIR)/vu_jit_arm64.o \
                $(OBJ_DIR)/dmac.o $(OBJ_DIR)/vif.o $(OBJ_DIR)/gif.o
OBJ_SYS      := $(OBJ_DIR)/kernel.o $(OBJ_DIR)/iop_sif.o \
                $(OBJ_DIR)/spu2.o $(OBJ_DIR)/ipu.o
OBJ_GS_METAL := $(OBJ_DIR)/gs_vram.o $(OBJ_DIR)/metal_renderer.o
OBJ_APP      := $(OBJ_DIR)/main.o $(OBJ_DIR)/platform_macos.o $(OBJ_DIR)/cod3_patches.o \
                $(OBJ_DIR)/controls.o $(OBJ_DIR)/savestate.o

ALL_OBJS := $(OBJ_MEM) $(OBJ_EE) $(OBJ_VU_BUS) $(OBJ_SYS) $(OBJ_GS_METAL) $(OBJ_APP)

TARGET_APP        := $(BIN_DIR)/SiliconiumCOD3
TARGET_TEST_EE    := $(BIN_DIR)/test_ee
TARGET_TEST_VU    := $(BIN_DIR)/test_vu_bus
TARGET_TEST_SYS   := $(BIN_DIR)/test_sys
TARGET_TEST_GS    := $(BIN_DIR)/test_gs_metal

.PHONY: all clean check-headers test test-ee test-vu-bus test-sys test-gs-metal \
        test_ee test_vu_bus test_sys test_gs_metal SiliconiumCOD3

all: $(TARGET_APP)

SiliconiumCOD3: $(TARGET_APP)
test_ee: $(TARGET_TEST_EE)
test_vu_bus: $(TARGET_TEST_VU)
test_sys: $(TARGET_TEST_SYS)
test_gs_metal: $(TARGET_TEST_GS)

$(OBJ_DIR) $(GEN_DIR) $(BIN_DIR):
	@mkdir -p $@
	@chmod 0755 $(BUILD_DIR) $@

# Embed shaders.metal into a C++20 header (runtime Metal.framework newLibraryWithSource: + MTLBinaryArchive)
$(SHADER_HDR): $(SHADER_SRC) tools/embed_shaders.py | $(GEN_DIR)
	$(PYTHON) tools/embed_shaders.py $(SHADER_SRC) $(SHADER_HDR)

# Pattern rules
$(OBJ_DIR)/%.o: src/%.cpp $(HEADERS) | $(OBJ_DIR)
	$(CXX) $(CXXFLAGS) -c $< -o $@

$(OBJ_DIR)/metal_renderer.o: src/metal_renderer.mm $(SHADER_HDR) $(HEADERS) | $(OBJ_DIR)
	$(CXX) $(OBJCXXFLAGS) -c $< -o $@

$(OBJ_DIR)/platform_macos.o: src/platform_macos.mm $(HEADERS) | $(OBJ_DIR)
	$(CXX) $(OBJCXXFLAGS) -c $< -o $@

$(OBJ_DIR)/test_%.o: tests/test_%.cpp $(HEADERS) | $(OBJ_DIR)
	$(CXX) $(CXXFLAGS) -c $< -o $@

# Full engine binary
$(TARGET_APP): $(ALL_OBJS) | $(BIN_DIR)
	$(CXX) $(ARCH_FLAGS) $(FILE_PREFIX_FLAGS) $(OPT_FLAGS) $(ALL_OBJS) $(FRAMEWORKS_ALL) -o $@
	@chmod 0755 $@

# Independent subsystem unit test binaries (link cleanly in parallel!)
$(TARGET_TEST_EE): $(OBJ_MEM) $(OBJ_EE) $(OBJ_DIR)/test_ee.o | $(BIN_DIR)
	$(CXX) $(ARCH_FLAGS) $(FILE_PREFIX_FLAGS) $(OPT_FLAGS) $^ -o $@
	@chmod 0755 $@

$(TARGET_TEST_VU): $(OBJ_MEM) $(OBJ_VU_BUS) $(OBJ_DIR)/test_vu_bus.o | $(BIN_DIR)
	$(CXX) $(ARCH_FLAGS) $(FILE_PREFIX_FLAGS) $(OPT_FLAGS) $^ -o $@
	@chmod 0755 $@

$(TARGET_TEST_SYS): $(OBJ_MEM) $(OBJ_SYS) $(OBJ_DIR)/controls.o $(OBJ_DIR)/test_sys.o | $(BIN_DIR)
	$(CXX) $(ARCH_FLAGS) $(FILE_PREFIX_FLAGS) $(OPT_FLAGS) $^ -o $@
	@chmod 0755 $@

$(TARGET_TEST_GS): $(OBJ_GS_METAL) $(OBJ_DIR)/test_gs_metal.o | $(BIN_DIR)
	$(CXX) $(ARCH_FLAGS) $(FILE_PREFIX_FLAGS) $(OPT_FLAGS) $^ $(FRAMEWORKS_GS) -o $@
	@chmod 0755 $@

# Convenience test runners
test-ee: $(TARGET_TEST_EE)
	$(TARGET_TEST_EE)

test-vu-bus: $(TARGET_TEST_VU)
	$(TARGET_TEST_VU)

test-sys: $(TARGET_TEST_SYS)
	$(TARGET_TEST_SYS)

test-gs-metal: $(TARGET_TEST_GS)
	$(TARGET_TEST_GS)

test: test-ee test-vu-bus test-sys test-gs-metal

# Header syntax check
check-headers:
	@for h in $(HEADERS); do \
		echo "Checking $$h ..."; \
		$(CXX) $(CXXFLAGS) -x c++-header -fsyntax-only "$$h" || exit 1; \
	done
	@echo "All headers OK!"

clean:
	rm -rf $(BUILD_DIR)
