cmake_minimum_required(VERSION 3.5.0)
project(hdc_napi)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(NATIVE_ROOT ${CMAKE_CURRENT_SOURCE_DIR}/../../../../Native)
set(THIRD_PARTY_ROOT ${NATIVE_ROOT}/third_party)
set(SECUREC_ROOT ${THIRD_PARTY_ROOT}/securec)
set(OPENSSL_ROOT ${THIRD_PARTY_ROOT}/openssl)
set(BZIP2_ROOT ${THIRD_PARTY_ROOT}/bzip2)
set(HAPSIGN_ROOT ${THIRD_PARTY_ROOT}/hapsigntool_cpp)

file(GLOB HAPSIGN_API_SRCS "${HAPSIGN_ROOT}/api/src/*.cpp")
file(GLOB HAPSIGN_CODESIGN_DATA_SRCS "${HAPSIGN_ROOT}/codesigning/datastructure/src/*.cpp")
file(GLOB HAPSIGN_CODESIGN_FSVERITY_SRCS "${HAPSIGN_ROOT}/codesigning/fsverity/src/*.cpp")
file(GLOB HAPSIGN_CODESIGN_SIGN_SRCS "${HAPSIGN_ROOT}/codesigning/sign/src/*.cpp")
file(GLOB HAPSIGN_CODESIGN_UTILS_SRCS "${HAPSIGN_ROOT}/codesigning/utils/src/*.cpp")
file(GLOB HAPSIGN_COMMON_SRCS "${HAPSIGN_ROOT}/common/src/*.cpp")
file(GLOB HAPSIGN_HAP_CONFIG_SRCS "${HAPSIGN_ROOT}/hap/config/src/*.cpp")
file(GLOB HAPSIGN_HAP_ENTITY_SRCS "${HAPSIGN_ROOT}/hap/entity/src/*.cpp")
file(GLOB HAPSIGN_HAP_PROVIDER_SRCS "${HAPSIGN_ROOT}/hap/provider/src/*.cpp")
file(GLOB HAPSIGN_HAP_SIGN_SRCS "${HAPSIGN_ROOT}/hap/sign/src/*.cpp")
file(GLOB HAPSIGN_HAP_UTILS_SRCS "${HAPSIGN_ROOT}/hap/utils/src/*.cpp")
file(GLOB HAPSIGN_HAP_VERIFY_SRCS "${HAPSIGN_ROOT}/hap/verify/src/*.cpp")
file(GLOB HAPSIGN_CMD_SRCS "${HAPSIGN_ROOT}/cmd/src/*.cpp")
file(GLOB HAPSIGN_PROFILE_SRCS "${HAPSIGN_ROOT}/profile/src/*.cpp")
file(GLOB HAPSIGN_SIGNER_SRCS "${HAPSIGN_ROOT}/signer/src/*.cpp")
file(GLOB HAPSIGN_UTILS_SRCS "${HAPSIGN_ROOT}/utils/src/*.cpp")
file(GLOB HAPSIGN_ZIP_SRCS "${HAPSIGN_ROOT}/zip/src/*.cpp")
file(GLOB HAPSIGN_MINIZIP_SRCS "${HAPSIGN_ROOT}/third_party/contrib/minizip/*.c")

set(BZIP2_SRCS
  ${BZIP2_ROOT}/blocksort.c
  ${BZIP2_ROOT}/huffman.c
  ${BZIP2_ROOT}/crctable.c
  ${BZIP2_ROOT}/randtable.c
  ${BZIP2_ROOT}/compress.c
  ${BZIP2_ROOT}/decompress.c
  ${BZIP2_ROOT}/bzlib.c
)

add_library(bzip2_local STATIC
  ${BZIP2_SRCS}
)

set_target_properties(bzip2_local PROPERTIES
  POSITION_INDEPENDENT_CODE ON
)

target_include_directories(bzip2_local PRIVATE
  ${BZIP2_ROOT}
)

# Official hdc host + libusb (libhdc_libusb.so is packed into the HAP next to libhdc_napi.so).
include(${NATIVE_ROOT}/hdc/hdc.cmake)
# hvigor "syncs" .so files other targets depend on into the library output dir; when the .so is
# already there it deletes it and then fails copying it onto itself. Build it elsewhere.
set_target_properties(hdc_libusb PROPERTIES LIBRARY_OUTPUT_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR})

