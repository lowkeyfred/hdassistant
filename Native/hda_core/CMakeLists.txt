# hda_core: shared HTTPS / DevEco login / AGC signing API / HAP metadata.
# Included by Native/hda_cli (and later entry/src/main/cpp). The parent must define
# OPENSSL_ROOT, HAPSIGN_ROOT and BZIP2_ROOT, and compile the hapsigntool minizip sources.

add_library(hda_core STATIC
  ${CMAKE_CURRENT_LIST_DIR}/src/util.cpp
  ${CMAKE_CURRENT_LIST_DIR}/src/http.cpp
  ${CMAKE_CURRENT_LIST_DIR}/src/auth.cpp
  ${CMAKE_CURRENT_LIST_DIR}/src/agc.cpp
  ${CMAKE_CURRENT_LIST_DIR}/src/hap_meta.cpp
)

set_target_properties(hda_core PROPERTIES
  POSITION_INDEPENDENT_CODE ON
)

target_include_directories(hda_core
  PUBLIC
    ${CMAKE_CURRENT_LIST_DIR}/include
  PRIVATE
    ${OPENSSL_ROOT}/include
    ${HAPSIGN_ROOT}/third_party
    ${HAPSIGN_ROOT}/third_party/contrib/minizip
    ${BZIP2_ROOT}
)
