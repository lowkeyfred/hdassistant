// hda CLI: sign a HAP with a throw-away DevEco debug certificate, then either install it through
// hdc (--target) or leave it for the terminal's bm (--keep-signed; the scripts/hda entry does that).
// `self-install` downloads the HDA HAP from the GitCode dist branch first.
//
// bm only works when started straight from the terminal's shell: started by this self-signed
// binary (or any other self-signed process) it fails with "failed to execute your command".
#include <algorithm>
#include <cctype>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <dirent.h>
#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <ctime>
#include <set>
#include <string>
#include <unistd.h>
#include <vector>

#include <openssl/evp.h>

#include "hapsigntool_cpp_bridge.h"
#include "hdc_backend.h"
#include "hda/core.h"
#include "nlohmann/json.hpp"
#include "signing_native_api.h"

#ifndef HDA_CLI_VERSION
#define HDA_CLI_VERSION "0.1.0"
#endif
#ifndef HDA_DIST_BASE
// {file} 换成文件名；没有 {file} 时按目录拼接。raw.gitcode.com 不提供二进制文件，用 API 地址
#define HDA_DIST_BASE "https://api.gitcode.com/api/v5/repos/autoend/hdassistant/raw/{file}?ref=dist"
#endif

namespace {

using hda::LogInfo;

const char *kKeyAlias = "hda";
const char *kSubject = "C=CN,O=HDA,OU=Debug,CN=HDA Debug";
const char *kSelfHapName = "hda-unsigned.hap";
// 需要先登记本机（hda 脚本 / install.sh 据此询问调试端口后用 --target 重试）
const int kExitNeedRegistration = 3;
const size_t kMaxHapBytes = 512u * 1024u * 1024u;
const int kDeviceType = 4;

bool g_verbose = false;

struct Options {
    std::string command;
    std::string hap;
    std::string target;
    std::string releaseBase;
    std::string sha256;
    std::vector<std::string> extraAcl;
    bool noBrowser = false;
    /** 非空：只签名，把签名后的 HAP 存到这里（交给终端的 bm 安装），不经 hdc 安装 */
    std::string keepSigned;
    /** 不向鸿蒙调试助手要签名材料，自己登录账号 + 临时证书（例如用其他账号） */
    bool useAccount = false;
    /** 为指定设备签名（例如经 USB 连接、没有 ip:port 的设备）；与 --target 二选一 */
    std::string udid;
    /** certs --delete：证书 id，或 debug（全部调试证书） */
    std::string certDelete;
};

void PrintUsage()
{
    printf("hda %s\n\n"
           "用法:\n"
           "  hda self-install [hap|url] [选项] 安装鸿蒙调试助手 (默认从 GitCode 下载)\n"
           "  hda install <hap|url> [选项]     签名并安装任意 HAP\n"
           "  hda certs [--delete <id|debug>] 列出 / 删除开发者账号的云端证书（调试证书有数量上限）\n"
           "  hda version\n\n"
           "选项:\n"
           "  --target <port|ip:port> 经 hdc 安装：远程设备 ip:port，或本机调试端口（首次登记本机用；也读 HDA_HDC_TARGET）\n"
           "                       不传则只签名（需 --keep-signed），由 hda 脚本调用 bm 安装到本机\n"
           "  --release-base <url> 下载前缀 (默认 %s)\n"
           "  --sha256 <hex>       校验 HAP 的 sha256\n"
           "  --acl <permission>   额外加入 Provision ACL 的权限，可重复\n"
           "  --no-browser         不自动打开浏览器，只打印登录链接\n"
           "  --keep-signed <path> 只签名不安装，签名后的安装包（.hap / .app）存到 path（之后可在终端用 bm install -p 安装）\n"
           "  --account            不用鸿蒙调试助手的签名材料，登录账号并用临时证书签名（可换账号）\n"
           "  --udid <udid>        为指定设备签名（配合 --keep-signed，安装另行处理）\n"
           "  -v, --verbose        输出详细日志\n\n"
           "环境变量: HDA_TMPDIR (临时目录，默认 /data/storage/el2/base/cache/hda),\n"
           "          HDA_HDC_TARGET, HDA_CA_FILE, HDA_HDC_SERVER_PORT\n",
           HDA_CLI_VERSION, HDA_DIST_BASE);
}

bool ParseArgs(int argc, char **argv, Options &opts)
{
    for (int i = 1; i < argc; i++) {
        const std::string arg = argv[i];
        auto next = [&](std::string &out) -> bool {
            if (i + 1 >= argc) {
                fprintf(stderr, "%s 需要参数\n", arg.c_str());
                return false;
            }
            out = argv[++i];
            return true;
        };
        if (arg == "-h" || arg == "--help" || arg == "help") {
            opts.command = "help";
            return true;
        } else if (arg == "-v" || arg == "--verbose") {
            g_verbose = true;
        } else if (arg == "--no-browser") {
            opts.noBrowser = true;
        } else if (arg == "--target") {
            if (!next(opts.target)) {
                return false;
            }
        } else if (arg == "--release-base") {
            if (!next(opts.releaseBase)) {
                return false;
            }
        } else if (arg == "--sha256") {
            if (!next(opts.sha256)) {
                return false;
            }
        } else if (arg == "--delete") {
            if (!next(opts.certDelete)) {
                return false;
            }
        } else if (arg == "--udid") {
            if (!next(opts.udid)) {
                return false;
            }
        } else if (arg == "--account") {
            opts.useAccount = true;
        } else if (arg == "--keep-signed") {
            if (!next(opts.keepSigned)) {
                return false;
            }
        } else if (arg == "--acl") {
            std::string perm;
            if (!next(perm)) {
                return false;
            }
            opts.extraAcl.push_back(perm);
        } else if (!arg.empty() && arg[0] == '-') {
            fprintf(stderr, "未知选项: %s\n", arg.c_str());
            return false;
        } else if (opts.command.empty()) {
            opts.command = arg;
        } else if (opts.hap.empty()) {
            opts.hap = arg;
        } else {
            fprintf(stderr, "多余的参数: %s\n", arg.c_str());
            return false;
        }
    }
    return true;
}

void OnSignal(int)
{
    hda::g_interrupted.store(true);
}

void InstallSignalHandlers()
{
    struct sigaction sa {};
    sa.sa_handler = OnSignal;
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = SA_RESETHAND;  // a second Ctrl-C terminates immediately
    sigaction(SIGINT, &sa, nullptr);
    // SIGTERM/SIGHUP may be delivered twice (e.g. `timeout` signals the child and its group);
    // keep handling it so the cloud certificate and key material are always cleaned up.
    sa.sa_flags = 0;
    sigaction(SIGTERM, &sa, nullptr);
    sigaction(SIGHUP, &sa, nullptr);  // terminal closed
    signal(SIGPIPE, SIG_IGN);
}

// Everything the CLI creates lives under one temp folder in the app cache dir (system-cleaned):
// run-*/ work dirs (temporary keys, CSR, profile, signed HAP), hdc/hdckey (host key, reused while
// present so the device does not ask to trust it on every run) and last-hdc-server.log.
std::string TmpDir()
{
    const char *env = getenv("HDA_TMPDIR");
    if (env != nullptr && *env != '\0') {
        return env;
    }
    const char *kSystemCache = "/data/storage/el2/base/cache";
    if (hda::FileExists(kSystemCache)) {
        return std::string(kSystemCache) + "/hda";
    }
    const char *home = getenv("HOME");
    return std::string(home != nullptr && *home != '\0' ? home : ".") + "/.cache/hda";
}

// This PC's UDID, learned once over hdc (`--target <local port>`): bm cannot read it from a terminal.
std::string LocalUdidPath()
{
    return TmpDir() + "/local-udid";
}

std::string HdcKeyPath()
{
    return TmpDir() + "/hdc/hdckey";
}

// The DevEco session is kept next to the host key (same temp folder) so repeated runs skip the
// browser: reused while the device list call succeeds, then refreshed from the JWT.
std::string SessionPath()
{
    return TmpDir() + "/session";
}

bool LoadSession(hda::DevEcoSession &session)
{
    std::string text;
    std::string err;
    if (!hda::ReadFile(SessionPath(), text, err)) {
        return false;
    }
    size_t start = 0;
    while (start < text.size()) {
        size_t end = text.find('\n', start);
        if (end == std::string::npos) {
            end = text.size();
        }
        const std::string line = text.substr(start, end - start);
        const size_t eq = line.find('=');
        if (eq != std::string::npos) {
            const std::string key = line.substr(0, eq);
            const std::string value = line.substr(eq + 1);
            if (key == "userId") {
                session.userId = value;
            } else if (key == "nickName") {
                session.nickName = value;
            } else if (key == "teamId") {
                session.teamId = value;
            } else if (key == "accessToken") {
                session.accessToken = value;
            } else if (key == "jwtToken") {
                session.jwtToken = value;
            }
        }
        start = end + 1;
    }
    return !session.userId.empty() && !session.accessToken.empty();
}

void SaveSession(const hda::DevEcoSession &session)
{
    std::string err;
    hda::MakeDirs(TmpDir());
    hda::WriteFile(SessionPath(), "userId=" + session.userId + "\nnickName=" + session.nickName + "\nteamId=" +
                    session.teamId + "\naccessToken=" + session.accessToken + "\njwtToken=" + session.jwtToken + "\n",
                    err, 0600);
}

// Saved session if still usable (refreshing the access token from the JWT when needed).
bool ReuseSession(hda::DevEcoSession &session)
{
    hda::DevEcoSession saved;
    if (!LoadSession(saved)) {
        return false;
    }
    std::vector<hda::AgcDevice> devices;
    std::string err;
    if (hda::AgcClient(saved).ListDevices(devices, err)) {
        session = saved;
        return true;
    }
    hda::DevEcoSession refreshed;
    if (!saved.jwtToken.empty() && hda::DevEcoRefreshFromJwt(saved.jwtToken, refreshed, err) &&
        hda::AgcClient(refreshed).ListDevices(devices, err)) {
        SaveSession(refreshed);
        session = refreshed;
        return true;
    }
    return false;
}

bool IsUrl(const std::string &value)
{
    return value.compare(0, 8, "https://") == 0 || value.compare(0, 7, "http://") == 0;
}

std::string FirstToken(const std::string &text)
{
    const std::string t = hda::Trim(text);
    return t.substr(0, t.find_first_of(" \t\r\n"));
}

std::string FindUdid(const std::string &output)
{
    std::string run;
    for (size_t i = 0; i <= output.size(); i++) {
        const char c = i < output.size() ? output[i] : '\0';
        if (isxdigit(static_cast<unsigned char>(c))) {
            run.push_back(c);
            continue;
        }
        if (run.size() == 64) {
            return run;
        }
        run.clear();
    }
    return "";
}

std::string LastLine(const std::string &output)
{
    const std::string t = hda::Trim(output);
    const size_t nl = t.rfind('\n');
    return hda::Trim(nl == std::string::npos ? t : t.substr(nl + 1));
}

// Runs a program directly (no shell) and captures stdout + stderr.
bool RunProgram(const std::vector<std::string> &args, std::string &output, std::string &err)
{
    int fds[2];
    if (pipe(fds) != 0) {
        err = std::string("pipe failed: ") + strerror(errno);
        return false;
    }
    fflush(stdout);
    fflush(stderr);
    const pid_t pid = fork();
    if (pid < 0) {
        close(fds[0]);
        close(fds[1]);
        err = std::string("fork failed: ") + strerror(errno);
        return false;
    }
    if (pid == 0) {
        dup2(fds[1], STDOUT_FILENO);
        dup2(fds[1], STDERR_FILENO);
        close(fds[0]);
        close(fds[1]);
        std::vector<char *> argv;
        for (const std::string &arg : args) {
            argv.push_back(const_cast<char *>(arg.c_str()));
        }
        argv.push_back(nullptr);
        execv(argv[0], argv.data());
        _exit(127);
    }
    close(fds[1]);
    output.clear();
    char buf[4096];
    ssize_t n = 0;
    while ((n = read(fds[0], buf, sizeof(buf))) > 0 || (n < 0 && errno == EINTR)) {
        if (n > 0) {
            output.append(buf, static_cast<size_t>(n));
        }
    }
    close(fds[0]);
    int status = 0;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
    }
    if (WIFEXITED(status) && WEXITSTATUS(status) == 127) {
        err = "无法执行 " + args[0];
        return false;
    }
    return true;
}

