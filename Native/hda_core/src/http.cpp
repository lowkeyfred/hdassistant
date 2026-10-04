// Minimal HTTP/1.1 client over OpenSSL (Connection: close, identity encoding, optional redirects).
#include "hda/core.h"

#include <cerrno>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <mutex>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

#include <openssl/err.h>
#include <openssl/ssl.h>
#include <openssl/x509v3.h>

namespace hda {
namespace {

struct ParsedUrl {
    bool tls = true;
    std::string host;
    int port = 443;
    std::string target = "/";
};

bool ParseUrl(const std::string &url, ParsedUrl &out, std::string &err)
{
    size_t rest = 0;
    if (url.compare(0, 8, "https://") == 0) {
        out.tls = true;
        out.port = 443;
        rest = 8;
    } else if (url.compare(0, 7, "http://") == 0) {
        out.tls = false;
        out.port = 80;
        rest = 7;
    } else {
        err = "unsupported url: " + url;
        return false;
    }
    size_t hostEnd = url.find_first_of("/?#", rest);
    std::string authority = url.substr(rest, hostEnd == std::string::npos ? std::string::npos : hostEnd - rest);
    size_t at = authority.rfind('@');
    if (at != std::string::npos) {
        authority = authority.substr(at + 1);
    }
    size_t colon = authority.rfind(':');
    if (colon != std::string::npos && authority.find(']') == std::string::npos) {
        out.port = atoi(authority.c_str() + colon + 1);
        authority = authority.substr(0, colon);
    }
    out.host = authority;
    if (out.host.empty() || out.port <= 0 || out.port > 65535) {
        err = "invalid url host: " + url;
        return false;
    }
    if (hostEnd == std::string::npos) {
        out.target = "/";
    } else {
        out.target = url.substr(hostEnd);
        size_t hash = out.target.find('#');
        if (hash != std::string::npos) {
            out.target = out.target.substr(0, hash);
        }
        if (out.target.empty() || out.target[0] != '/') {
            out.target = "/" + out.target;
        }
    }
    return true;
}

std::string OpenSslError()
{
    std::string out;
    unsigned long code = 0;
    while ((code = ERR_get_error()) != 0) {
        char buf[256];
        ERR_error_string_n(code, buf, sizeof(buf));
        if (!out.empty()) {
            out += "; ";
        }
        out += buf;
    }
    return out.empty() ? std::string("unknown tls error") : out;
}

bool InsecureTls()
{
    const char *v = getenv("HDA_INSECURE_TLS");
    return v != nullptr && strcmp(v, "1") == 0;
}

SSL_CTX *GetSslCtx(std::string &err)
{
    static std::once_flag once;
    static SSL_CTX *ctx = nullptr;
    static std::string initErr;
    std::call_once(once, []() {
        SSL_CTX *c = SSL_CTX_new(TLS_client_method());
        if (c == nullptr) {
            initErr = "SSL_CTX_new failed: " + OpenSslError();
            return;
        }
        SSL_CTX_set_min_proto_version(c, TLS1_2_VERSION);
#ifdef SSL_OP_IGNORE_UNEXPECTED_EOF
        SSL_CTX_set_options(c, SSL_OP_IGNORE_UNEXPECTED_EOF);
#endif
        int loaded = 0;
        const char *envFile = getenv("HDA_CA_FILE");
        if (envFile != nullptr && *envFile != '\0' &&
            SSL_CTX_load_verify_locations(c, envFile, nullptr) == 1) {
            loaded++;
        }
        // System CA stores are read-only but readable from the terminal sandbox.
        static const char *kCaDirs[] = {"/etc/security/certificates", "/system/etc/security/certificates"};
        for (const char *dir : kCaDirs) {
            if (FileExists(dir) && SSL_CTX_load_verify_locations(c, nullptr, dir) == 1) {
                loaded++;
            }
        }
        static const char *kCaFiles[] = {"/etc/ssl/certs/cacert.pem", "/etc/ssl/certs/ca-certificates.crt"};
        for (const char *file : kCaFiles) {
            if (FileExists(file) && SSL_CTX_load_verify_locations(c, file, nullptr) == 1) {
                loaded++;
            }
        }
        ERR_clear_error();
        if (InsecureTls()) {
            SSL_CTX_set_verify(c, SSL_VERIFY_NONE, nullptr);
        } else if (loaded == 0) {
            initErr = "no CA certificates found (set HDA_CA_FILE)";
            SSL_CTX_free(c);
            return;
        } else {
            SSL_CTX_set_verify(c, SSL_VERIFY_PEER, nullptr);
        }
        ctx = c;
    });
    if (ctx == nullptr) {
        err = initErr;
    }
    return ctx;
}

class Connection {
public:
    ~Connection()
    {
        if (ssl_ != nullptr) {
            SSL_shutdown(ssl_);
            SSL_free(ssl_);
        }
        if (fd_ >= 0) {
            close(fd_);
        }
    }

