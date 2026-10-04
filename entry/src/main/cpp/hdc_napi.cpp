#include <atomic>
#include <cerrno>
#include <csignal>
#include <cstring>
#include <fcntl.h>
#include <mutex>
#include <poll.h>
#include <pty.h>
#include <string>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>
#include <vector>

#include "napi/native_api.h"
#include "signing_native_api.h"
#include "hapsigntool_cpp_bridge.h"

struct ExecResult {
    int code = -1;
    std::string stdoutData;
    std::string stderrData;
};

struct ExecJob {
    napi_env env = nullptr;
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    std::string path;
    std::vector<std::string> args;
    ExecResult result;
    bool detached = false;
    bool once = false;
    int timeoutMs = 10000;
};

enum class SigningOp {
    GenerateKeystore = 0,
    GenerateCsr,
    ImportCertificate,
    SignApp,
};

struct SigningJob {
    napi_env env = nullptr;
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    SigningOp op = SigningOp::GenerateKeystore;
    std::string arg1;
    std::string arg2;
    std::string arg3;
    std::string arg4;
    std::string arg5;
    std::string arg6;
    std::string arg7;
    std::string arg8;
    std::string arg9;
    std::string arg10;
    std::string arg11;
    std::string arg12;
    ExecResult result;
};

struct PersistentShell {
    int fd = -1;
    pid_t pid = -1;
    std::string pending;
    std::mutex mutex;
};

static PersistentShell g_shell;
static std::atomic<uint64_t> g_markerSeq {1};

static void SetupRuntimeEnv()
{
    const char *home = "/storage/Users/currentUser";
    setenv("PATH",
        "/data/app/base.org/base_1.0/bin:/data/app/bin:"
        "/data/service/hnp/base.org/base_1.0/bin:/data/service/hnp/bin:/bin:"
        "/usr/local/bin:/usr/bin:/system/bin:/vendor/bin",
        1);
    setenv("HOME", home, 1);
    setenv("PWD", home, 1);
    setenv("PS1", "", 1);
    setenv("ENV", "", 1);
    setenv("BASH_ENV", "", 1);
    setenv("LD_LIBRARY_PATH", "/data/app/base.org/base_1.0/lib", 1);
    setenv("TMUX_TMPDIR", "/data/storage/el2/base/cache", 1);
    chdir(home);
}

static std::string ShellEscape(const std::string &input)
{
    std::string escaped;
    escaped.reserve(input.size() + 2);
    escaped.push_back('\'');
    for (char c : input) {
        if (c == '\'') {
            escaped.append("'\\''");
        } else {
            escaped.push_back(c);
        }
    }
    escaped.push_back('\'');
    return escaped;
}

static std::string BuildShellCommand(const std::string &path, const std::vector<std::string> &args)
{
    std::string command = ShellEscape(path);
    for (const std::string &arg : args) {
        command.push_back(' ');
        command.append(ShellEscape(arg));
    }
    return command;
}
static void StopPersistentShellLocked()
{
    if (g_shell.fd >= 0) {
        close(g_shell.fd);
        g_shell.fd = -1;
    }
    if (g_shell.pid > 0) {
        kill(g_shell.pid, SIGKILL);
        int status = 0;
        waitpid(g_shell.pid, &status, WNOHANG);
        g_shell.pid = -1;
    }
    g_shell.pending.clear();
}

static bool WriteAll(int fd, const std::string &data)
{
    size_t written = 0;
    while (written < data.size()) {
        ssize_t n = write(fd, data.data() + written, data.size() - written);
        if (n > 0) {
            written += static_cast<size_t>(n);
            continue;
        }
        if (n < 0 && errno == EINTR) {
            continue;
        }
        return false;
    }
    return true;
}