// ---- 鸿蒙调试助手的 CLI 通道（entry/src/main/ets/services/CliBridge.ets）----

const int kAppBridgePort = 18721;
// 申请新 profile 要访问 AGC，给足时间
const int kAppBridgeTimeoutSec = 180;

struct AppMaterial {
    std::string nickName;
    std::string keyAlias;
    std::string password;
    std::string keystore;
    std::string cert;
    std::string profile;
};

bool Base64Decode(const std::string &in, std::string &out)
{
    std::string text;
    for (char c : in) {
        if (!isspace(static_cast<unsigned char>(c))) {
            text.push_back(c);
        }
    }
    if (text.empty() || text.size() % 4 != 0) {
        return false;
    }
    out.assign(text.size() / 4 * 3, '\0');
    const int n = EVP_DecodeBlock(reinterpret_cast<unsigned char *>(&out[0]),
                                  reinterpret_cast<const unsigned char *>(text.data()), static_cast<int>(text.size()));
    if (n < 0) {
        return false;
    }
    size_t pad = 0;
    while (pad < 2 && text[text.size() - 1 - pad] == '=') {
        pad++;
    }
    out.resize(static_cast<size_t>(n) - pad);
    return true;
}

enum class AppResult { OK, UNREACHABLE, FAILED };

