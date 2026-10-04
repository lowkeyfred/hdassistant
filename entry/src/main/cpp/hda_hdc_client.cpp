// hdc client for the app process: runs one `hdc <command>` against the server child
// (hdc_child_main.cpp) and returns its console output.
//
// RunClientMode prints to stdout/stderr, so the call redirects the process's stdout/stderr to a
// capture file. That is process-global, hence one command at a time (g_clientMutex).
#include <cerrno>
#include <cstdio>
#include <cstdint>
#include <cstring>
#include <fcntl.h>
#include <iostream>
#include <mutex>
#include <string>
#include <unistd.h>

#include "hdc_embed.h"
#include "napi/native_api.h"

namespace {
std::mutex g_clientMutex;

struct ClientJob {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    std::string command;
    std::string connectKey;
    std::string listen;
    std::string capturePath;
    int code = 0;
    std::string output;
};

std::string ReadAll(const std::string &path)
{
    std::string out;
    FILE *fp = fopen(path.c_str(), "rb");
    if (fp == nullptr) {
        return out;
    }
    char buf[8192];
    size_t n = 0;
    while ((n = fread(buf, 1, sizeof(buf), fp)) > 0) {
        out.append(buf, n);
    }
    fclose(fp);
    return out;
}

void RunJob(ClientJob &job)
{
    std::lock_guard<std::mutex> guard(g_clientMutex);
    int fd = open(job.capturePath.c_str(), O_RDWR | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
    if (fd < 0) {
        job.code = -1;
        job.output = std::string("open capture file failed: ") + strerror(errno);
        return;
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

    // Client logging defaults to DEBUG on stdout and would mix into the captured command output.
    HdcEmbed::Init(0);  // LOG_OFF
    HdcEmbed::RunClient(job.command, job.listen, job.connectKey);

    fflush(stdout);
    fflush(stderr);
    std::cout.flush();
    std::cerr.flush();
    dup2(savedOut, STDOUT_FILENO);
    dup2(savedErr, STDERR_FILENO);
    close(savedOut);
    close(savedErr);

    job.output = ReadAll(job.capturePath);
    unlink(job.capturePath.c_str());
    job.code = 0;
}

std::string GetString(napi_env env, napi_value value)
{
    size_t len = 0;
    if (napi_get_value_string_utf8(env, value, nullptr, 0, &len) != napi_ok) {
        return "";
    }
    std::string buf(len + 1, '\0');
    size_t copied = 0;
    napi_get_value_string_utf8(env, value, buf.data(), buf.size(), &copied);
    return buf.substr(0, copied);
}
} // namespace

// NAPI: hdcClientAsync(command: string, connectKey: string, serverPort: number, capturePath: string)
//   => Promise<{ code: number, output: string }>
napi_value HdaHdcClientAsync(napi_env env, napi_callback_info info)
{
    size_t argc = 4;
    napi_value argv[4] = {nullptr, nullptr, nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 4) {
        napi_throw_error(env, nullptr, "hdcClientAsync expects (command, connectKey, serverPort, capturePath)");
        return nullptr;
    }
    int32_t port = 0;
    if (napi_get_value_int32(env, argv[2], &port) != napi_ok || port <= 0 || port > 65535) {
        napi_throw_error(env, nullptr, "serverPort must be 1-65535");
        return nullptr;
    }
    auto *job = new ClientJob();
    job->command = GetString(env, argv[0]);
    job->connectKey = GetString(env, argv[1]);
    job->listen = "::ffff:127.0.0.1:" + std::to_string(port);
    job->capturePath = GetString(env, argv[3]);
    if (job->command.empty() || job->capturePath.empty()) {
        delete job;
        napi_throw_error(env, nullptr, "command and capturePath must not be empty");
        return nullptr;
    }

    napi_value promise = nullptr;
    napi_create_promise(env, &job->deferred, &promise);
    napi_value name = nullptr;
    napi_create_string_utf8(env, "hdcClientAsync", NAPI_AUTO_LENGTH, &name);
    napi_create_async_work(env, nullptr, name,
        [](napi_env, void *data) {
            RunJob(*static_cast<ClientJob *>(data));
        },
        [](napi_env env, napi_status, void *data) {
            auto *job = static_cast<ClientJob *>(data);
            napi_value result = nullptr;
            napi_create_object(env, &result);
            napi_value code = nullptr;
            napi_create_int32(env, job->code, &code);
            napi_set_named_property(env, result, "code", code);
            napi_value output = nullptr;
            napi_create_string_utf8(env, job->output.c_str(), job->output.size(), &output);
            napi_set_named_property(env, result, "output", output);
            napi_resolve_deferred(env, job->deferred, result);
            napi_delete_async_work(env, job->work);
            delete job;
        },
        job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}