static bool EnsurePersistentShellLocked(std::string &err)
{
    if (g_shell.fd >= 0 && g_shell.pid > 0) {
        return true;
    }

    struct winsize ws = {};
    ws.ws_col = 120;
    ws.ws_row = 40;

    struct termios t = {};
    t.c_iflag = ICRNL | IXON | IUTF8;
    t.c_oflag = OPOST | ONLCR;
    t.c_cflag = B38400 | CS8 | CREAD;
    t.c_lflag = ISIG | IEXTEN;
    t.c_cc[VINTR] = 0x3;
    t.c_cc[VQUIT] = 0x1c;
    t.c_cc[VERASE] = 0x7f;
    t.c_cc[VKILL] = 0x15;
    t.c_cc[VEOF] = 0x4;
    t.c_cc[VMIN] = 0x1;
    t.c_cc[VSTART] = 0x11;
    t.c_cc[VSTOP] = 0x13;

    int fd = -1;
    pid_t pid = forkpty(&fd, nullptr, &t, &ws);
    if (pid < 0) {
        err = std::string("forkpty failed: ") + strerror(errno);
        return false;
    }

    if (pid == 0) {
        SetupRuntimeEnv();
        // Prefer absolute /bin/sh and keep lightweight fallbacks for vendor differences.
        execl("/bin/sh", "/bin/sh", nullptr);
        execl("sh", "sh", nullptr);
        execl("/system/bin/sh", "/system/bin/sh", nullptr);
        _exit(127);
    }

    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) {
        fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    }

    g_shell.fd = fd;
    g_shell.pid = pid;
    g_shell.pending.clear();

    // Initialize shell state once.
    const std::string initCmd = "stty -echo; unset PROMPT_COMMAND; PS1=\"\"\n";
    if (!WriteAll(g_shell.fd, initCmd)) {
        err = "failed to initialize shell session";
        StopPersistentShellLocked();
        return false;
    }

    return true;
}

static bool IsAsciiSpace(char c)
{
    return c == ' ' || c == '\t' || c == '\r' || c == '\n';
}

static bool ParseMarkerLine(const std::string &line, const std::string &marker, int &exitCode)
{
    const std::string prefix = marker + ":";
    const size_t markerPos = line.find(prefix);
    if (markerPos == std::string::npos) {
        return false;
    }

    size_t idx = markerPos + prefix.size();
    while (idx < line.size() && IsAsciiSpace(line[idx])) {
        ++idx;
    }
    if (idx >= line.size()) {
        return false;
    }

    int sign = 1;
    if (line[idx] == '-') {
        sign = -1;
        ++idx;
    }
    if (idx >= line.size() || line[idx] < '0' || line[idx] > '9') {
        return false;
    }

    int value = 0;
    for (; idx < line.size(); ++idx) {
        const char c = line[idx];
        if (c >= '0' && c <= '9') {
            value = value * 10 + (c - '0');
            continue;
        }
        break;
    }

    exitCode = value * sign;
    return true;
}

