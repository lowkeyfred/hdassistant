# 鸿蒙调试助手（HDA）

在 HarmonyOS 电脑上管理手机、平板和这台电脑本身的调试工具：连接设备、管理应用、浏览文件、看日志、截图，以及签名并安装任意 HAP。

## 功能

- **设备连接**：USB 直连（内置官方 hdc + libusb），或无线调试（`IP:端口`）；同一台设备的 USB 与无线连接自动合并，USB 在线时优先走 USB。
- **概览**：型号、系统版本、存储与内存、屏幕预览，重启 / 关机。
- **应用**：应用列表与详情（版本、权限说明、签名类型、运行状态），启动、停止、清缓存、卸载；调试应用可浏览、导出、导入沙箱数据。
- **文件 / 日志 / 截图**：设备文件浏览与收发，hilog 实时查看与导出，截图。
- **安装 HAP**：双击 `.hap` 即可签名安装到本机，或安装到所选设备。签名材料用华为开发者账号自动申请调试证书与 Profile，并在本地复用。
- **托盘**：显示 hdc 状态，选择双击 `.hap` 时的安装目标。

## 系统要求

- HarmonyOS 电脑（PC / 2in1），API 26 及以上，已开启开发者模式。
- 华为开发者账号（用于申请调试证书）。
- 管理手机 / 平板时，设备需开启开发者模式与 USB 调试或无线调试。

## 安装

在电脑的终端里运行：

```sh
wget -O - https://raw.gitcode.com/autoend/hdassistant/raw/dist/install.sh | sh
```

脚本会下载命令行工具 `hda`，登录华为开发者账号后用一次性调试证书为鸿蒙调试助手签名，再用系统的 `bm` 安装；临时证书与工具在结束后删除。

首次在一台电脑上使用、且开发者账号里还没有登记过这台电脑时，需要先打开「开发者选项 → 无线调试」，用调试端口运行一次：

```sh
sh install.sh --target <调试端口>
```

## 命令行工具 `hda`

`hda` 为任意 HAP 签名并安装。鸿蒙调试助手在运行（包括最小化到托盘）时，`hda` 直接使用应用里的签名材料，不需要再登录。

获取：

```sh
mkdir -p ~/hda && cd ~/hda
wget https://raw.gitcode.com/autoend/hdassistant/raw/dist/hda-cli-aarch64
wget https://raw.gitcode.com/autoend/hdassistant/raw/dist/hda.sh
chmod 755 hda-cli-aarch64 hda.sh
```

用法（`hda.sh` 是入口；`bm` 只能由终端的 shell 直接调用，不要直接运行 `hda-cli-aarch64` 安装到本机）：

```sh
sh hda.sh install <hap|url>                    # 签名并安装到这台电脑
sh hda.sh install <hap> --target <ip:端口>     # 经 hdc 安装到其他设备
sh hda.sh install <hap> --account              # 不用应用的签名材料，登录账号并用临时证书签名（可换账号）
sh hda.sh install <hap> --keep-signed <path>   # 只签名，签名包保存到 path
```

其他选项：`--udid <udid>`（为指定设备签名）、`--acl <权限>`（额外加入 ACL）、`--no-browser`、`-v`。

## 从源码构建

需要 HarmonyOS 电脑上的 DevEco 命令行工具（含 OpenHarmony NDK、hvigor）以及 `perl`、`make`。

```sh
scripts/build-openssl.sh   # 一次：生成 Native/third_party/openssl 下的静态库与头文件
hvigorw assembleHap --mode module -p product=default   # 构建 HAP（未签名）
scripts/build-hda-cli.sh   # 构建命令行工具，产物在 build/hda-cli/dist
```

构建出的 HAP 未签名，用 `sh build/hda-cli/dist/hda.sh install entry/build/default/outputs/default/entry-default-unsigned.hap` 签名安装。

鸿蒙调试助手申请了几项仅对调试工具开放的受限权限（如 `ohos.permission.ALLOW_USE_BM`、`ohos.permission.READ_WRITE_USB_DEV`），`hda` 会自动把它们写进调试 Profile 的 ACL。

## 目录

| 目录 | 内容 |
| --- | --- |
| `entry/` | 应用（ArkTS 界面与服务，`src/main/cpp` 为 NAPI 与 hdc 子进程） |
| `Native/hda_core` | 共享 C++ 核心：开发者账号登录、AGC 接口、HAP 解析 |
| `Native/hda_cli` | 命令行工具 |
| `Native/hdc` | 官方 hdc 主机端（嵌入版） |
| `Native/third_party` | 第三方依赖，见其中的 README |
| `scripts/` | 安装、构建脚本 |

## 第三方组件

hdc（Apache-2.0）、libusb（LGPL-2.1，以独立动态库提供）、OpenSSL（Apache-2.0）、hapsigntool（Apache-2.0）、securec（MulanPSL-2.0）、LZ4（BSD-2-Clause）、bzip2。详见 `Native/third_party/README.md`。

## 许可证

Apache-2.0，见 `LICENSE`。第三方组件各自遵循其许可证。