# Shared core (HTTPS / DevEco login / AGC API / HAP metadata), same as the hda CLI.
include(${NATIVE_ROOT}/hda_core/CMakeLists.txt)

add_library(hdc_napi SHARED
  hdc_napi.cpp
  hda_hdc_client.cpp
  hda_core_napi.cpp
  signing_native_api.cpp
  hapsigntool_cpp_bridge.cpp
  ${HAPSIGN_API_SRCS}
  ${HAPSIGN_CODESIGN_DATA_SRCS}
  ${HAPSIGN_CODESIGN_FSVERITY_SRCS}
  ${HAPSIGN_CODESIGN_SIGN_SRCS}
  ${HAPSIGN_CODESIGN_UTILS_SRCS}
  ${HAPSIGN_COMMON_SRCS}
  ${HAPSIGN_HAP_CONFIG_SRCS}
  ${HAPSIGN_HAP_ENTITY_SRCS}
  ${HAPSIGN_HAP_PROVIDER_SRCS}
  ${HAPSIGN_HAP_SIGN_SRCS}
  ${HAPSIGN_HAP_UTILS_SRCS}
  ${HAPSIGN_HAP_VERIFY_SRCS}
  ${HAPSIGN_CMD_SRCS}
  ${HAPSIGN_PROFILE_SRCS}
  ${HAPSIGN_SIGNER_SRCS}
  ${HAPSIGN_UTILS_SRCS}
  ${HAPSIGN_ZIP_SRCS}
  ${HAPSIGN_MINIZIP_SRCS}
)


target_include_directories(hdc_napi PRIVATE
  ${NATIVE_ROOT}/hda_core/include
  ${NATIVE_ROOT}/hda_core/src
  ${NATIVE_ROOT}/hdc/embed
  ${SECUREC_ROOT}/include
  ${OPENSSL_ROOT}/include
  ${BZIP2_ROOT}
  ${HAPSIGN_ROOT}/api/include
  ${HAPSIGN_ROOT}/codesigning/datastructure/include
  ${HAPSIGN_ROOT}/codesigning/fsverity/include
  ${HAPSIGN_ROOT}/codesigning/sign/include
  ${HAPSIGN_ROOT}/codesigning/utils/include
  ${HAPSIGN_ROOT}/common/include
  ${HAPSIGN_ROOT}/hap/config/include
  ${HAPSIGN_ROOT}/hap/entity/include
  ${HAPSIGN_ROOT}/hap/provider/include
  ${HAPSIGN_ROOT}/hap/sign/include
  ${HAPSIGN_ROOT}/hap/utils/include
  ${HAPSIGN_ROOT}/hap/verify/include
  ${HAPSIGN_ROOT}/cmd/include
  ${HAPSIGN_ROOT}/profile/include
  ${HAPSIGN_ROOT}/signer/include
  ${HAPSIGN_ROOT}/utils/include
  ${HAPSIGN_ROOT}/zip/include
  ${HAPSIGN_ROOT}/third_party
)

target_link_libraries(hdc_napi PUBLIC
  libace_napi.z.so
  hda_core
  hdc_core
  bzip2_local
  uv
  ${OPENSSL_ROOT}/lib/libcrypto.a
  ${OPENSSL_ROOT}/lib/libssl.a
  z
  pthread
  dl
  rt
)

add_library(hdc_child SHARED
  hdc_child_main.cpp
)

target_include_directories(hdc_child PRIVATE
  ${NATIVE_ROOT}/hdc/embed
)

target_link_libraries(hdc_child PRIVATE
  hdc_core
)

# hdc_libusb 那条规避同样适用于 hdc_child：全新配置时 hvigor 会把它的输出目录当成库目录，
# sync 时先删再拷自己，报 ENOENT 后整个构建失败。产物放到 CMake 的 binary dir 避开。
set_target_properties(hdc_child PROPERTIES LIBRARY_OUTPUT_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR})
set_target_properties(hdc_napi PROPERTIES LIBRARY_OUTPUT_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR})
