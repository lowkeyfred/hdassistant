# hdc (official host, embedded)

Official OpenHarmony hdc host sources (developtools_hdc 3.2.0g, gitcode
`openharmony/developtools_hdc` @ 76e99bd) with USB support through libusb
(`Native/third_party/libusb`). Built by `hdc.cmake` for the HAP (`entry/src/main/cpp`) and the
hda CLI (`Native/hda_cli`). Embedders use `embed/hdc_embed.h` only.

## Local changes to upstream (keep when updating)

- `src/common/define.h`: `UDS_PATH` is an `inline` variable so `HdcEmbed::SetServerSocket` can move
  the server's UDS socket out of `/data/hdc/hdc_debug` (the system/terminal hdc's, not writable by apps).
- `src/common/auth.{h,cpp}`: `SetUserKeyPathOverride` (host key in the app sandbox).
- `src/common/base.cpp` `FopenNoFollow`: realpath() of a not-yet-existing file always failed, so a
  first run could never write its private key; now resolves the directory instead.
- `src/host/host_usb.{h,cpp}`: `g_hostUsbDisabled` (`HdcEmbed::SetUsbEnabled`) skips USB discovery.
- `src/host/system_depend.cpp`: stub (upstream reads parameters via begetutil).
- `shim/parameters.h`: `OHOS::system::GetParameter` returning the default (c_utils is not in the NDK).
- Removed: `hdc_huks`, `password`, `command_event_report` (system-only features we do not enable),
  Windows subserver sources, upstream build files.

`HOST_OHOS` is defined because the OHOS clang defines `__OHOS__` and upstream assumes both together;
the server then keeps its lock and logs under `$HOME`, so embedders set `HOME` to a writable dir.