static ExecResult ExecViaPersistentShell(const std::string &path, const std::vector<std::string> &args, int timeoutMs)
{
    ExecResult result;

    std::lock_guard<std::mutex> guard(g_shell.mutex);

    std::string err;
    if (!EnsurePersistentShellLocked(err)) {
        result.stderrData = err;
        return result;
    }

    const std::string command = BuildShellCommand(path, args);
    const uint64_t markerId = g_markerSeq.fetch_add(1);
    const std::string marker = "__HDA_DONE_" + std::to_string(markerId) + "__";
    const std::string wrapped = command + "; rc=$?; echo " + marker + ":$rc";

    if (!WriteAll(g_shell.fd, wrapped + "\n")) {
        result.stderrData = "write to shell failed";
        StopPersistentShellLocked();
        return result;
    }

    std::string data;
    if (!g_shell.pending.empty()) {
        data.swap(g_shell.pending);
    }

    const int pollTimeoutMs = 100;
    const int maxWaitMs = timeoutMs > 0 ? timeoutMs : 10000;
    int waitedMs = 0;
    std::string lastInvalidMarkerLine;

    while (waitedMs <= maxWaitMs) {
        size_t searchFrom = 0;
        while (true) {
            size_t markerPos = data.find(marker + ":", searchFrom);
            if (markerPos == std::string::npos) {
                break;
            }

            size_t lineEnd = data.find(static_cast<char>(10), markerPos);
            if (lineEnd == std::string::npos) {
                break;
            }

            size_t markerLineStart = markerPos;
            while (markerLineStart > 0 && data[markerLineStart - 1] != static_cast<char>(10)) {
                markerLineStart--;
            }

            const std::string markerLine = data.substr(markerLineStart, lineEnd - markerLineStart);
            int exitCode = -1;
            bool candidateLine = true;
            for (size_t i = markerLineStart; i < markerPos; ++i) {
                const char c = data[i];
                if (!(IsAsciiSpace(c) || c == '>')) {
                    candidateLine = false;
                    break;
                }
            }
            if (!candidateLine) {
                searchFrom = lineEnd + 1;
                continue;
            }

            if (ParseMarkerLine(markerLine, marker, exitCode)) {
                result.code = exitCode;
                result.stdoutData = data.substr(0, markerLineStart);
                g_shell.pending = data.substr(lineEnd + 1);
                return result;
            }

            lastInvalidMarkerLine = markerLine;
            searchFrom = lineEnd + 1;
        }

        struct pollfd pfd;
        pfd.fd = g_shell.fd;
        pfd.events = POLLIN | POLLHUP;
        pfd.revents = 0;

        int pr = poll(&pfd, 1, pollTimeoutMs);
        if (pr > 0 && (pfd.revents & (POLLIN | POLLHUP))) {
            char buf[4096] = {0};
            ssize_t n = read(g_shell.fd, buf, sizeof(buf));
            if (n > 0) {
                data.append(buf, static_cast<size_t>(n));
                continue;
            }
            if (n == 0) {
                result.code = -1;
                result.stderrData = "shell session closed";
                StopPersistentShellLocked();
                return result;
            }
            if (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) {
                // continue waiting
            } else {
                result.code = -1;
                result.stderrData = std::string("read shell failed: ") + strerror(errno);
                StopPersistentShellLocked();
                return result;
            }
        }

        waitedMs += pollTimeoutMs;
    }

    result.code = -1;
    if (!lastInvalidMarkerLine.empty()) {
        result.stderrData = std::string("failed to parse shell marker: ") + lastInvalidMarkerLine;
    } else {
        result.stderrData = std::string("command timeout after ") + std::to_string(maxWaitMs) + "ms";
    }
    StopPersistentShellLocked();
    return result;
}
static ExecResult ExecFileWithTimeoutInternal(const std::string &path, const std::vector<std::string> &args, int timeoutMs)
{
    return ExecViaPersistentShell(path, args, timeoutMs);
}

static ExecResult ExecDetachedInternal(const std::string &path, const std::vector<std::string> &args)
{
    // Keep detached API compatibility. In persistent-shell mode we still serialize commands,
    // and return success as soon as the shell confirms command submission/execution.
    return ExecViaPersistentShell(path, args, 5000);
}