    bool Open(const ParsedUrl &url, int timeoutMs, std::string &err)
    {
        struct addrinfo hints {};
        hints.ai_family = AF_UNSPEC;
        hints.ai_socktype = SOCK_STREAM;
        struct addrinfo *res = nullptr;
        const std::string port = std::to_string(url.port);
        int gai = getaddrinfo(url.host.c_str(), port.c_str(), &hints, &res);
        if (gai != 0 || res == nullptr) {
            err = "resolve " + url.host + " failed: " + gai_strerror(gai);
            return false;
        }
        std::string lastErr = "connect failed";
        for (struct addrinfo *ai = res; ai != nullptr; ai = ai->ai_next) {
            int fd = socket(ai->ai_family, ai->ai_socktype | SOCK_CLOEXEC, ai->ai_protocol);
            if (fd < 0) {
                continue;
            }
            const int flags = fcntl(fd, F_GETFL, 0);
            fcntl(fd, F_SETFL, flags | O_NONBLOCK);
            int rc = connect(fd, ai->ai_addr, ai->ai_addrlen);
            if (rc != 0 && errno == EINPROGRESS) {
                struct pollfd pfd {fd, POLLOUT, 0};
                const int polled = poll(&pfd, 1, timeoutMs);
                if (polled == 1) {
                    int soErr = 0;
                    socklen_t len = sizeof(soErr);
                    getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len);
                    rc = soErr == 0 ? 0 : -1;
                    errno = soErr;
                } else {
                    if (polled == 0) {
                        errno = ETIMEDOUT;
                    }
                    rc = -1;
                }
            }
            if (rc == 0) {
                fcntl(fd, F_SETFL, flags);
                struct timeval tv {};
                tv.tv_sec = timeoutMs / 1000;
                tv.tv_usec = (timeoutMs % 1000) * 1000;
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
                setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
                fd_ = fd;
                break;
            }
            lastErr = std::string("connect ") + url.host + " failed: " + strerror(errno);
            close(fd);
        }
        freeaddrinfo(res);
        if (fd_ < 0) {
            err = lastErr;
            return false;
        }
        if (!url.tls) {
            return true;
        }
        SSL_CTX *ctx = GetSslCtx(err);
        if (ctx == nullptr) {
            return false;
        }
        ssl_ = SSL_new(ctx);
        if (ssl_ == nullptr) {
            err = "SSL_new failed: " + OpenSslError();
            return false;
        }
        SSL_set_fd(ssl_, fd_);
        SSL_set_tlsext_host_name(ssl_, url.host.c_str());
        if (!InsecureTls()) {
            SSL_set1_host(ssl_, url.host.c_str());
        }
        if (SSL_connect(ssl_) != 1) {
            const long verify = SSL_get_verify_result(ssl_);
            err = "TLS handshake with " + url.host + " failed: " + OpenSslError();
            if (verify != X509_V_OK) {
                err += std::string(" (verify: ") + X509_verify_cert_error_string(verify) + ")";
            }
            return false;
        }
        return true;
    }

    bool WriteAll(const std::string &data, std::string &err)
    {
        size_t off = 0;
        while (off < data.size()) {
            int n = 0;
            if (ssl_ != nullptr) {
                n = SSL_write(ssl_, data.data() + off, static_cast<int>(data.size() - off));
            } else {
                n = static_cast<int>(send(fd_, data.data() + off, data.size() - off, MSG_NOSIGNAL));
            }
            if (n <= 0) {
                if (ssl_ == nullptr && errno == EINTR && !g_interrupted.load()) {
                    continue;
                }
                err = "send failed";
                return false;
            }
            off += static_cast<size_t>(n);
        }
        return true;
    }

