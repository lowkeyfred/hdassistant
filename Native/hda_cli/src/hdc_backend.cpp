#include "hdc_backend.h"

#include <cerrno>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <iostream>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include "hdc_embed.h"
#include "hda/core.h"

namespace hda {
namespace cli {
namespace {

const int kServerStartAttempts = 30;
const int kConnectAttempts = 10;

int ServerPort()
{
    const char *env = getenv("HDA_HDC_SERVER_PORT");
    int port = env != nullptr ? atoi(env) : 0;
    return (port > 0 && port <= 65535) ? port : 18719;
}

// Child: a regular `hdc -m` server listening on listen; dies with the parent.
[[noreturn]] void ServerMain(const std::string &workDir, const std::string &keyPath, const std::string &listen)
{
    const std::string logPath = workDir + "/hdc-server.log";
    prctl(PR_SET_PDEATHSIG, SIGKILL);
    signal(SIGINT, SIG_IGN);
    signal(SIGTERM, SIG_DFL);
    int logFd = open(logPath.c_str(), O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
    if (logFd >= 0) {
        dup2(logFd, STDOUT_FILENO);
        dup2(logFd, STDERR_FILENO);
        close(logFd);
    }
    // The server lock and logs live under $HOME; keep them (and the UDS socket) in the work dir,
    // away from the terminal's own hdc server (/data/hdc/hdc_debug/hdc_server).
    setenv("HOME", workDir.c_str(), 1);
    mkdir((workDir + "/.hdc").c_str(), 0700);
    HdcEmbed::Init(2);  // LOG_WARN
    HdcEmbed::SetHostKeyPath(keyPath);
    HdcEmbed::SetServerSocket(workDir + "/hdc.sock");
    // USB 设备归鸿蒙调试助手里的 hdc server；CLI 只连 ip:port，别去抢
    HdcEmbed::SetUsbEnabled(false);
    HdcEmbed::RunServer(listen);
    _exit(1);
}

bool ContainsAny(const std::string &text, std::initializer_list<const char *> needles)
{
    const std::string lower = ToLower(text);
    for (const char *n : needles) {
        if (lower.find(n) != std::string::npos) {
            return true;
        }
    }
    return false;
}

// `list targets -v` 中以 target 开头的那一行；没有返回空
std::string TargetLine(const std::string &targets, const std::string &target)
{
    size_t start = 0;
    while (start < targets.size()) {
        size_t end = targets.find('\n', start);
        if (end == std::string::npos) {
            end = targets.size();
        }
        const std::string line = targets.substr(start, end - start);
        if (line.compare(0, target.size(), target) == 0 &&
            (line.size() == target.size() || isspace(static_cast<unsigned char>(line[target.size()])))) {
            return line;
        }
        start = end + 1;
    }
    return "";
}

} // namespace

HdcBackend::~HdcBackend()
{
    Stop();
}

bool HdcBackend::Start(const std::string &workDir, const std::string &keyPath, const std::string &target,
                       std::string &err)
{
    workDir_ = workDir;
    target_ = target;
    const size_t slash = keyPath.rfind('/');
    if (slash != std::string::npos && !MakeDirs(keyPath.substr(0, slash))) {
        err = "create " + keyPath.substr(0, slash) + " failed: " + strerror(errno);
        return false;
    }
    const int port = ServerPort();
    listen_ = "::ffff:127.0.0.1:" + std::to_string(port);
    // hdc client temp files go under TMPDIR; only user storage is writable.
    setenv("TMPDIR", workDir.c_str(), 1);

    fflush(stdout);
    fflush(stderr);
    const pid_t pid = fork();
    if (pid < 0) {
        err = std::string("fork failed: ") + strerror(errno);
        return false;
    }
    if (pid == 0) {
        ServerMain(workDir, keyPath, listen_);
    }
    serverPid_ = pid;

    HdcEmbed::Init(0);  // client: no log output mixed into the captured command output

    // Wait for the server to accept clients.
    std::string out;
    bool serverUp = false;
    for (int i = 0; i < kServerStartAttempts && !serverUp; i++) {
        if (g_interrupted.load()) {
            err = "interrupted";
            Stop();
            return false;
        }
        int status = 0;
        if (waitpid(serverPid_, &status, WNOHANG) == serverPid_) {
            serverPid_ = -1;
            err = "hdc server exited (see " + workDir + "/hdc-server.log)";
            return false;
        }
        usleep(200 * 1000);
        if (RunClient("list targets", out, err) && !ContainsAny(out, {"connect server failed"})) {
            serverUp = true;
        }
    }
    if (!serverUp) {
        err = "hdc server did not start: " + out;
        Stop();
        return false;
    }

    bool hinted = false;
    for (int attempt = 0; attempt < kConnectAttempts; attempt++) {
        if (g_interrupted.load()) {
            err = "interrupted";
            Stop();
            return false;
        }
        if (!RunClient("tconn " + target, out, err)) {
            Stop();
            return false;
        }
        LogVerbose("hdc tconn: " + out);
        std::string targets;
        RunClient("list targets -v", targets, err);
        LogVerbose("hdc targets: " + targets);
        // 只看本目标那一行：其他设备（例如未授权的）不影响
        const std::string line = TargetLine(targets, target);
        if (ContainsAny(line, {"connected"}) && !ContainsAny(line, {"unauthorized"})) {
            return true;
        }
        if (!hinted) {
            LogInfo("  正在连接 " + target + "，如设备弹出调试授权，请点击允许...");
            hinted = true;
        }
        sleep(3);
    }
    err = "connect " + target + " failed: " + out;
    Stop();
    return false;
}

bool HdcBackend::RunClient(const std::string &command, std::string &output, std::string &err)
{
    if (serverPid_ <= 0) {
        err = "hdc server not running";
        return false;
    }
    // Client output goes to stdout/stderr; capture via a file so large output cannot block.
    const std::string capturePath = workDir_ + "/hdc-client.out";
    int fd = open(capturePath.c_str(), O_RDWR | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
    if (fd < 0) {
        err = std::string("open capture file failed: ") + strerror(errno);
        return false;
    }
    fflush(stdout);
    fflush(stderr);
    std::cout.flush();
    std::cerr.flush();
    const int savedOut = dup(STDOUT_FILENO);
    const int savedErr = dup(STDERR_FILENO);
    dup2(fd, STDOUT_FILENO);
    dup2(fd, STDERR_FILENO);
    close(fd);

    HdcEmbed::RunClient(command, listen_, target_);

    fflush(stdout);
    fflush(stderr);
    std::cout.flush();
    std::cerr.flush();
    dup2(savedOut, STDOUT_FILENO);
    dup2(savedErr, STDERR_FILENO);
    close(savedOut);
    close(savedErr);

    std::string readErr;
    if (!ReadFile(capturePath, output, readErr)) {
        err = readErr;
        return false;
    }
    unlink(capturePath.c_str());
    output = Trim(output);
    return true;
}

bool HdcBackend::Shell(const std::string &command, std::string &output, std::string &err)
{
    return RunClient("shell " + command, output, err);
}

bool HdcBackend::Install(const std::string &hapPath, std::string &output, std::string &err)
{
    if (hapPath.find_first_of(" \t\"'") != std::string::npos) {
        err = "HAP path must not contain spaces or quotes: " + hapPath;
        return false;
    }
    if (!RunClient("install -r " + hapPath, output, err)) {
        return false;
    }
    if (ContainsAny(output, {"[fail]", "error"}) || !ContainsAny(output, {"success"})) {
        err = output.empty() ? "hdc install produced no output" : output;
        return false;
    }
    return true;
}

void HdcBackend::Stop()
{
    if (serverPid_ > 0) {
        int status = 0;
        kill(serverPid_, SIGTERM);
        for (int i = 0; i < 20; i++) {
            const pid_t rc = waitpid(serverPid_, &status, WNOHANG);
            // hdc's InitProcess ignores SIGCHLD, so the child may already be reaped (ECHILD).
            if (rc == serverPid_ || (rc < 0 && errno == ECHILD)) {
                serverPid_ = -1;
                return;
            }
            usleep(100 * 1000);
        }
        kill(serverPid_, SIGKILL);
        waitpid(serverPid_, &status, 0);
        serverPid_ = -1;
    }
}

} // namespace cli
} // namespace hda
