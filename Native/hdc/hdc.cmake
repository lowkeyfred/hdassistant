# Official hdc host (developtools_hdc, see src/) + libusb, shared by the HAP (entry/src/main/cpp)
# and the hda CLI (Native/hda_cli).
#
# Inputs:  NATIVE_ROOT
#          HDA_LIBUSB_STATIC  ON: link libusb into the consumer (single-file CLI);
#                             OFF (default): separate libhdc_libusb.so packed into the HAP
# Targets: hdc_core (static), hdc_libusb (libhdc_libusb.so; hvigor mangles "libusb-1.0.so")
# Vars:    HDC_INCLUDE_DIRS, HDC_DEFINES (for code that includes hdc headers)
#
# HOST_OHOS: the OHOS clang defines __OHOS__, and upstream code guarded by __OHOS__ assumes
# HOST_OHOS (UDS server socket, server lock under $HOME). Callers must set HOME, the UDS path
# (HdcEmbed::SetServerSocket) and the key path before running the server (embed/hdc_embed.h).

set(HDC_ROOT ${NATIVE_ROOT}/hdc)
set(HDC_THIRD_PARTY ${NATIVE_ROOT}/third_party)
set(HDC_SECUREC_ROOT ${HDC_THIRD_PARTY}/securec)
set(HDC_OPENSSL_ROOT ${HDC_THIRD_PARTY}/openssl)
set(HDC_LZ4_ROOT ${HDC_THIRD_PARTY}/lz4)
set(LIBUSB_ROOT ${HDC_THIRD_PARTY}/libusb)

# ---------------------------------------------------------------- libusb (Linux usbfs backend)
set(LIBUSB_SRCS
  ${LIBUSB_ROOT}/libusb/core.c
  ${LIBUSB_ROOT}/libusb/descriptor.c
  ${LIBUSB_ROOT}/libusb/hotplug.c
  ${LIBUSB_ROOT}/libusb/io.c
  ${LIBUSB_ROOT}/libusb/sync.c
  ${LIBUSB_ROOT}/libusb/strerror.c
  ${LIBUSB_ROOT}/libusb/os/events_posix.c
  ${LIBUSB_ROOT}/libusb/os/linux_netlink.c
  ${LIBUSB_ROOT}/libusb/os/linux_usbfs.c
  ${LIBUSB_ROOT}/libusb/os/threads_posix.c
)
if(HDA_LIBUSB_STATIC)
  add_library(hdc_libusb STATIC ${LIBUSB_SRCS})
else()
  add_library(hdc_libusb SHARED ${LIBUSB_SRCS})
endif()
set_target_properties(hdc_libusb PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_include_directories(hdc_libusb PRIVATE ${LIBUSB_ROOT} ${LIBUSB_ROOT}/libusb ${LIBUSB_ROOT}/libusb/os)
target_compile_definitions(hdc_libusb PRIVATE _GNU_SOURCE)
target_compile_options(hdc_libusb PRIVATE -fvisibility=hidden)

# ---------------------------------------------------------------- hdc host
set(HDC_COMMON_NAMES
  async_cmd auth base channel circle_buffer compress connect_validation credential_message decompress
  entry file file_descriptor forward hdc_ssl hdc_statistic_reporter header heartbeat memory_pool
  server_cmd_log session task tcp tlv transfer uart usb uv_status
)
set(HDC_HOST_NAMES
  client host_app host_forward host_shell_option host_ssl host_tcp host_uart host_unity host_updater
  host_usb main runtime_config server server_for_client server_instance system_depend translate
  subserver/file_lock_util subserver/file_lock_util_unix subserver/process_handle
  subserver/process_handle_unix subserver/subserver_manager subserver/subserver_process_info
)
set(HDC_SRCS "")
foreach(name ${HDC_COMMON_NAMES})
  list(APPEND HDC_SRCS ${HDC_ROOT}/src/common/${name}.cpp)
endforeach()
foreach(name ${HDC_HOST_NAMES})
  list(APPEND HDC_SRCS ${HDC_ROOT}/src/host/${name}.cpp)
endforeach()
file(GLOB HDC_SECUREC_SRCS "${HDC_SECUREC_ROOT}/src/*.c")

set(HDC_INCLUDE_DIRS
  ${HDC_ROOT}/embed
  ${HDC_ROOT}/shim
  ${HDC_ROOT}/src/common
  ${HDC_ROOT}/src/host
  ${LIBUSB_ROOT}
  ${LIBUSB_ROOT}/libusb
  ${HDC_SECUREC_ROOT}/include
  ${HDC_SECUREC_ROOT}/src
  ${HDC_OPENSSL_ROOT}/include
  ${HDC_LZ4_ROOT}
)
set(HDC_DEFINES
  HDC_HOST
  HOST_LINUX
  HOST_OHOS
  HARMONY_PROJECT
  TEST_HASH
  HDC_MSG_HASH="TEST"
  HDC_SUPPORT_UART
  HDC_SUPPORT_ENCRYPT_TCP
  MEMORY_POOL_ENABLE
  OPENSSL_SUPPRESS_DEPRECATED
)

add_library(hdc_core STATIC
  ${HDC_ROOT}/embed/hdc_embed.cpp
  ${HDC_SRCS}
  ${HDC_SECUREC_SRCS}
  ${HDC_LZ4_ROOT}/lz4.c
)
set_target_properties(hdc_core PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_include_directories(hdc_core PRIVATE ${HDC_INCLUDE_DIRS})
target_compile_definitions(hdc_core PRIVATE
  ${HDC_DEFINES}
  USE_CONFIG_UV_THREADS
  SIZE_THREAD_POOL=16
  _GNU_SOURCE
  SECUREC_USING_SECURE_LIB
  SECUREC_FOR_OPEN_HARMONY
)
target_compile_options(hdc_core PRIVATE -fexceptions)
# Embedded: the app/CLI calls RunServerMode/RunClientMode directly, so drop upstream main().
set_source_files_properties(${HDC_ROOT}/src/host/main.cpp PROPERTIES COMPILE_DEFINITIONS "main=hdc_upstream_main")
target_link_libraries(hdc_core PUBLIC
  hdc_libusb
  ${HDC_OPENSSL_ROOT}/lib/libssl.a
  ${HDC_OPENSSL_ROOT}/lib/libcrypto.a
  uv
  z
  pthread
  dl
)