    // >0 bytes read, 0 EOF, -1 error.
    int Read(char *buf, int len, std::string &err)
    {
        while (true) {
            if (g_interrupted.load()) {
                err = "interrupted";
                return -1;
            }
            if (ssl_ != nullptr) {
                int n = SSL_read(ssl_, buf, len);
                if (n > 0) {
                    return n;
                }
                const int code = SSL_get_error(ssl_, n);
                if (code == SSL_ERROR_ZERO_RETURN) {
                    return 0;
                }
                if (code == SSL_ERROR_SYSCALL && errno == 0) {
                    return 0;
                }
                if (code == SSL_ERROR_SYSCALL && errno == EINTR) {
                    continue;
                }
                err = (code == SSL_ERROR_SYSCALL && (errno == EAGAIN || errno == EWOULDBLOCK))
                    ? std::string("read timeout") : "TLS read failed: " + OpenSslError();
                return -1;
            }
            ssize_t n = recv(fd_, buf, static_cast<size_t>(len), 0);
            if (n >= 0) {
                return static_cast<int>(n);
            }
            if (errno == EINTR) {
                continue;
            }
            err = (errno == EAGAIN || errno == EWOULDBLOCK) ? std::string("read timeout")
                                                            : std::string("recv failed: ") + strerror(errno);
            return -1;
        }
    }

private:
    int fd_ = -1;
    SSL *ssl_ = nullptr;
};

bool IEquals(const std::string &a, const std::string &b)
{
    return ToLower(a) == ToLower(b);
}

// Returns true when the chunked body is complete; decoded data goes to out.
bool DecodeChunked(const std::string &in, std::string &out, bool &malformed)
{
    out.clear();
    malformed = false;
    size_t pos = 0;
    while (true) {
        size_t lineEnd = in.find("\r\n", pos);
        if (lineEnd == std::string::npos) {
            return false;
        }
        std::string sizeLine = in.substr(pos, lineEnd - pos);
        size_t semi = sizeLine.find(';');
        if (semi != std::string::npos) {
            sizeLine = sizeLine.substr(0, semi);
        }
        sizeLine = Trim(sizeLine);
        if (sizeLine.empty()) {
            malformed = true;
            return false;
        }
        char *endPtr = nullptr;
        const unsigned long long size = strtoull(sizeLine.c_str(), &endPtr, 16);
        if (endPtr == nullptr || *endPtr != '\0') {
            malformed = true;
            return false;
        }
        pos = lineEnd + 2;
        if (size == 0) {
            // Trailers end with an empty line.
            return in.find("\r\n", pos) != std::string::npos &&
                   (in.compare(pos, 2, "\r\n") == 0 || in.find("\r\n\r\n", pos) != std::string::npos);
        }
        if (in.size() < pos + size + 2) {
            return false;
        }
        out.append(in, pos, static_cast<size_t>(size));
        pos += static_cast<size_t>(size) + 2;
    }
}

std::string ResolveLocation(const ParsedUrl &base, const std::string &location)
{
    if (location.compare(0, 8, "https://") == 0 || location.compare(0, 7, "http://") == 0) {
        return location;
    }
    const std::string scheme = base.tls ? "https:" : "http:";
    if (location.compare(0, 2, "//") == 0) {
        return scheme + location;
    }
    const bool defaultPort = (base.tls && base.port == 443) || (!base.tls && base.port == 80);
    std::string origin = scheme + "//" + base.host + (defaultPort ? "" : ":" + std::to_string(base.port));
    if (!location.empty() && location[0] == '/') {
        return origin + location;
    }
    std::string dir = base.target.substr(0, base.target.find('?'));
    dir = dir.substr(0, dir.rfind('/') + 1);
    return origin + dir + location;
}

bool SendOnce(const HttpRequest &request, const ParsedUrl &url, HttpResponse &response, std::string &err)
{
    Connection conn;
    if (!conn.Open(url, request.timeoutMs, err)) {
        return false;
    }
    const bool defaultPort = (url.tls && url.port == 443) || (!url.tls && url.port == 80);
    std::string head = request.method + " " + url.target + " HTTP/1.1\r\n";
    head += "Host: " + url.host + (defaultPort ? "" : ":" + std::to_string(url.port)) + "\r\n";
    for (const auto &h : request.headers) {
        if (IEquals(h.first, "host") || IEquals(h.first, "content-length") || IEquals(h.first, "connection") ||
            IEquals(h.first, "accept-encoding")) {
            continue;
        }
        head += h.first + ": " + h.second + "\r\n";
    }
    head += "Accept-Encoding: identity\r\nConnection: close\r\n";
    if (!request.body.empty() || request.method != "GET") {
        head += "Content-Length: " + std::to_string(request.body.size()) + "\r\n";
    }
    head += "\r\n";
    if (!conn.WriteAll(head, err) || (!request.body.empty() && !conn.WriteAll(request.body, err))) {
        return false;
    }

    std::string raw;
    size_t headerEnd = std::string::npos;
    long long contentLength = -1;
    bool chunked = false;
    bool complete = false;
    char buf[65536];
    while (!complete) {
        const int n = conn.Read(buf, sizeof(buf), err);
        if (n < 0) {
            return false;
        }
        if (n == 0) {
            break;
        }
        raw.append(buf, static_cast<size_t>(n));
        if (raw.size() > request.maxBodyBytes + 65536) {
            err = "response too large";
            return false;
        }
        if (headerEnd == std::string::npos) {
            headerEnd = raw.find("\r\n\r\n");
            if (headerEnd == std::string::npos) {
                continue;
            }
            size_t lineEnd = raw.find("\r\n");
            const std::string statusLine = raw.substr(0, lineEnd);
            size_t sp = statusLine.find(' ');
            response.status = sp == std::string::npos ? 0 : atoi(statusLine.c_str() + sp + 1);
            response.headers.clear();
            size_t pos = lineEnd + 2;
            while (pos < headerEnd) {
                size_t end = raw.find("\r\n", pos);
                const std::string line = raw.substr(pos, end - pos);
                size_t colon = line.find(':');
                if (colon != std::string::npos) {
                    response.headers.emplace_back(Trim(line.substr(0, colon)), Trim(line.substr(colon + 1)));
                }
                pos = end + 2;
            }
            const std::string te = ToLower(response.Header("transfer-encoding"));
            chunked = te.find("chunked") != std::string::npos;
            const std::string cl = response.Header("content-length");
            if (!chunked && !cl.empty()) {
                contentLength = atoll(cl.c_str());
            }
            if (request.method == "HEAD" || response.status == 204 || response.status == 304) {
                contentLength = 0;
            }
        }
        const size_t bodyBytes = raw.size() - (headerEnd + 4);
        if (contentLength >= 0 && bodyBytes >= static_cast<size_t>(contentLength)) {
            complete = true;
        } else if (chunked && raw.size() >= 5 && raw.compare(raw.size() - 4, 4, "\r\n\r\n") == 0) {
            std::string decoded;
            bool malformed = false;
            complete = DecodeChunked(raw.substr(headerEnd + 4), decoded, malformed);
        }
    }
    if (headerEnd == std::string::npos) {
        err = "connection closed before response headers";
        return false;
    }
    std::string body = raw.substr(headerEnd + 4);
    if (chunked) {
        std::string decoded;
        bool malformed = false;
        if (!DecodeChunked(body, decoded, malformed)) {
            err = malformed ? "malformed chunked response" : "truncated chunked response";
            return false;
        }
        body.swap(decoded);
    } else if (contentLength >= 0) {
        if (body.size() < static_cast<size_t>(contentLength)) {
            err = "truncated response body";
            return false;
        }
        body.resize(static_cast<size_t>(contentLength));
    }
    if (body.size() > request.maxBodyBytes) {
        err = "response too large";
        return false;
    }
    response.body.swap(body);
    return true;
}

} // namespace