// 向鸿蒙调试助手发一行 JSON 请求、读一行 JSON 回复。应用没在运行时返回 UNREACHABLE。
AppResult AppCall(const nlohmann::json &request, nlohmann::json &resp, std::string &err)
{
    const int fd = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) {
        err = std::string("socket failed: ") + strerror(errno);
        return AppResult::UNREACHABLE;
    }
    sockaddr_in addr {};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(kAppBridgePort);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (connect(fd, reinterpret_cast<sockaddr *>(&addr), sizeof(addr)) != 0) {
        close(fd);
        return AppResult::UNREACHABLE;
    }
    timeval tv {};
    tv.tv_sec = kAppBridgeTimeoutSec;
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    const std::string line = request.dump() + "\n";
    size_t sent = 0;
    while (sent < line.size()) {
        const ssize_t n = send(fd, line.data() + sent, line.size() - sent, MSG_NOSIGNAL);
        if (n <= 0) {
            close(fd);
            err = std::string("发送请求失败: ") + strerror(errno);
            return AppResult::FAILED;
        }
        sent += static_cast<size_t>(n);
    }
    std::string reply;
    char buf[16384];
    while (reply.find('\n') == std::string::npos) {
        const ssize_t n = recv(fd, buf, sizeof(buf), 0);
        if (n < 0 && errno == EINTR && !hda::g_interrupted.load()) {
            continue;
        }
        if (n <= 0) {
            break;
        }
        reply.append(buf, static_cast<size_t>(n));
    }
    close(fd);
    resp = nlohmann::json::parse(reply.substr(0, reply.find('\n')), nullptr, false);
    if (resp.is_discarded() || !resp.is_object()) {
        err = reply.empty() ? "鸿蒙调试助手没有响应" : "鸿蒙调试助手返回了无法识别的内容";
        return AppResult::FAILED;
    }
    if (!resp.value("ok", false)) {
        err = resp.value("error", std::string("未知错误"));
        return AppResult::FAILED;
    }
    return AppResult::OK;
}

// 本机 UDID 与设备名：终端读不到（bm get --udid 要系统权限），由鸿蒙调试助手提供
AppResult FetchLocalDevice(std::string &udid, std::string &deviceName, std::string &err)
{
    nlohmann::json resp;
    const AppResult result = AppCall({{"op", "device"}}, resp, err);
    if (result == AppResult::OK) {
        udid = resp.value("udid", std::string());
        deviceName = resp.value("deviceName", std::string());
    }
    return result;
}

// 向鸿蒙调试助手要签名材料（账号级调试密钥 + 证书 + 该包的 profile），文件写到 work 下。
// udid 为空表示本机（应用自己知道本机 UDID）。
AppResult FetchFromApp(const std::string &bundleName, const std::vector<std::string> &acl, const std::string &udid,
                       const std::string &deviceName, const std::string &work, AppMaterial &m, std::string &err)
{
    nlohmann::json request = {{"op", "material"}, {"bundleName", bundleName}, {"acl", acl}};
    if (!udid.empty()) {
        request["udid"] = udid;
        request["deviceName"] = deviceName;
    }
    nlohmann::json resp;
    const AppResult result = AppCall(request, resp, err);
    if (result != AppResult::OK) {
        return result;
    }
    m.nickName = resp.value("nickName", std::string());
    m.keyAlias = resp.value("keyAlias", std::string());
    m.password = resp.value("password", std::string());
    m.keystore = work + "/app-key.p12";
    m.cert = work + "/app-cert.cer";
    m.profile = work + "/app-profile.p7b";
    const std::pair<const char *, const std::string *> files[] = {
        {"keystore", &m.keystore}, {"cert", &m.cert}, {"profile", &m.profile}
    };
    for (const auto &file : files) {
        std::string data;
        if (!Base64Decode(resp.value(file.first, std::string()), data) || !hda::WriteFile(*file.second, data, err)) {
            err = std::string("签名材料不完整: ") + file.first;
            return AppResult::FAILED;
        }
    }
    return AppResult::OK;
}

