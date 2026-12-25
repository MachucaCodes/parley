# Simple Makefile for go

LLAMA_DIR := $(CURDIR)/_llama-go
WHISPER_DIR := $(CURDIR)/_whisper
WHISPER_LIB_DIR := $(WHISPER_DIR)/lib
OPUS_DIR := $(CURDIR)/_opus
export CGO_ENABLED=1

# hraban/opus uses pkg-config; we override with explicit flags pointing at our
# vendored static libraries so no system-level install is required.
OPUS_CGO_CFLAGS := -I$(OPUS_DIR)/include
OPUS_CGO_LDFLAGS := -L$(OPUS_DIR)/lib -lopusfile -lopus -logg -lm

# llama-go links -lgomp, but our Metal/BLAS build of ggml doesn't use OpenMP.
# Apple clang ships no libgomp, so link against an empty stub archive instead.
STUB_DIR := $(CURDIR)/_stubs
# Newer Apple clang no longer defaults to C++17, which llama.cpp headers need.
export CGO_CXXFLAGS ?= -O2 -g -std=c++17

# Native libraries the Go code links against (see deps below).
CGO_ENV := CGO_CFLAGS="$(OPUS_CGO_CFLAGS)" CGO_LDFLAGS="$(OPUS_CGO_LDFLAGS)" \
	LIBRARY_PATH="$(LLAMA_DIR):$(WHISPER_LIB_DIR):$(STUB_DIR)" \
	C_INCLUDE_PATH="$(LLAMA_DIR):$(WHISPER_DIR)/include:$(WHISPER_DIR)/ggml/include"

build: build-server

build-server: deps
	$(CGO_ENV) go build -o parley-server ./cmd/server/

test: deps
	$(CGO_ENV) go test ./...

vet: deps
	$(CGO_ENV) go vet ./...

clean:
	go clean
	rm -f parley-server

run-server: build-server
	./parley-server

# Ensure all native dependencies are built before compiling Go code.
deps: llama whisper opus stubs

# Native dependencies are pinned to commits known to build and work together.
# llama-go must match the version in go.mod (which points at ./_llama-go).
LLAMA_GO_COMMIT := 53d622fc7cd8ac52bbbc7745ebf7bed29fce60be
WHISPER_COMMIT := da54572229bcf64ba367d96c7ef15770376c4280
OGG_COMMIT := 06a5e0262cdc28aa4ae6797627a783b5010440f0
OPUS_COMMIT := 503d81b138d76621aae4b12786e90de48aa8db3a
OPUSFILE_COMMIT := 6dfd29e7adb87f2e193575fc3fa88cbf1a0b27df

# $(call pinned_clone,url,commit,dir) fetches just that commit into dir.
pinned_clone = git init -q "$(3)" && git -C "$(3)" remote add origin "$(1)" && \
	git -C "$(3)" fetch -q --depth 1 origin "$(2)" && git -C "$(3)" checkout -q FETCH_HEAD

# Empty libgomp.a so the linker resolves llama-go's -lgomp (see STUB_DIR).
stubs:
	@if [ ! -f "$(STUB_DIR)/libgomp.a" ]; then \
		mkdir -p "$(STUB_DIR)" && \
		echo "" | cc -x c -c - -o "$(STUB_DIR)/gomp_stub.o" && \
		ar crs "$(STUB_DIR)/libgomp.a" "$(STUB_DIR)/gomp_stub.o"; \
	fi

