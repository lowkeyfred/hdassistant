#include "hdc_embed.h"

#include <mutex>

#include <uv.h>

#include "auth.h"
#include "base.h"
#include "host_usb.h"
#include "runtime_config.h"

namespace Hdc {
int RunServerMode();
int RunClientMode(std::string &commands);
}

namespace HdcEmbed {
namespace {
// Same as upstream main.cpp AppendCwdWhenTransfer: on OHOS the server only accepts file transfer
// and install commands marked "remote" (the client side does the local file I/O), else
// "[E005200] Unsupport file command".
std::string WithTransferCwd(const std::string &command)
{
    const std::string transfers[] = {
        Hdc::CMDSTR_FILE_SEND, Hdc::CMDSTR_FILE_RECV, Hdc::CMDSTR_APP_INSTALL, Hdc::CMDSTR_APP_SIDELOAD
    };
    for (const std::string &name : transfers) {
        if (command.compare(0, name.size(), name) != 0 ||
            (command.size() > name.size() && command[name.size()] != ' ')) {
            continue;
        }
        char cwd[PATH_MAX] = "";
        size_t size = sizeof(cwd);
        std::string dir = uv_cwd(cwd, &size) == 0 ? std::string(cwd) : std::string("/");
        if (dir.empty() || dir.back() != '/') {
            dir += '/';
        }
        return name + " " + Hdc::CMDSTR_REMOTE_PARAMETER + " -cwd \"" + dir + "\"" + command.substr(name.size());
    }
    return command;
}
}  // namespace

void Init(int logLevel)
{
    static std::once_flag once;
    std::call_once(once, []() {
        Hdc::Base::InitProcess();
    });
    Hdc::Base::SetLogLevel(static_cast<uint8_t>(logLevel));
}

std::string Version()
{
    return Hdc::Base::GetVersion();
}

void SetHostKeyPath(const std::string &path)
{
    HdcAuth::SetUserKeyPathOverride(path);
}

void SetServerSocket(const std::string &path)
{
    Hdc::UDS_PATH = path;
}

void SetUsbEnabled(bool enabled)
{
    Hdc::g_hostUsbDisabled = !enabled;
}

int RunServer(const std::string &listen)
{
    Hdc::RuntimeConfig &config = Hdc::RuntimeConfig::Instance();
    config.isServerMode = true;
    config.isPullServer = false;
    config.serverListenString = listen;
    return Hdc::RunServerMode();
}

int RunClient(const std::string &command, const std::string &listen, const std::string &connectKey)
{
    Hdc::RuntimeConfig &config = Hdc::RuntimeConfig::Instance();
    config.isServerMode = false;
    config.isPullServer = false;
    config.serverListenString = listen;
    config.connectKey = connectKey;
    std::string commands = WithTransferCwd(command);
    return Hdc::RunClientMode(commands);
}

}  // namespace HdcEmbed
