// hdc server child process (started from ArkTS with childProcessManager, entry "libhdc_child.so:Main").
//
// Runs a regular `hdc -m` server (official hdc + libusb, so USB devices too) listening on
// 127.0.0.1:<port>; the app process talks to it as an hdc client (hdaHdcClientAsync).
// Entry params: "port=<n>;key=<host key>;log=<log file>;tmp=<writable dir>".
#include <AbilityKit/native_child_process.h>

#include <cstdint>
#include <cstdlib>
#include <fcntl.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>

#include "hdc_embed.h"

namespace {
std::string Param(const std::string &params, const std::string &name)
{
    const std::string key = name + "=";
    size_t start = 0;
    while (start < params.size()) {
        size_t end = params.find(';', start);
        if (end == std::string::npos) {
            end = params.size();
        }
        if (params.compare(start, key.size(), key) == 0) {
            return params.substr(start + key.size(), end - start - key.size());
        }
        start = end + 1;
    }
    return "";
}
} // namespace

extern "C" void Main(NativeChildProcess_Args args)
{
    const std::string params = args.entryParams != nullptr ? args.entryParams : "";
    const std::string port = Param(params, "port");
    const std::string keyPath = Param(params, "key");
    const std::string logPath = Param(params, "log");
    const std::string tmpDir = Param(params, "tmp");
    if (port.empty()) {
        return;
    }
    if (!tmpDir.empty()) {
        // server 的锁文件和日志都在 $HOME 下，应用里只有沙箱目录可写
        setenv("TMPDIR", tmpDir.c_str(), 1);
        setenv("HOME", tmpDir.c_str(), 1);
        mkdir((tmpDir + "/.hdc").c_str(), 0700);  // hdc 的日志目录，不会自己建
    }
    if (!logPath.empty()) {
        int fd = open(logPath.c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
        if (fd >= 0) {
            dup2(fd, STDOUT_FILENO);
            dup2(fd, STDERR_FILENO);
            close(fd);
        }
    }
    // WARN: INFO logs every session/channel, and a dying server floods them (tens of MB)
    HdcEmbed::Init(2);  // LOG_WARN
    if (!keyPath.empty()) {
        HdcEmbed::SetHostKeyPath(keyPath);
    }
    // 默认的 /data/hdc/hdc_debug/hdc_server 是系统/终端 hdc 的，应用没有权限，也不能抢
    HdcEmbed::SetServerSocket(tmpDir.empty() ? "hdc.sock" : tmpDir + "/hdc.sock");
    HdcEmbed::RunServer("::ffff:127.0.0.1:" + port);  // blocks until the server is killed (`hdc kill`)
}
