// DevEco account login: local callback server -> tempToken -> JWT -> accessToken.
// Mirrors entry/src/main/ets/services/auth/{DevEcoAuthService,LocalCallbackServer}.ets.
#include "hda/core.h"

#include <arpa/inet.h>
#include <cerrno>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

#include "json_util.h"

namespace hda {
namespace {

const char *kAuthBase = "https://cn.devecostudio.huawei.com";
const char *kUserAgent = "Dart/3.7 (dart:io)";
const char *kAppId = "1007";
const char *kVersion = "0.0.0";
const size_t kMaxRequestBytes = 65536;
const size_t kMaxTokenLength = 4096;
const int kPortAttempts = 20;

const char *kSuccessPage =
    "HTTP/1.1 200 OK\r\n"
    "Content-Type: text/html; charset=utf-8\r\n"
    "Connection: close\r\n"
    "\r\n"
    "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>HDA Auth</title></head><body>"
    "<div style=\"font-family: HarmonyOS Sans, sans-serif; padding: 32px; text-align: center;\">"
    "<h2>登录信息已接收</h2><p>可以关闭此页面并返回终端。</p>"
    "</div></body></html>";

const char *kWaitingPage =
    "HTTP/1.1 200 OK\r\n"
    "Content-Type: text/html; charset=utf-8\r\n"
    "Connection: close\r\n"
    "\r\n"
    "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>HDA Auth</title></head><body>"
    "<div style=\"font-family: HarmonyOS Sans, sans-serif; padding: 32px; text-align: center;\">"
    "<h2>等待认证回调</h2><p>请在浏览器中完成登录。</p>"
    "<script>setTimeout(function(){ location.reload(); }, 2000);</script>"
    "</div></body></html>";

std::string ExtractParam(const std::string &source, const std::string &name)
{
    const std::string search = name + "=";
    size_t start = source.find(search);
    if (start == std::string::npos) {
        return "";
    }
    start += search.size();
    size_t end = source.find('&', start);
    if (end == std::string::npos) {
        end = source.find(' ', start);
    }
    if (end == std::string::npos) {
        end = source.find('\r', start);
    }
    if (end == std::string::npos) {
        end = source.size();
    }
    return source.substr(start, end - start);
}

void SplitRequest(const std::string &req, std::string &method, std::string &target, std::string &body,
                  size_t &headerEnd)
{
    const std::string firstLine = req.substr(0, req.find("\r\n"));
    size_t sp1 = firstLine.find(' ');
    size_t sp2 = sp1 == std::string::npos ? std::string::npos : firstLine.find(' ', sp1 + 1);
    method = sp1 == std::string::npos ? firstLine : firstLine.substr(0, sp1);
    target = sp1 == std::string::npos ? "" : firstLine.substr(sp1 + 1, sp2 == std::string::npos ? std::string::npos
                                                                                             : sp2 - sp1 - 1);
    headerEnd = req.find("\r\n\r\n");
    body = headerEnd == std::string::npos ? "" : req.substr(headerEnd + 4);
}

size_t ContentLength(const std::string &req, size_t headerEnd)
{
    size_t pos = req.find("\r\n");
    while (pos != std::string::npos && pos < headerEnd) {
        size_t end = req.find("\r\n", pos + 2);
        const std::string line = req.substr(pos + 2, end - pos - 2);
        size_t colon = line.find(':');
        if (colon != std::string::npos && ToLower(Trim(line.substr(0, colon))) == "content-length") {
            return static_cast<size_t>(atol(Trim(line.substr(colon + 1)).c_str()));
        }
        pos = end;
    }
    return 0;
}

bool RequestComplete(const std::string &req)
{
    size_t headerEnd = req.find("\r\n\r\n");
    if (headerEnd == std::string::npos) {
        return false;
    }
    return req.size() - (headerEnd + 4) >= ContentLength(req, headerEnd);
}

// Same acceptance rules as LocalCallbackServer.isValidCallbackRequest: only POST /callback,
// and a supplied state/code must match the pending login code.
bool IsValidCallback(const std::string &req, const std::string &expectedState)
{
    std::string method;
    std::string target;
    std::string body;
    size_t headerEnd = 0;
    SplitRequest(req, method, target, body, headerEnd);
    if (target != "/callback" && target.compare(0, 10, "/callback?") != 0) {
        return false;
    }
    if (method != "POST") {
        return false;
    }
    std::string supplied = ExtractParam(target, "state");
    if (supplied.empty()) {
        supplied = ExtractParam(target, "code");
    }
    if (supplied.empty()) {
        supplied = ExtractParam(body, "state");
    }
    if (supplied.empty()) {
        supplied = ExtractParam(body, "code");
    }
    if (!supplied.empty() && supplied != expectedState) {
        LogInfo("callback rejected: state does not match the pending login");
        return false;
    }
    return !expectedState.empty();
}

std::string ExtractToken(const std::string &source)
{
    static const char *kKeys[] = {"tempToken", "token", "hwid_account", "access_token"};
    for (const char *key : kKeys) {
        std::string token = ExtractParam(source, key);
        if (!token.empty()) {
            if (token.size() > kMaxTokenLength || token.find_first_of("\r\n") != std::string::npos) {
                return "";
            }
            return token;
        }
    }
    return "";
}

std::string ExtractTokenFromRequest(const std::string &req)
{
    std::string method;
    std::string target;
    std::string body;
    size_t headerEnd = 0;
    SplitRequest(req, method, target, body, headerEnd);
    return ExtractToken(method == "POST" && headerEnd != std::string::npos ? body : target);
}

int ListenLoopback(int firstPort, int &actualPort, std::string &err)
{
    for (int port = firstPort; port < firstPort + kPortAttempts; port++) {
        int fd = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
        if (fd < 0) {
            err = std::string("socket failed: ") + strerror(errno);
            return -1;
        }
        int one = 1;
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
        struct sockaddr_in addr {};
        addr.sin_family = AF_INET;
        addr.sin_port = htons(static_cast<uint16_t>(port));
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        if (bind(fd, reinterpret_cast<struct sockaddr *>(&addr), sizeof(addr)) == 0 && listen(fd, 8) == 0) {
            actualPort = port;
            return fd;
        }
        LogVerbose("callback port " + std::to_string(port) + " unavailable: " + strerror(errno));
        close(fd);
    }
    err = "no free callback port in " + std::to_string(firstPort) + "-" + std::to_string(firstPort + kPortAttempts - 1);
    return -1;
}

// Reads one HTTP request from a callback client; returns the token when accepted.
std::string ServeClient(int client, const std::string &expectedState)
{
    struct timeval tv {5, 0};
    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    std::string req;
    char buf[4096];
    while (req.size() < kMaxRequestBytes && !RequestComplete(req)) {
        ssize_t n = recv(client, buf, sizeof(buf), 0);
        if (n <= 0) {
            break;
        }
        req.append(buf, static_cast<size_t>(n));
    }
    std::string token;
    if (req.size() < kMaxRequestBytes && IsValidCallback(req, expectedState)) {
        token = ExtractTokenFromRequest(req);
    }
    const std::string firstLine = req.substr(0, req.find("\r\n"));
    LogVerbose("callback request: " + firstLine.substr(0, firstLine.find('?')) + (token.empty() ? "" : " (token)"));
    const char *page = token.empty() ? kWaitingPage : kSuccessPage;
    send(client, page, strlen(page), MSG_NOSIGNAL);
    return token;
}

std::string TokenFromManualInput(const std::string &line)
{
    std::string input = Trim(line);
    std::string token = ExtractToken(input);
    if (token.empty() && input.size() > 32 && input.find_first_of(" \t&=?") == std::string::npos) {
        token = input;
    }
    return token;
}

bool HttpGetJson(const std::string &url, const HttpHeaders &headers, HttpResponse &resp, std::string &err)
{
    HttpRequest req;
    req.url = url;
    req.headers = headers;
    return HttpSend(req, resp, err);
}

bool ExchangeJwt(const std::string &jwt, bool refresh, DevEcoSession &session, std::string &err)
{
    HttpHeaders base = {{"user-agent", kUserAgent}, {"content-type", "application/json; charset=utf-8"}};
    HttpResponse resp;
    HttpHeaders jwtHeaders = base;
    jwtHeaders.emplace_back("jwttoken", jwt);
    jwtHeaders.emplace_back("refresh", refresh ? "true" : "false");
    if (!HttpGetJson(std::string(kAuthBase) + "/authrouter/auth/api/jwToken/check", jwtHeaders, resp, err)) {
        return false;
    }
    if (resp.status != 200) {
        err = "JWT exchange failed: HTTP " + std::to_string(resp.status);
        return false;
    }
    Json body;
    if (!ParseJson(resp.body, body) || !body.is_object()) {
        err = "JWT exchange response is not JSON: " + Compact(resp.body);
        return false;
    }
    auto status = body.find("status");
    auto userInfo = body.find("userInfo");
    if (status == body.end() || !status->is_boolean() || !status->get<bool>() || userInfo == body.end() ||
        !userInfo->is_object()) {
        err = "JWT exchange response is invalid";
        return false;
    }
    session.userId = JsonStr(*userInfo, "userId");
    session.accessToken = JsonStr(*userInfo, "accessToken");
    session.nickName = JsonStr(*userInfo, "nickName");
    if (session.nickName.empty()) {
        session.nickName = session.userId;
    }
    session.teamId = session.userId;
    session.jwtToken = jwt;
    if (session.userId.empty() || session.accessToken.empty()) {
        err = "JWT exchange response is missing userId/accessToken";
        return false;
    }
    return true;
}

} // namespace

bool DevEcoExchangeTempToken(const std::string &tempToken, DevEcoSession &session, std::string &err)
{
    HttpHeaders base = {{"user-agent", kUserAgent}, {"content-type", "application/json; charset=utf-8"}};

    HttpResponse resp;
    const std::string jwtUrl = std::string(kAuthBase) + "/authrouter/auth/api/temptoken/check?site=CN&tempToken=" +
                               UrlEncodeComponent(tempToken) + "&appid=" + kAppId + "&version=" + kVersion;
    if (!HttpGetJson(jwtUrl, base, resp, err)) {
        return false;
    }
    if (resp.status != 200) {
        err = "tempToken exchange failed: HTTP " + std::to_string(resp.status);
        return false;
    }
    const std::string jwt = Trim(resp.body);
    if (jwt.empty() || jwt.find_first_of("\r\n") != std::string::npos) {
        err = "tempToken exchange returned an empty or invalid JWT";
        return false;
    }
    return ExchangeJwt(jwt, false, session, err);
}

bool DevEcoRefreshFromJwt(const std::string &jwt, DevEcoSession &session, std::string &err)
{
    // refresh=false returns the session's existing (possibly expired) access token;
    // refresh=true issues a new one (verified against the AGC device list: 401 vs 200).
    return ExchangeJwt(jwt, true, session, err);
}

bool DevEcoLogin(const LoginOptions &options, DevEcoSession &session, std::string &err)
{
    int port = 0;
    const int listenFd = ListenLoopback(options.port, port, err);
    if (listenFd < 0) {
        return false;
    }
    const std::string code = RandomHex(32);
    const std::string loginUrl = std::string(kAuthBase) + "/console/DevEcoIDE/apply?port=" + std::to_string(port) +
                                 "&appid=" + kAppId + "&code=" + code;
    LogVerbose("callback server listening on http://localhost:" + std::to_string(port) + "/callback");
    if (options.openLoginUrl) {
        options.openLoginUrl(loginUrl);
    }

    const bool readStdin = options.allowManualInput && isatty(STDIN_FILENO) == 1;
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(options.timeoutMs);
    std::string tempToken;
    std::string stdinLine;
    while (tempToken.empty()) {
        if (g_interrupted.load()) {
            err = "interrupted";
            break;
        }
        if (std::chrono::steady_clock::now() >= deadline) {
            err = "login timed out";
            break;
        }
        struct pollfd fds[2] = {{listenFd, POLLIN, 0}, {STDIN_FILENO, POLLIN, 0}};
        const int rc = poll(fds, readStdin ? 2 : 1, 500);
        if (rc <= 0) {
            continue;
        }
        if ((fds[0].revents & POLLIN) != 0) {
            int client = accept(listenFd, nullptr, nullptr);
            if (client >= 0) {
                tempToken = ServeClient(client, code);
                close(client);
            }
        }
        if (tempToken.empty() && readStdin && (fds[1].revents & POLLIN) != 0) {
            char buf[4096];
            ssize_t n = read(STDIN_FILENO, buf, sizeof(buf));
            if (n > 0) {
                stdinLine.append(buf, static_cast<size_t>(n));
                size_t nl = stdinLine.find('\n');
                if (nl != std::string::npos) {
                    tempToken = TokenFromManualInput(stdinLine.substr(0, nl));
                    if (tempToken.empty()) {
                        LogInfo("未识别到 tempToken，请粘贴包含 tempToken= 的内容");
                    }
                    stdinLine.clear();
                }
            }
        }
    }
    close(listenFd);
    if (tempToken.empty()) {
        return false;
    }
    LogVerbose("temp token received. length=" + std::to_string(tempToken.size()));
    return DevEcoExchangeTempToken(tempToken, session, err);
}

} // namespace hda