# Build the llama-go native library for embedded inference.
llama:
	@if [ ! -d "$(LLAMA_DIR)" ]; then \
		echo "Cloning llama-go with submodules..."; \
		$(call pinned_clone,https://github.com/tcpipuk/llama-go.git,$(LLAMA_GO_COMMIT),$(LLAMA_DIR)) && \
		git -C "$(LLAMA_DIR)" submodule update -q --init --recursive --depth 1; \
	fi
	@if [ ! -f "$(LLAMA_DIR)/libbinding.a" ]; then \
		cd "$(LLAMA_DIR)" && rm -rf build && mkdir build && \
		cd build && cmake ../llama.cpp -DLLAMA_CURL=OFF -DBUILD_SHARED_LIBS=OFF -DGGML_METAL=ON -DGGML_BLAS=ON -DGGML_BLAS_VENDOR=Apple && \
		cmake --build . --config Release -j$$(sysctl -n hw.ncpu 2>/dev/null || nproc) && \
		cd "$(LLAMA_DIR)" && \
		cp build/src/libllama.a build/ggml/src/libggml.a build/ggml/src/libggml-base.a \
		   build/ggml/src/libggml-cpu.a build/ggml/src/ggml-metal/libggml-metal.a \
		   build/ggml/src/ggml-blas/libggml-blas.a build/common/libcommon.a . && \
		c++ -std=c++17 -O3 -DNDEBUG \
		   -I./llama.cpp -I./ -I./llama.cpp/ggml/include -I./llama.cpp/include \
		   -I./llama.cpp/common -I./llama.cpp/vendor \
		   -c wrapper.cpp -o wrapper.o && \
		ar crs libbinding.a wrapper.o; \
	else \
		echo "libbinding.a already exists, skipping build"; \
	fi

# Build the whisper.cpp native library for speech-to-text.
whisper:
	@if [ ! -d "$(WHISPER_DIR)" ]; then \
		echo "Cloning whisper.cpp..."; \
		$(call pinned_clone,https://github.com/ggerganov/whisper.cpp.git,$(WHISPER_COMMIT),$(WHISPER_DIR)); \
	fi
	@if [ ! -f "$(WHISPER_LIB_DIR)/libwhisper.a" ]; then \
		cd "$(WHISPER_DIR)" && rm -rf build && mkdir -p build lib && \
		cd build && cmake .. -DBUILD_SHARED_LIBS=OFF -DGGML_METAL=ON -DGGML_BLAS=ON \
			-DGGML_BLAS_VENDOR=Apple -DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_TESTS=OFF \
			-DCMAKE_BUILD_TYPE=Release && \
		cmake --build . --config Release -j$$(sysctl -n hw.ncpu 2>/dev/null || nproc) && \
		cd "$(WHISPER_DIR)" && \
		cp build/src/libwhisper.a build/ggml/src/libggml.a build/ggml/src/libggml-base.a \
		   build/ggml/src/libggml-cpu.a build/ggml/src/ggml-metal/libggml-metal.a \
		   build/ggml/src/ggml-blas/libggml-blas.a lib/; \
	else \
		echo "libwhisper.a already exists, skipping build"; \
	fi

# Build libogg, libopus, and libopusfile from source for OGG/Opus decoding.
opus:
	@if [ ! -f "$(OPUS_DIR)/lib/libopusfile.a" ]; then \
		mkdir -p "$(OPUS_DIR)/src" "$(OPUS_DIR)/lib" "$(OPUS_DIR)/include/opus" "$(OPUS_DIR)/include/ogg" && \
		echo "Building libogg..." && \
		cd "$(OPUS_DIR)/src" && \
		if [ ! -d libogg ]; then $(call pinned_clone,https://github.com/xiph/ogg.git,$(OGG_COMMIT),libogg); fi && \
		cd libogg && mkdir -p build && cd build && \
		cmake .. -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTING=OFF \
			-DCMAKE_INSTALL_PREFIX="$(OPUS_DIR)/install" && \
		cmake --build . --config Release -j$$(sysctl -n hw.ncpu 2>/dev/null || nproc) && \
		cmake --install . && \
		echo "Building libopus..." && \
		cd "$(OPUS_DIR)/src" && \
		if [ ! -d opus ]; then $(call pinned_clone,https://github.com/xiph/opus.git,$(OPUS_COMMIT),opus); fi && \
		cd opus && mkdir -p build && cd build && \
		cmake .. -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTING=OFF \
			-DCMAKE_INSTALL_PREFIX="$(OPUS_DIR)/install" && \
		cmake --build . --config Release -j$$(sysctl -n hw.ncpu 2>/dev/null || nproc) && \
		cmake --install . && \
		echo "Building libopusfile..." && \
		cd "$(OPUS_DIR)/src" && \
		if [ ! -d opusfile ]; then $(call pinned_clone,https://github.com/xiph/opusfile.git,$(OPUSFILE_COMMIT),opusfile); fi && \
		cd opusfile && mkdir -p build && cd build && \
		cmake .. -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
			-DCMAKE_INSTALL_PREFIX="$(OPUS_DIR)/install" \
			-DCMAKE_PREFIX_PATH="$(OPUS_DIR)/install" \
			-DOP_DISABLE_HTTP=ON -DOP_DISABLE_DOCS=ON -DOP_DISABLE_EXAMPLES=ON && \
		cmake --build . --config Release -j$$(sysctl -n hw.ncpu 2>/dev/null || nproc) && \
		cmake --install . && \
		cp "$(OPUS_DIR)/install/lib/libogg.a" "$(OPUS_DIR)/install/lib/libopus.a" \
		   "$(OPUS_DIR)/install/lib/libopusfile.a" "$(OPUS_DIR)/lib/" && \
		cp "$(OPUS_DIR)/install/include/ogg/"*.h "$(OPUS_DIR)/include/ogg/" && \
		cp "$(OPUS_DIR)/install/include/opus/"*.h "$(OPUS_DIR)/include/opus/"; \
	else \
		echo "libopusfile.a already exists, skipping build"; \
	fi

.PHONY: build build-server test vet clean run-server deps llama whisper opus stubs
