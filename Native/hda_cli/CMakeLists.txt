# hda CLI (bootstrap installer / future hnp CLI).
# Build: scripts/build-hda-cli.sh (OHOS NDK toolchain, arm64-v8a, static libc++).
cmake_minimum_required(VERSION 3.5.0)
project(hda_cli C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(HDA_CLI_VERSION "0.1.0" CACHE STRING "hda CLI version")
set(HDA_DIST_BASE "https://raw.gitcode.com/autoend/hdassistant/raw/dist" CACHE STRING "Where install.sh, the CLI and the unsigned HAP are published")

set(PROJECT_ROOT ${CMAKE_CURRENT_SOURCE_DIR}/../..)
set(NATIVE_ROOT ${PROJECT_ROOT}/Native)
set(ENTRY_CPP_ROOT ${PROJECT_ROOT}/entry/src/main/cpp)
set(THIRD_PARTY_ROOT ${NATIVE_ROOT}/third_party)
set(SECUREC_ROOT ${THIRD_PARTY_ROOT}/securec)
set(OPENSSL_ROOT ${THIRD_PARTY_ROOT}/openssl)
set(BZIP2_ROOT ${THIRD_PARTY_ROOT}/bzip2)
set(HAPSIGN_ROOT ${THIRD_PARTY_ROOT}/hapsigntool_cpp)

# ---------------------------------------------------------------- hdc (official host + libusb)
# libusb is linked in so the CLI stays a single file (LGPL-2.1: its source and this build are public).
set(HDA_LIBUSB_STATIC ON)
include(${NATIVE_ROOT}/hdc/hdc.cmake)

add_library(bzip2_local STATIC
  ${BZIP2_ROOT}/blocksort.c
  ${BZIP2_ROOT}/huffman.c
  ${BZIP2_ROOT}/crctable.c
  ${BZIP2_ROOT}/randtable.c
  ${BZIP2_ROOT}/compress.c
  ${BZIP2_ROOT}/decompress.c
  ${BZIP2_ROOT}/bzlib.c
)
target_include_directories(bzip2_local PRIVATE ${BZIP2_ROOT})

# ---------------------------------------------------------------- hapsigntool_cpp
set(HAPSIGN_SRC_DIRS
  api codesigning/datastructure codesigning/fsverity codesigning/sign codesigning/utils common
  hap/config hap/entity hap/provider hap/sign hap/utils hap/verify cmd profile signer utils zip
)
set(HAPSIGN_SRCS "")
set(HAPSIGN_INCLUDES "")
foreach(dir ${HAPSIGN_SRC_DIRS})
  file(GLOB dir_srcs "${HAPSIGN_ROOT}/${dir}/src/*.cpp")
  list(APPEND HAPSIGN_SRCS ${dir_srcs})
  list(APPEND HAPSIGN_INCLUDES ${HAPSIGN_ROOT}/${dir}/include)
endforeach()
file(GLOB HAPSIGN_MINIZIP_SRCS "${HAPSIGN_ROOT}/third_party/contrib/minizip/*.c")

# ---------------------------------------------------------------- shared core
include(${NATIVE_ROOT}/hda_core/CMakeLists.txt)

# ---------------------------------------------------------------- hda executable
add_executable(hda
  src/main.cpp
  src/hdc_backend.cpp
  ${ENTRY_CPP_ROOT}/signing_native_api.cpp
  ${ENTRY_CPP_ROOT}/hapsigntool_cpp_bridge.cpp
  ${HAPSIGN_SRCS}
  ${HAPSIGN_MINIZIP_SRCS}
)
target_compile_definitions(hda PRIVATE
  HDA_CLI_VERSION="${HDA_CLI_VERSION}"
  HDA_DIST_BASE="${HDA_DIST_BASE}"
)
target_include_directories(hda PRIVATE
  ${ENTRY_CPP_ROOT}
  ${NATIVE_ROOT}/hdc/embed
  ${SECUREC_ROOT}/include
  ${OPENSSL_ROOT}/include
  ${BZIP2_ROOT}
  ${HAPSIGN_INCLUDES}
  ${HAPSIGN_ROOT}/third_party
)
# libuv / libz come from the NDK sysroot and resolve at runtime to /system/lib64/platformsdk
# (on the default musl search path, see /etc/ld-musl-aarch64.path);
# OpenSSL and libc++ are linked statically so the binary has no other dependencies.
target_link_libraries(hda PRIVATE
  hda_core
  hdc_core
  bzip2_local
  ${OPENSSL_ROOT}/lib/libssl.a
  ${OPENSSL_ROOT}/lib/libcrypto.a
  uv
  z
  pthread
  dl
)
target_link_options(hda PRIVATE -Wl,--gc-sections)