// Holds everything that must be undone whatever happens: the cloud debug certificate,
// the temporary signing materials and the hdc server.
class InstallSession {
public:
    ~InstallSession()
    {
        if (agc != nullptr && !certId.empty()) {
            std::string err;
            if (agc->DeleteCert(certId, err)) {
                LogInfo("[清理] 已删除云端调试证书 " + certId);
            } else {
                LogInfo("[清理] 删除云端调试证书失败，请到 AGC 手动删除 certId=" + certId + ": " + err);
            }
        }
        delete agc;
        hdc.Stop();
        if (!workDir.empty()) {
            // Keep the hdc server log (no key material) for troubleshooting.
            rename((workDir + "/hdc-server.log").c_str(), (TmpDir() + "/last-hdc-server.log").c_str());
            hda::RemoveTree(workDir);
            LogInfo("[清理] 已删除本地临时签名材料");
        }
    }

    std::string workDir;
    hda::cli::HdcBackend hdc;
    hda::AgcClient *agc = nullptr;
    std::string certId;
};

int Fail(const std::string &msg)
{
    fprintf(stderr, "错误: %s\n", msg.c_str());
    return 1;
}

bool Interrupted(std::string &err)
{
    if (hda::g_interrupted.load()) {
        err = "已取消";
        return true;
    }
    return false;
}

// 发布文件地址：base 含 {file} 时替换，否则按目录拼接
std::string DistUrl(std::string base, const std::string &file)
{
    const size_t pos = base.find("{file}");
    if (pos != std::string::npos) {
        return base.replace(pos, 6, file);
    }
    while (!base.empty() && base.back() == '/') {
        base.pop_back();
    }
    return base + "/" + file;
}

bool ObtainHap(const Options &opts, bool selfInstall, const std::string &workDir, std::string &hapPath,
               std::string &err)
{
    std::string url;
    std::string expected = opts.sha256;
    if (selfInstall && opts.hap.empty()) {
        const char *envBase = getenv("HDA_DIST_BASE");
        const std::string base = !opts.releaseBase.empty() ? opts.releaseBase :
            (envBase != nullptr && *envBase != '\0' ? std::string(envBase) : std::string(HDA_DIST_BASE));
        url = DistUrl(base, kSelfHapName);
        if (expected.empty()) {
            const std::string shaPath = workDir + "/hap.sha256";
            if (!hda::HttpDownload(DistUrl(base, std::string(kSelfHapName) + ".sha256"), shaPath, 4096, err)) {
                return false;
            }
            std::string text;
            if (!hda::ReadFile(shaPath, text, err)) {
                return false;
            }
            expected = FirstToken(text);
        }
    } else if (IsUrl(opts.hap)) {
        url = opts.hap;
    }
    if (url.empty()) {
        hapPath = opts.hap;
        if (!hda::FileExists(hapPath)) {
            err = "HAP 不存在: " + hapPath;
            return false;
        }
    } else {
        hapPath = workDir + "/input.hap";
        LogInfo("  下载 " + url);
        if (!hda::HttpDownload(url, hapPath, kMaxHapBytes, err)) {
            return false;
        }
    }
    if (!expected.empty()) {
        std::string actual;
        if (!hda::Sha256File(hapPath, actual, err)) {
            return false;
        }
        if (hda::ToLower(expected) != actual) {
            err = "sha256 不匹配: 期望 " + expected + "，实际 " + actual;
            return false;
        }
        LogInfo("  sha256 校验通过");
    }
    return true;
}

std::vector<std::string> ResolveAcl(const hda::HapMeta &meta, const std::vector<std::string> &extra)
{
    std::set<std::string> allowed(hda::AutoAclPermissions().begin(), hda::AutoAclPermissions().end());
    allowed.insert(extra.begin(), extra.end());
    std::vector<std::string> acl;
    for (const std::string &perm : meta.requestPermissions) {
        if (allowed.count(perm) != 0 && std::find(acl.begin(), acl.end(), perm) == acl.end()) {
            acl.push_back(perm);
        }
    }
    return acl;
}

bool NativeOk(int rc, const char *buf, const std::string &what, std::string &err)
{
    if (rc == 0) {
        return true;
    }
    err = what + " 失败: " + buf;
    return false;
}

// Accepts "46469", ":46469" or "127.0.0.1:46469".
bool NormalizeTarget(const std::string &input, std::string &target)
{
    std::string value = hda::Trim(input);
    if (!value.empty() && value[0] == ':') {
        value = value.substr(1);
    }
    std::string host = "127.0.0.1";
    std::string port = value;
    const size_t colon = value.rfind(':');
    if (colon != std::string::npos) {
        host = value.substr(0, colon);
        port = value.substr(colon + 1);
    }
    if (host.empty() || port.empty() || port.size() > 5 ||
        port.find_first_not_of("0123456789") != std::string::npos) {
        return false;
    }
    const int n = atoi(port.c_str());
    if (n <= 0 || n > 65535) {
        return false;
    }
    target = host + ":" + std::to_string(n);
    return true;
}