// 直接 exec 一个外部二进制：不经过 shell，也不分配 PTY。
// 应用沙箱里 forkpty 会 EACCES（拿不到 /dev/ptmx、/dev/pts/*），
// 而 pipe + fork + execve 是沙箱允许的（与 demo 的 runThirdPartyCommand 同一做法）。
static ExecResult ExecFileOnceInternal(const std::string &path, const std::vector<std::string> &args, int timeoutMs)
{
    ExecResult result;

    struct stat targetStat = {};
    if (stat(path.c_str(), &targetStat) != 0) {
        const int statErrno = errno;
        result.code = -1;
        result.stderrData = "exec target missing: path=" + path +
            " errno=" + std::to_string(statErrno) + " (" + std::string(strerror(statErrno)) + ")";
        return result;
    }
    if (access(path.c_str(), X_OK) != 0) {
        const int accessErrno = errno;
        result.code = -1;
        result.stderrData = "exec target not executable: path=" + path +
            " errno=" + std::to_string(accessErrno) + " (" + std::string(strerror(accessErrno)) + ")";
        return result;
    }

    int pipeFd[2] = {-1, -1};
    if (pipe(pipeFd) != 0) {
        const int pipeErrno = errno;
        result.code = -1;
        result.stderrData = std::string("pipe failed: ") + strerror(pipeErrno);
        return result;
    }

    std::string commandName = path;
    const size_t slashPos = commandName.find_last_of('/');
    if (slashPos != std::string::npos) {
        commandName = commandName.substr(slashPos + 1);
    }
    std::vector<std::string> argStore;
    argStore.push_back(commandName);
    for (size_t i = 0; i < args.size(); ++i) {
        argStore.push_back(args[i]);
    }
    std::vector<char *> argVector;
    argVector.reserve(argStore.size() + 1);
    for (size_t i = 0; i < argStore.size(); ++i) {
        argVector.push_back(const_cast<char *>(argStore[i].c_str()));
    }
    argVector.push_back(nullptr);

    extern char **environ;
    const pid_t child = fork();
    if (child < 0) {
        const int forkErrno = errno;
        close(pipeFd[0]);
        close(pipeFd[1]);
        result.code = -1;
        result.stderrData = std::string("fork failed: ") + strerror(forkErrno);
        return result;
    }
    if (child == 0) {
        close(pipeFd[0]);
        if (dup2(pipeFd[1], STDOUT_FILENO) < 0 || dup2(pipeFd[1], STDERR_FILENO) < 0) {
            _exit(126);
        }
        close(pipeFd[1]);
        execve(path.c_str(), argVector.data(), environ);
        const int execErrno = errno;
        const std::string execMessage = "execve failed: errno=" + std::to_string(execErrno) +
            " (" + std::string(strerror(execErrno)) + ")\n";
        (void)write(STDERR_FILENO, execMessage.data(), execMessage.size());
        _exit(127);
    }

    close(pipeFd[1]);
    const int pipeFlags = fcntl(pipeFd[0], F_GETFL, 0);
    if (pipeFlags >= 0) {
        (void)fcntl(pipeFd[0], F_SETFL, pipeFlags | O_NONBLOCK);
    }

    constexpr int sliceMs = 50;
    const int maxWaitMs = timeoutMs > 0 ? timeoutMs : 10000;
    int waitedMs = 0;
    bool eof = false;
    std::string output;
    char buffer[4096] = {0};

    while (!eof && waitedMs <= maxWaitMs) {
        struct pollfd pfd = {};
        pfd.fd = pipeFd[0];
        pfd.events = POLLIN;
        const int pollResult = poll(&pfd, 1, sliceMs);
        if (pollResult > 0) {
            for (;;) {
                const ssize_t readSize = read(pipeFd[0], buffer, sizeof(buffer));
                if (readSize > 0) {
                    output.append(buffer, static_cast<size_t>(readSize));
                    continue;
                }
                if (readSize == 0) {
                    // 子进程关闭了写端（正常结束），EOF 即完成信号。
                    eof = true;
                }
                break;
            }
        }
        if (!eof) {
            waitedMs += sliceMs;
        }
    }

    int childStatus = 0;
    bool reaped = false;
    for (int attempt = 0; attempt < 40 && !reaped; ++attempt) {
        const pid_t reapedPid = waitpid(child, &childStatus, WNOHANG);
        if (reapedPid == child) {
            reaped = true;
            break;
        }
        if (reapedPid < 0 && errno != EINTR) {
            break;
        }
        usleep(50 * 1000);
    }
    bool killed = false;
    if (!reaped) {
        killed = true;
        kill(child, SIGKILL);
        waitpid(child, &childStatus, 0);
    }
    close(pipeFd[0]);

    if (!eof) {
        output += "\ncommand timeout after " + std::to_string(maxWaitMs) + "ms";
        result.code = -1;
        result.stdoutData = output;
        return result;
    }
    if (killed) {
        output += "\ncommand did not exit after closing its output";
        result.code = -1;
        result.stdoutData = output;
        return result;
    }
    result.code = WIFEXITED(childStatus) ? WEXITSTATUS(childStatus) : -1;
    result.stdoutData = output;
    return result;
}

static bool ParseExecArgsValues(napi_env env, napi_value pathValue, napi_value argsValue, std::string &path,
    std::vector<std::string> &args, std::string &err)
{
    size_t pathLen = 0;
    napi_status nstatus = napi_get_value_string_utf8(env, pathValue, nullptr, 0, &pathLen);
    if (nstatus != napi_ok) {
        err = "invalid path argument";
        return false;
    }

    std::string pathBuf(pathLen + 1, '\0');
    size_t copied = 0;
    napi_get_value_string_utf8(env, pathValue, pathBuf.data(), pathBuf.size(), &copied);
    path = pathBuf.substr(0, copied);

    bool isArray = false;
    napi_is_array(env, argsValue, &isArray);
    if (!isArray) {
        err = "args must be string[]";
        return false;
    }

    uint32_t len = 0;
    napi_get_array_length(env, argsValue, &len);
    args.clear();
    args.reserve(len);

    for (uint32_t i = 0; i < len; ++i) {
        napi_value item = nullptr;
        napi_get_element(env, argsValue, i, &item);

        size_t itemLen = 0;
        nstatus = napi_get_value_string_utf8(env, item, nullptr, 0, &itemLen);
        if (nstatus != napi_ok) {
            err = "args must contain only strings";
            return false;
        }

        std::string argBuf(itemLen + 1, '\0');
        size_t itemCopied = 0;
        napi_get_value_string_utf8(env, item, argBuf.data(), argBuf.size(), &itemCopied);
        args.push_back(argBuf.substr(0, itemCopied));
    }

    return true;
}