std::string HttpResponse::Header(const std::string &name) const
{
    for (const auto &h : headers) {
        if (IEquals(h.first, name)) {
            return h.second;
        }
    }
    return "";
}

bool HttpSend(const HttpRequest &request, HttpResponse &response, std::string &err)
{
    HttpRequest current = request;
    for (int hop = 0;; hop++) {
        ParsedUrl url;
        if (!ParseUrl(current.url, url, err)) {
            return false;
        }
        response = HttpResponse();
        if (!SendOnce(current, url, response, err)) {
            err = current.method + " " + url.host + url.target.substr(0, url.target.find('?')) + ": " + err;
            return false;
        }
        LogVerbose(current.method + (url.tls ? " https://" : " http://") + url.host + url.target.substr(0, url.target.find('?')) + " -> " +
                   std::to_string(response.status));
        response.finalUrl = current.url;
        const int s = response.status;
        const bool redirect = s == 301 || s == 302 || s == 303 || s == 307 || s == 308;
        if (!redirect || hop >= current.maxRedirects) {
            return true;
        }
        const std::string location = response.Header("location");
        if (location.empty()) {
            return true;
        }
        current.url = ResolveLocation(url, location);
        if (s == 303 || ((s == 301 || s == 302) && current.method != "GET")) {
            current.method = "GET";
            current.body.clear();
        }
    }
}

bool HttpDownload(const std::string &url, const std::string &outPath, size_t maxBytes, std::string &err)
{
    HttpRequest request;
    request.url = url;
    request.maxRedirects = 8;
    request.maxBodyBytes = maxBytes;
    request.timeoutMs = 120000;
    request.headers.emplace_back("User-Agent", "hda-cli");
    HttpResponse response;
    if (!HttpSend(request, response, err)) {
        return false;
    }
    if (response.status != 200) {
        err = "download failed: HTTP " + std::to_string(response.status) + " (" + url + ")";
        return false;
    }
    if (response.body.empty()) {
        err = "download failed: empty body (" + url + ")";
        return false;
    }
    return WriteFile(outPath, response.body, err, 0600);
}

} // namespace hda