// The debug port is dynamic, so there is no default: --target, HDA_HDC_TARGET or ask.
bool ResolveTarget(const Options &opts, std::string &target, std::string &err)
{
    std::string input = opts.target;
    if (input.empty()) {
        const char *env = getenv("HDA_HDC_TARGET");
        input = env != nullptr ? env : "";
    }
    if (!input.empty()) {
        if (!NormalizeTarget(input, target)) {
            err = "无效的调试端口: " + input;
            return false;
        }
        return true;
    }
    if (isatty(STDIN_FILENO) != 1) {
        err = "未指定调试端口，请使用 --target <端口> 或设置 HDA_HDC_TARGET";
        return false;
    }
    LogInfo("请先在开发者选项中开启调试，并查看当前的调试端口（端口是动态的，每次开启都会变化）。");
    for (int attempt = 0; attempt < 3; attempt++) {
        printf("请输入调试端口: ");
        fflush(stdout);
        char line[256] = {0};
        if (fgets(line, sizeof(line), stdin) == nullptr) {
            err = hda::g_interrupted.load() ? "已取消" : "未输入调试端口";
            return false;
        }
        if (NormalizeTarget(line, target)) {
            return true;
        }
        LogInfo("端口格式不对，请输入数字端口，例如 46469");
    }
    err = "未输入有效的调试端口";
    return false;
}

// Removes run-* work dirs left behind by killed runs (they may hold temporary key material).
void SweepStaleRuns(const std::string &tmpDir)
{
    DIR *dir = opendir(tmpDir.c_str());
    if (dir == nullptr) {
        return;
    }
    const time_t now = time(nullptr);
    struct dirent *entry = nullptr;
    while ((entry = readdir(dir)) != nullptr) {
        if (strncmp(entry->d_name, "run-", 4) != 0) {
            continue;
        }
        const std::string path = tmpDir + "/" + entry->d_name;
        struct stat st {};
        if (stat(path.c_str(), &st) == 0 && S_ISDIR(st.st_mode) && now - st.st_mtime > 600) {
            hda::RemoveTree(path);
            hda::LogVerbose("removed stale " + path);
        }
    }
    closedir(dir);
}

// `hda shell [--target <port>] <command...>`: debug helper running `hdc shell` against the local
// device with the already-trusted hda host key. Arguments after the target go to the device as-is.
int RunShell(int argc, char **argv)
{
    Options opts;
    int index = 2;
    if (index + 1 < argc && strcmp(argv[index], "--target") == 0) {
        opts.target = argv[index + 1];
        index += 2;
    }
    std::string command;
    for (; index < argc; index++) {
        command += (command.empty() ? "" : " ") + std::string(argv[index]);
    }
    if (command.empty()) {
        return Fail("用法: hda shell [--target <端口>] <命令>");
    }
    std::string err;
    std::string target;
    if (!ResolveTarget(opts, target, err)) {
        return Fail(err);
    }
    std::string work;
    if (!hda::MakeTempDir(TmpDir(), "shell-", work, err)) {
        return Fail(err);
    }
    int rc = 1;
    {
        hda::cli::HdcBackend hdc;
        std::string out;
        if (!hdc.Start(work, HdcKeyPath(), target, err)) {
            fprintf(stderr, "错误: %s\n", err.c_str());
        } else if (!hdc.Shell(command, out, err)) {
            fprintf(stderr, "错误: %s\n", err.c_str());
        } else {
            printf("%s\n", out.c_str());
            rc = 0;
        }
    }
    hda::RemoveTree(work);
    return rc;
}

std::string FormatDate(long long ms)
{
    if (ms <= 0) {
        return "-";
    }
    const time_t t = static_cast<time_t>(ms / 1000);
    struct tm tmv {};
    localtime_r(&t, &tmv);
    char buf[32];
    strftime(buf, sizeof(buf), "%Y-%m-%d", &tmv);
    return buf;
}

// `hda certs [--delete <id|debug>]`：云端证书管理。调试证书数量有上限，中断的安装可能留下临时证书。
int RunCerts(const Options &opts)
{
    hda::DevEcoSession session;
    std::string err;
    if (!ReuseSession(session)) {
        hda::LoginOptions login;
        login.openLoginUrl = [&](const std::string &url) {
            LogInfo("登录链接: " + url);
            if (!opts.noBrowser) {
                std::string ignored;
                RunProgram({"/system/bin/aa", "start", "-A", "ohos.want.action.viewData", "-e",
                            "entity.system.browsable", "-U", url}, ignored, err);
            }
            LogInfo("等待浏览器回调... (也可以粘贴 tempToken 后回车)");
        };
        if (!hda::DevEcoLogin(login, session, err)) {
            return Fail("登录失败: " + err);
        }
        SaveSession(session);
    }
    hda::AgcClient agc(session);
    std::vector<hda::AgcCert> certs;
    if (!agc.ListCerts(certs, err)) {
        return Fail(err);
    }
    if (opts.certDelete.empty()) {
        printf("%s 的证书（%zu）:\n", session.nickName.c_str(), certs.size());
        for (const auto &cert : certs) {
            printf("  %s  %s  %-24s 创建 %s  到期 %s\n", cert.id.c_str(), cert.certType == 1 ? "调试" : "发布",
                   cert.certName.c_str(), FormatDate(cert.createTime).c_str(), FormatDate(cert.expireTime).c_str());
        }
        return 0;
    }
    int failed = 0;
    int deleted = 0;
    for (const auto &cert : certs) {
        const bool match = opts.certDelete == "debug" ? cert.certType == 1 : cert.id == opts.certDelete;
        if (!match) {
            continue;
        }
        if (agc.DeleteCert(cert.id, err)) {
            LogInfo("已删除 " + cert.id + " " + cert.certName);
            deleted++;
        } else {
            LogInfo("删除 " + cert.id + " 失败: " + err);
            failed++;
        }
    }
    if (deleted == 0 && failed == 0) {
        return Fail("没有匹配的证书: " + opts.certDelete);
    }
    return failed == 0 ? 0 : 1;
}