static napi_value MakeExecResult(napi_env env, const ExecResult &result)
{
    napi_value obj = nullptr;
    napi_create_object(env, &obj);

    napi_value code = nullptr;
    napi_create_int32(env, result.code, &code);
    napi_set_named_property(env, obj, "code", code);

    napi_value stdoutValue = nullptr;
    napi_create_string_utf8(env, result.stdoutData.c_str(), NAPI_AUTO_LENGTH, &stdoutValue);
    napi_set_named_property(env, obj, "stdout", stdoutValue);

    napi_value stderrValue = nullptr;
    napi_create_string_utf8(env, result.stderrData.c_str(), NAPI_AUTO_LENGTH, &stderrValue);
    napi_set_named_property(env, obj, "stderr", stderrValue);

    return obj;
}

static void ExecWork(napi_env env, void *data)
{
    (void)env;
    ExecJob *job = static_cast<ExecJob *>(data);
    if (job == nullptr) {
        return;
    }

    if (job->detached) {
        job->result = ExecDetachedInternal(job->path, job->args);
    } else if (job->once) {
        job->result = ExecFileOnceInternal(job->path, job->args, job->timeoutMs);
    } else {
        job->result = ExecFileWithTimeoutInternal(job->path, job->args, job->timeoutMs);
    }
}

static void ExecComplete(napi_env env, napi_status status, void *data)
{
    ExecJob *job = static_cast<ExecJob *>(data);
    if (job == nullptr) {
        return;
    }

    if (status != napi_ok) {
        napi_value errMsg = nullptr;
        napi_create_string_utf8(env, "async work failed", NAPI_AUTO_LENGTH, &errMsg);
        napi_reject_deferred(env, job->deferred, errMsg);
    } else {
        napi_value result = MakeExecResult(env, job->result);
        napi_resolve_deferred(env, job->deferred, result);
    }

    napi_delete_async_work(env, job->work);
    delete job;
}

