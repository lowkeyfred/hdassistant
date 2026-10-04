# libusb 1.0.28 (OpenHarmony variant)

USB host backend for the embedded hdc server (`Native/hdc`, `host_usb.cpp`).

- Source: `libusb-1.0.28.tar.gz` from https://gitcode.com/openharmony/third_party_libusb with its
  patches applied (copies in `patches/`) and its `linux/config.h` as `config.h`.
- Only the Linux backend files are kept.
- License: LGPL-2.1 (`COPYING`). The HAP links it as a separate `libhdc_libusb.so`.