int RunInstall(const Options &opts, bool selfInstall)
{
    InstallSession session;
    std::string err;
    std::string target;
    // 默认用终端的 bm 装到本机；给了 --target（或 HDA_HDC_TARGET）才走 hdc
    const char *envTarget = getenv("HDA_HDC_TARGET");
    const bool viaHdc = !opts.target.empty() || (envTarget != nullptr && *envTarget != '\0');
    if (viaHdc && !ResolveTarget(opts, target, err)) {
        return Fail(err);
    }
    if (!viaHdc && opts.keepSigned.empty()) {
        return Fail("安装到本机请使用 hda 脚本（签名后由终端调用 bm），或加 --keep-signed <path> 后自行执行 bm install -p <path>；"
                    "经 hdc 安装请加 --target <端口>");
    }
    SweepStaleRuns(TmpDir());
    if (!hda::MakeTempDir(TmpDir(), "run-", session.workDir, err)) {
        return Fail(err);
    }
    const std::string &work = session.workDir;

    LogInfo("[1] 获取 HAP");
    std::string hapPath;
    if (!ObtainHap(opts, selfInstall, work, hapPath, err)) {
        return Fail(err);
    }
    // .app：解出各模块（HAP / 应用内 HSP），权限按所有模块合并；按设备类型筛选在知道目标设备之后
    std::vector<hda::AppModule> modules;
    const bool isApp = hda::IsAppPackage(hapPath);
    if (isApp) {
        if (!hda::ExtractAppModules(hapPath, work + "/modules", "", modules, err)) {
            return Fail(err);
        }
    } else {
        hda::AppModule single;
        single.name = "hap";
        single.moduleType = "entry";
        single.path = hapPath;
        modules.push_back(single);
    }
    hda::HapMeta meta;
    if (!hda::ReadHapMeta(modules.front().path, meta, err)) {
        return Fail(err);
    }
    for (size_t i = 1; i < modules.size(); i++) {
        hda::HapMeta other;
        if (!hda::ReadHapMeta(modules[i].path, other, err)) {
            return Fail(modules[i].name + ": " + err);
        }
        for (const std::string &perm : other.requestPermissions) {
            if (std::find(meta.requestPermissions.begin(), meta.requestPermissions.end(), perm) ==
                meta.requestPermissions.end()) {
                meta.requestPermissions.push_back(perm);
            }
        }
    }
    const std::vector<std::string> acl = ResolveAcl(meta, opts.extraAcl);
    LogInfo("  bundleName=" + meta.bundleName + " version=" + (meta.versionName.empty() ? "?" : meta.versionName) +
            " ACL=" + std::to_string(acl.size()));
    if (modules.size() > 1) {
        std::string names;
        for (const auto &module : modules) {
            names += (names.empty() ? "" : "、") + module.name + "（" + module.moduleType + "）";
        }
        LogInfo("  .app 模块: " + names);
    }
    for (const std::string &perm : acl) {
        hda::LogVerbose("  acl: " + perm);
    }

    std::string out;
    std::string udid;
    std::string model;
    if (viaHdc) {
        LogInfo("[2] 连接调试服务 (" + target + ")");
        LogInfo("  如设备弹出「是否允许调试」，请点击「信任/允许」");
        if (Interrupted(err) || !session.hdc.Start(work, HdcKeyPath(), target, err)) {
            return Fail(err + "\n请确认已开启调试，且端口 " + target + " 与开发者选项中显示的一致");
        }
        if (!session.hdc.Shell("bm get --udid", out, err)) {
            return Fail(err);
        }
        udid = FindUdid(out);
        if (udid.empty()) {
            return Fail("无法获取设备 UDID: " + out);
        }
        if (session.hdc.Shell("param get const.product.model", out, err)) {
            model = LastLine(out);
        }
        if (target.rfind("127.0.0.1:", 0) == 0) {
            std::string ignored;
            hda::WriteFile(LocalUdidPath(), udid, ignored);  // 之后不带 --target 也能精确登记本机
        }
    } else if (!opts.udid.empty()) {
        LogInfo("[2] 目标设备");
        udid = FindUdid(opts.udid);
        if (udid.empty()) {
            return Fail("无效的 UDID: " + opts.udid);
        }
        if (opts.keepSigned.empty()) {
            return Fail("--udid 只签名，请同时指定 --keep-signed <path>");
        }
    } else {
        LogInfo("[2] 本机信息");
        // 本机 UDID 统一由鸿蒙调试助手提供；应用没在运行时才用上次记下的，再不行按账号设备签名
        std::string appErr;
        std::string appName;
        const AppResult device = FetchLocalDevice(udid, appName, appErr);
        if (device == AppResult::OK && !FindUdid(udid).empty()) {
            udid = FindUdid(udid);
            model = appName;
            std::string ignored;
            hda::WriteFile(LocalUdidPath(), udid, ignored);
            LogInfo("  本机 UDID 来自鸿蒙调试助手");
        } else {
            udid.clear();
            if (device == AppResult::FAILED) {
                LogInfo("  " + appErr);
            }
            if (hda::ReadFile(LocalUdidPath(), out, err)) {
                udid = FindUdid(out);
            }
        }
        if (model.empty() && RunProgram({"/system/bin/param", "get", "const.product.model"}, out, err)) {
            model = LastLine(out);
        }
        if (udid.empty()) {
            LogInfo("  不知道本机 UDID（鸿蒙调试助手未运行）：签名配置包含账号下全部已登记的设备");
        }
    }
    if (model.empty() || model.find(' ') != std::string::npos || model.find("fail") != std::string::npos) {
        model = "hda-" + (udid.empty() ? std::string("pc") : udid.substr(0, 8));
    }
    if (!udid.empty()) {
        LogInfo("  UDID=" + udid.substr(0, 8) + "... model=" + model);
    }

    // 按目标设备类型挑模块：本机是 2in1；经 hdc 时问设备；只给 UDID 时不筛选
    std::string deviceType;
    if (viaHdc) {
        if (session.hdc.Shell("param get const.product.devicetype", out, err)) {
            deviceType = LastLine(out);
            deviceType = deviceType == "default" ? "phone" : deviceType;
        }
    } else if (opts.udid.empty()) {
        deviceType = "2in1";
    }
    if (modules.size() > 1 && !deviceType.empty() && deviceType.find(' ') == std::string::npos) {
        std::vector<hda::AppModule> fit;
        for (const auto &module : modules) {
            if (module.deviceTypes.empty() ||
                std::find(module.deviceTypes.begin(), module.deviceTypes.end(), deviceType) != module.deviceTypes.end()) {
                fit.push_back(module);
            }
        }
        if (fit.empty() || fit.front().moduleType != "entry") {
            return Fail("这个 .app 没有适用于 " + deviceType + " 设备的模块");
        }
        modules = fit;
    }

    const std::string signedDir = work + "/signed";
    std::vector<std::string> signedFiles;
    // 非空：.app 回包并整体签名后的单个包；安装与 --keep-signed 都只交付它
    std::string signedApp;
    static char nativeBuf[16384];
    // 所有模块用同一份签名材料（同包名，一个 profile）
    auto signAll = [&](const std::string &alias, const std::string &keyPwd, const std::string &keystore,
                       const std::string &cert, const std::string &profile) -> bool {
        signedFiles.clear();
        signedApp.clear();
        if (!hda::MakeDirs(signedDir, 0700)) {
            err = "create " + signedDir + " failed";
            return false;
        }
        for (const auto &module : modules) {
            const std::string name = module.path.substr(module.path.find_last_of('/') + 1);
            // .app 的条目名要和 pack.info 对齐，回包后才能被 bm 认出来；单个 .hap 用临时名即可
            const std::string output = signedDir + "/" + (isApp ? name : "signed.hap");
            if (Interrupted(err) ||
                !NativeOk(HapsigntoolCppSignApp(alias.c_str(), keyPwd.c_str(), keystore.c_str(), keyPwd.c_str(),
                                                cert.c_str(), profile.c_str(), module.path.c_str(), output.c_str(),
                                                "SHA256withECDSA", "zip", "1", "9", nativeBuf, sizeof(nativeBuf)),
                          nativeBuf, "签名 " + name, err)) {
                return false;
            }
            signedFiles.push_back(output);
        }
        if (!isApp) {
            return true;
        }
        // bm 安装 .app 时会校验 APP 包签名：把签名后的模块按 pack.info 回包，再对整包 sign-app
        const std::string packed = work + "/app-unsigned.app";
        if (!hda::PackApp(hapPath, signedFiles, packed, err)) {
            return false;
        }
        signedApp = work + "/signed.app";
        return NativeOk(HapsigntoolCppSignApp(alias.c_str(), keyPwd.c_str(), keystore.c_str(), keyPwd.c_str(),
                                              cert.c_str(), profile.c_str(), packed.c_str(), signedApp.c_str(),
                                              "SHA256withECDSA", "zip", "1", "9", nativeBuf, sizeof(nativeBuf)),
                        nativeBuf, "签名 APP 包", err);
    };

    // 签名完成后：只保存（交给终端的 bm），或经 hdc 安装
    auto finish = [&](const std::string &step) -> int {
        // 只交付一个包文件：.app 输入是回包并整体签名的 .app，单模块是 signed.hap
        const std::string &built = !signedApp.empty() ? signedApp : signedFiles.front();
        if (!opts.keepSigned.empty()) {
            std::string data;
            if (!hda::ReadFile(built, data, err) || !hda::WriteFile(opts.keepSigned, data, err, 0644)) {
                return Fail("保存签名包失败: " + err);
            }
            LogInfo(step + " 已保存签名包: " + opts.keepSigned + "（未安装）");
            return 0;
        }
        LogInfo(step + " 安装 " + meta.bundleName);
        if (Interrupted(err) || !session.hdc.Install(built, out, err)) {
            return Fail("安装失败: " + err);
        }
        hda::LogVerbose(out);
        if (!session.hdc.Shell("bm dump -n " + meta.bundleName, out, err) ||
            out.find(meta.bundleName) == std::string::npos) {
            return Fail("安装命令已执行，但 bm dump 未找到 " + meta.bundleName);
        }
        LogInfo("安装完成: " + meta.bundleName);
        return 0;
    };

    // 默认先用鸿蒙调试助手的签名材料（应用已登录，不用再登录）；self-install 时应用还没装
    if (!opts.useAccount && !selfInstall) {
        LogInfo("[3] 从鸿蒙调试助手获取签名材料");
        AppMaterial app;
        std::string appErr;
        const AppResult result = FetchFromApp(meta.bundleName, acl, udid, model, work, app, appErr);
        if (result == AppResult::OK) {
            LogInfo("  账号: " + app.nickName);
            LogInfo("[4] 签名");
            if (!signAll(app.keyAlias, app.password, app.keystore, app.cert, app.profile)) {
                return Fail(err);
            }
            return finish("[5]");
        }
        LogInfo(result == AppResult::UNREACHABLE ? "  鸿蒙调试助手未运行，改为登录账号并用临时证书签名" :
                "  " + appErr + "\n  改为登录账号并用临时证书签名");
    }

    LogInfo("[3] 生成临时密钥");
    const std::string password = hda::RandomHex(16);
    const std::string p12 = work + "/key.p12";
    const std::string csrPath = work + "/cert.csr";
    const std::string cerPath = work + "/cert.cer";
    const std::string profilePath = work + "/profile.p7b";
    if (!NativeOk(SigningNativeGenerateKeystore(kKeyAlias, password.c_str(), kSubject, p12.c_str(), nativeBuf,
                                                sizeof(nativeBuf)), nativeBuf, "生成密钥", err) ||
        !NativeOk(SigningNativeGenerateCsr(p12.c_str(), password.c_str(), kSubject, csrPath.c_str(), nativeBuf,
                                           sizeof(nativeBuf)), nativeBuf, "生成 CSR", err)) {
        return Fail(err);
    }
    std::string csrPem;
    if (!hda::ReadFile(csrPath, csrPem, err)) {
        return Fail(err);
    }

    LogInfo("[4] 登录华为开发者账号");
    hda::LoginOptions login;
    login.openLoginUrl = [&](const std::string &url) {
        LogInfo("  登录链接: " + url);
        if (!opts.noBrowser) {
            std::string ignored;
            std::string openErr;
            if (viaHdc) {
                session.hdc.Shell("aa start -A ohos.want.action.viewData -e entity.system.browsable -U '" + url + "'",
                                  ignored, openErr);
            } else {
                RunProgram({"/system/bin/aa", "start", "-A", "ohos.want.action.viewData", "-e",
                            "entity.system.browsable", "-U", url}, ignored, openErr);
            }
            LogInfo("  已尝试打开浏览器；未打开请手动访问上面的链接");
        }
        LogInfo("  等待浏览器回调... (也可以粘贴 tempToken 后回车)");
    };
    hda::DevEcoSession devEco;
    if (ReuseSession(devEco)) {
        LogInfo("  复用已保存的登录: " + devEco.nickName);
    } else {
        if (Interrupted(err) || !hda::DevEcoLogin(login, devEco, err)) {
            return Fail("登录失败: " + err);
        }
        SaveSession(devEco);
        LogInfo("  已登录: " + devEco.nickName);
    }
    session.agc = new hda::AgcClient(devEco);
    hda::AgcClient &agc = *session.agc;

    LogInfo("[5] 申请临时调试证书");
    const std::string stamp = std::to_string(static_cast<long long>(time(nullptr)));
    hda::AgcCert cert;
    if (Interrupted(err) || !agc.AddCert("hda_cli_" + stamp, csrPem, 1, cert, err)) {
        return Fail(err);
    }
    session.certId = cert.id;
    if (!agc.DownloadObject(cert.certObjectId, cerPath, err) ||
        !NativeOk(SigningNativeImportCertificate(p12.c_str(), password.c_str(), cerPath.c_str(), p12.c_str(),
                                                 nativeBuf, sizeof(nativeBuf)), nativeBuf, "导入证书", err)) {
        return Fail(err);
    }

    LogInfo("[6] 注册设备并生成一次性 Provision");
    std::vector<hda::AgcDevice> devices;
    if (Interrupted(err) || !agc.ListDevices(devices, err)) {
        return Fail(err);
    }
    std::vector<std::string> deviceIds;
    if (udid.empty()) {
        // 调试 Provision 最多 100 台设备
        for (const auto &d : devices) {
            if (deviceIds.size() < 100) {
                deviceIds.push_back(d.id);
            }
        }
        if (deviceIds.empty()) {
            Fail("账号下还没有登记任何设备：需要用 --target <本机调试端口> 登记本机");
            return kExitNeedRegistration;
        }
    } else {
        auto findDevice = [&]() -> std::string {
            for (const auto &d : devices) {
                if (hda::ToLower(d.udid) == hda::ToLower(udid)) {
                    return d.id;
                }
            }
            return "";
        };
        std::string deviceId = findDevice();
        if (deviceId.empty()) {
            LogInfo("  设备未注册，正在注册 " + model);
            if (!agc.AddDevice(udid, model, kDeviceType, err) || !agc.ListDevices(devices, err)) {
                return Fail(err);
            }
            deviceId = findDevice();
            if (deviceId.empty()) {
                return Fail("设备注册成功但列表中找不到该设备");
            }
        }
        deviceIds.push_back(deviceId);
    }
    std::string provisionUrl;
    if (!agc.CreateProvision("hda_cli_" + stamp, cert.id, deviceIds, meta.bundleName, acl, provisionUrl, err) ||
        !agc.DownloadObject(provisionUrl, profilePath, err)) {
        return Fail(err);
    }

    LogInfo("[7] 签名");
    if (!signAll(kKeyAlias, password, p12, cerPath, profilePath)) {
        return Fail(err);
    }

    return finish("[8]");
}

} // namespace