static napi_value QueueExecPromise(napi_env env, ExecJob *job, const char *resource)
{
    napi_value promise = nullptr;
    napi_create_promise(env, &job->deferred, &promise);

    napi_value resourceName = nullptr;
    napi_create_string_utf8(env, resource, NAPI_AUTO_LENGTH, &resourceName);

    napi_create_async_work(env, nullptr, resourceName, ExecWork, ExecComplete, job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

static napi_value ExecFileAsync(napi_env env, napi_callback_info info)
{
    constexpr size_t argc = 2;
    napi_value argv[argc] = {nullptr, nullptr};
    size_t realArgc = argc;
    napi_get_cb_info(env, info, &realArgc, argv, nullptr, nullptr);

    if (realArgc < 2) {
        napi_throw_error(env, nullptr, "execFileAsync expects (path: string, args: string[])");
        return nullptr;
    }

    ExecJob *job = new ExecJob();
    job->env = env;
    job->detached = false;
    job->timeoutMs = 10000;

    std::string parseErr;
    if (!ParseExecArgsValues(env, argv[0], argv[1], job->path, job->args, parseErr)) {
        delete job;
        napi_throw_error(env, nullptr, parseErr.c_str());
        return nullptr;
    }

    return QueueExecPromise(env, job, "ExecFileAsync");
}

static napi_value ExecFileWithTimeoutAsync(napi_env env, napi_callback_info info)
{
    constexpr size_t argc = 3;
    napi_value argv[argc] = {nullptr, nullptr, nullptr};
    size_t realArgc = argc;
    napi_get_cb_info(env, info, &realArgc, argv, nullptr, nullptr);

    if (realArgc < 3) {
        napi_throw_error(env, nullptr, "execFileWithTimeoutAsync expects (path: string, args: string[], timeoutMs: number)");
        return nullptr;
    }

    int32_t timeoutMs = 10000;
    napi_status timeoutStatus = napi_get_value_int32(env, argv[2], &timeoutMs);
    if (timeoutStatus != napi_ok || timeoutMs <= 0) {
        napi_throw_error(env, nullptr, "timeoutMs must be a positive int32");
        return nullptr;
    }

    ExecJob *job = new ExecJob();
    job->env = env;
    job->detached = false;
    job->timeoutMs = timeoutMs;

    std::string parseErr;
    if (!ParseExecArgsValues(env, argv[0], argv[1], job->path, job->args, parseErr)) {
        delete job;
        napi_throw_error(env, nullptr, parseErr.c_str());
        return nullptr;
    }

    return QueueExecPromise(env, job, "ExecFileWithTimeoutAsync");
}

static napi_value ExecDetachedAsync(napi_env env, napi_callback_info info)
{
    constexpr size_t argc = 2;
    napi_value argv[argc] = {nullptr, nullptr};
    size_t realArgc = argc;
    napi_get_cb_info(env, info, &realArgc, argv, nullptr, nullptr);

    if (realArgc < 2) {
        napi_throw_error(env, nullptr, "execDetachedAsync expects (path: string, args: string[])");
        return nullptr;
    }

    ExecJob *job = new ExecJob();
    job->env = env;
    job->detached = true;

    std::string parseErr;
    if (!ParseExecArgsValues(env, argv[0], argv[1], job->path, job->args, parseErr)) {
        delete job;
        napi_throw_error(env, nullptr, parseErr.c_str());
        return nullptr;
    }

    return QueueExecPromise(env, job, "ExecDetachedAsync");
}

// NAPI: execFileOnceAsync(path, args, timeoutMs)
// 与 execFileWithTimeoutAsync 的区别：这是「直连 exec」，不经过常驻 shell、不分配 PTY。
// 应用沙箱里 forkpty 会被拒（Permission denied），所以调用外部二进制（如 bm）走这条。
static napi_value ExecFileOnceAsync(napi_env env, napi_callback_info info)
{
    constexpr size_t argc = 3;
    napi_value argv[argc] = {nullptr, nullptr, nullptr};
    size_t realArgc = argc;
    napi_get_cb_info(env, info, &realArgc, argv, nullptr, nullptr);

    if (realArgc < 3) {
        napi_throw_error(env, nullptr, "execFileOnceAsync expects (path: string, args: string[], timeoutMs: number)");
        return nullptr;
    }

    int32_t timeoutMs = 10000;
    napi_status timeoutStatus = napi_get_value_int32(env, argv[2], &timeoutMs);
    if (timeoutStatus != napi_ok || timeoutMs <= 0) {
        napi_throw_error(env, nullptr, "timeoutMs must be a positive int32");
        return nullptr;
    }

    ExecJob *job = new ExecJob();
    job->env = env;
    job->once = true;
    job->timeoutMs = timeoutMs;

    std::string parseErr;
    if (!ParseExecArgsValues(env, argv[0], argv[1], job->path, job->args, parseErr)) {
        delete job;
        napi_throw_error(env, nullptr, parseErr.c_str());
        return nullptr;
    }

    return QueueExecPromise(env, job, "ExecFileOnceAsync");
}

static bool ParseSingleStringArg(napi_env env, napi_value value, std::string &out, const char *errMsg)
{
    size_t len = 0;
    napi_status status = napi_get_value_string_utf8(env, value, nullptr, 0, &len);
    if (status != napi_ok) {
        napi_throw_error(env, nullptr, errMsg);
        return false;
    }
    std::string buf(len + 1, '\0');
    size_t copied = 0;
    napi_get_value_string_utf8(env, value, buf.data(), buf.size(), &copied);
    out = buf.substr(0, copied);
    return true;
}

static bool ParseStringArgAt(napi_env env, napi_value value, std::string &out, const char *label)
{
    std::string err = std::string(label) + " must be a string";
    return ParseSingleStringArg(env, value, out, err.c_str());
}

static void SigningWork(napi_env env, void *data)
{
    (void)env;
    auto *job = static_cast<SigningJob *>(data);
    std::vector<char> output(131072, 0);
    int rc = -1;
    switch (job->op) {
        case SigningOp::GenerateKeystore:
            rc = SigningNativeGenerateKeystore(job->arg1.c_str(), job->arg2.c_str(), job->arg3.c_str(),
                                               job->arg4.c_str(), output.data(), output.size());
            break;
        case SigningOp::GenerateCsr:
            rc = SigningNativeGenerateCsr(job->arg1.c_str(), job->arg2.c_str(), job->arg3.c_str(), job->arg4.c_str(),
                                          output.data(), output.size());
            break;
        case SigningOp::ImportCertificate:
            rc = SigningNativeImportCertificate(job->arg1.c_str(), job->arg2.c_str(), job->arg3.c_str(),
                                                job->arg4.c_str(), output.data(), output.size());
            break;
        case SigningOp::SignApp:
            rc = HapsigntoolCppSignApp(job->arg1.c_str(), job->arg2.c_str(), job->arg3.c_str(), job->arg4.c_str(),
                                       job->arg5.c_str(), job->arg6.c_str(), job->arg7.c_str(), job->arg8.c_str(),
                                       job->arg9.c_str(), job->arg10.c_str(), job->arg11.c_str(),
                                       job->arg12.c_str(), output.data(), output.size());
            break;
    }
    job->result.code = rc;
    const std::string outStr(output.data());
    if (rc == 0) {
        job->result.stdoutData = outStr;
    } else {
        job->result.stderrData = outStr.empty() ? "signing native operation failed" : outStr;
    }
}

static void SigningComplete(napi_env env, napi_status status, void *data)
{
    auto *job = static_cast<SigningJob *>(data);
    if (status != napi_ok) {
        napi_value errMsg = nullptr;
        napi_create_string_utf8(env, "signing async work failed", NAPI_AUTO_LENGTH, &errMsg);
        napi_reject_deferred(env, job->deferred, errMsg);
    } else {
        napi_value result = MakeExecResult(env, job->result);
        napi_resolve_deferred(env, job->deferred, result);
    }
    napi_delete_async_work(env, job->work);
    delete job;
}

static napi_value QueueSigningPromise(napi_env env, SigningJob *job, const char *resource)
{
    napi_value promise = nullptr;
    napi_create_promise(env, &job->deferred, &promise);

    napi_value resourceName = nullptr;
    napi_create_string_utf8(env, resource, NAPI_AUTO_LENGTH, &resourceName);
    napi_create_async_work(env, nullptr, resourceName, SigningWork, SigningComplete, job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

static napi_value SigningGenerateKeystoreAsync(napi_env env, napi_callback_info info)
{
    constexpr size_t argc = 4;
    napi_value argv[argc] = {nullptr, nullptr, nullptr, nullptr};
    size_t realArgc = argc;
    napi_get_cb_info(env, info, &realArgc, argv, nullptr, nullptr);
    if (realArgc < argc) {
        napi_throw_error(env, nullptr, "signingGenerateKeystoreAsync expects (alias, password, subject, p12Path)");
        return nullptr;
    }
    auto *job = new SigningJob();
    job->env = env;
    job->op = SigningOp::GenerateKeystore;
    if (!ParseStringArgAt(env, argv[0], job->arg1, "alias") ||
        !ParseStringArgAt(env, argv[1], job->arg2, "password") ||
        !ParseStringArgAt(env, argv[2], job->arg3, "subject") ||
        !ParseStringArgAt(env, argv[3], job->arg4, "p12Path")) {
        delete job;
        return nullptr;
    }
    return QueueSigningPromise(env, job, "signingGenerateKeystoreAsync");
}

static napi_value SigningGenerateCsrAsync(napi_env env, napi_callback_info info)
{
    constexpr size_t argc = 4;
    napi_value argv[argc] = {nullptr, nullptr, nullptr, nullptr};
    size_t realArgc = argc;
    napi_get_cb_info(env, info, &realArgc, argv, nullptr, nullptr);
    if (realArgc < argc) {
        napi_throw_error(env, nullptr, "signingGenerateCsrAsync expects (p12Path, password, subject, csrPath)");
        return nullptr;
    }
    auto *job = new SigningJob();
    job->env = env;
    job->op = SigningOp::GenerateCsr;
    if (!ParseStringArgAt(env, argv[0], job->arg1, "p12Path") ||
        !ParseStringArgAt(env, argv[1], job->arg2, "password") ||
        !ParseStringArgAt(env, argv[2], job->arg3, "subject") ||
        !ParseStringArgAt(env, argv[3], job->arg4, "csrPath")) {
        delete job;
        return nullptr;
    }
    return QueueSigningPromise(env, job, "signingGenerateCsrAsync");
}

static napi_value SigningImportCertificateAsync(napi_env env, napi_callback_info info)
{
    constexpr size_t argc = 4;
    napi_value argv[argc] = {nullptr, nullptr, nullptr, nullptr};
    size_t realArgc = argc;
    napi_get_cb_info(env, info, &realArgc, argv, nullptr, nullptr);
    if (realArgc < argc) {
        napi_throw_error(env, nullptr, "signingImportCertificateAsync expects (p12Path, password, certPath, outputP12Path)");
        return nullptr;
    }
    auto *job = new SigningJob();
    job->env = env;
    job->op = SigningOp::ImportCertificate;
    if (!ParseStringArgAt(env, argv[0], job->arg1, "p12Path") ||
        !ParseStringArgAt(env, argv[1], job->arg2, "password") ||
        !ParseStringArgAt(env, argv[2], job->arg3, "certPath") ||
        !ParseStringArgAt(env, argv[3], job->arg4, "outputP12Path")) {
        delete job;
        return nullptr;
    }
    return QueueSigningPromise(env, job, "signingImportCertificateAsync");
}

static napi_value SigningSignAppAsync(napi_env env, napi_callback_info info)
{
    constexpr size_t argc = 12;
    napi_value argv[argc] = {nullptr, nullptr, nullptr, nullptr, nullptr, nullptr,
                             nullptr, nullptr, nullptr, nullptr, nullptr, nullptr};
    size_t realArgc = argc;
    napi_get_cb_info(env, info, &realArgc, argv, nullptr, nullptr);
    if (realArgc < argc) {
        napi_throw_error(env, nullptr,
            "signingSignAppAsync expects "
            "(keyAlias, keyPwd, keystoreFile, keystorePwd, appCertFile, profileFile, inFile, outFile,"
            " signAlg, inForm, signCode, compatibleVersion)");
        return nullptr;
    }
    auto *job = new SigningJob();
    job->env = env;
    job->op = SigningOp::SignApp;
    if (!ParseStringArgAt(env, argv[0], job->arg1, "keyAlias") ||
        !ParseStringArgAt(env, argv[1], job->arg2, "keyPwd") ||
        !ParseStringArgAt(env, argv[2], job->arg3, "keystoreFile") ||
        !ParseStringArgAt(env, argv[3], job->arg4, "keystorePwd") ||
        !ParseStringArgAt(env, argv[4], job->arg5, "appCertFile") ||
        !ParseStringArgAt(env, argv[5], job->arg6, "profileFile") ||
        !ParseStringArgAt(env, argv[6], job->arg7, "inFile") ||
        !ParseStringArgAt(env, argv[7], job->arg8, "outFile") ||
        !ParseStringArgAt(env, argv[8], job->arg9, "signAlg") ||
        !ParseStringArgAt(env, argv[9], job->arg10, "inForm") ||
        !ParseStringArgAt(env, argv[10], job->arg11, "signCode") ||
        !ParseStringArgAt(env, argv[11], job->arg12, "compatibleVersion")) {
        delete job;
        return nullptr;
    }
    return QueueSigningPromise(env, job, "signingSignAppAsync");
}

napi_value HdaHdcClientAsync(napi_env env, napi_callback_info info);
void HdaCoreRegister(napi_env env, napi_value exports);

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports)
{
    napi_property_descriptor desc[] = {
        {"execFileAsync", nullptr, ExecFileAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"execFileWithTimeoutAsync", nullptr, ExecFileWithTimeoutAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"execFileOnceAsync", nullptr, ExecFileOnceAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"hdcClientAsync", nullptr, HdaHdcClientAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"execDetachedAsync", nullptr, ExecDetachedAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"signingGenerateKeystoreAsync", nullptr, SigningGenerateKeystoreAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"signingGenerateCsrAsync", nullptr, SigningGenerateCsrAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"signingImportCertificateAsync", nullptr, SigningImportCertificateAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"signingSignAppAsync", nullptr, SigningSignAppAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    HdaCoreRegister(env, exports);
    return exports;
}
EXTERN_C_END

static napi_module hdcNapiModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "hdc_napi",
    .nm_priv = ((void *)0),
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterHdcNapiModule(void)
{
    napi_module_register(&hdcNapiModule);
}
