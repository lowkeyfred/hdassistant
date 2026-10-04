# 第三方依赖

| 目录 | 版本 / 来源 | 许可证 | 说明 |
| --- | --- | --- | --- |
| `openssl/` | OpenSSL 3.5.0 | Apache-2.0 | 不随仓库提供，运行 `scripts/build-openssl.sh` 生成静态库与头文件 |
| `libusb/` | libusb 1.0.28（OpenHarmony third_party_libusb 补丁） | LGPL-2.1 | hdc 的 USB 支持；HAP 中为独立的 `libhdc_libusb.so`，详见目录内 README |
| `hapsigntool_cpp/` | OpenHarmony developtools_hapsigner（C++ 版） | Apache-2.0 | HAP 签名；`utils/src/key_store_helper.cpp` 修复了证书无 friendlyName 时的空指针 |
| `securec/` | OpenHarmony bounds_checking_function | MulanPSL-2.0 | 安全函数库 |
| `lz4/` | LZ4 1.10.0，仅 `lz4.c` / `lz4.h` | BSD-2-Clause | hdc 传输压缩 |
| `bzip2/` | bzip2 1.0.8，仅编译用到的源文件 | bzip2 License | 签名工具使用 |

`Native/hdc` 为 OpenHarmony developtools_hdc 3.2.0g 主机端源码（Apache-2.0），本地改动见其 README。