int main(int argc, char **argv)
{
    if (argc >= 2 && strcmp(argv[1], "shell") == 0) {
        setvbuf(stdout, nullptr, _IOLBF, 0);
        hda::SetLogger([](const std::string &line) { fprintf(stderr, "%s\n", line.c_str()); }, nullptr);
        InstallSignalHandlers();
        return RunShell(argc, argv);
    }
    Options opts;
    if (!ParseArgs(argc, argv, opts)) {
        PrintUsage();
        return 2;
    }
    setvbuf(stdout, nullptr, _IOLBF, 0);
    hda::SetLogger([](const std::string &line) { printf("%s\n", line.c_str()); },
                    [](const std::string &line) {
                        if (g_verbose) {
                            printf("  [v] %s\n", line.c_str());
                        }
                    });
    InstallSignalHandlers();

    if (opts.command.empty() || opts.command == "help") {
        PrintUsage();
        return opts.command.empty() ? 2 : 0;
    }
    if (opts.command == "certs") {
        return RunCerts(opts);
    }
    if (opts.command == "version") {
        printf("hda %s\n", HDA_CLI_VERSION);
        return 0;
    }
    if (opts.command == "self-install") {
        return RunInstall(opts, true);
    }
    if (opts.command == "install") {
        if (opts.hap.empty()) {
            return Fail("install 需要 HAP 路径或 URL");
        }
        return RunInstall(opts, false);
    }
    fprintf(stderr, "未知命令: %s\n", opts.command.c_str());
    PrintUsage();
    return 2;
}
