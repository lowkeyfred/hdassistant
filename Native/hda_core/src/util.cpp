#include "hda/core.h"

#include <cctype>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <dirent.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <openssl/evp.h>
#include <openssl/rand.h>

namespace hda {

std::atomic<bool> g_interrupted{false};

namespace {
LogFn g_infoLogger;
LogFn g_verboseLogger;
} // namespace

void SetLogger(LogFn info, LogFn verbose)
{
    g_infoLogger = std::move(info);
    g_verboseLogger = std::move(verbose);
}

void LogInfo(const std::string &line)
{
    if (g_infoLogger) {
        g_infoLogger(line);
    }
}

void LogVerbose(const std::string &line)
{
    if (g_verboseLogger) {
        g_verboseLogger(line);
    }
}

std::string Trim(const std::string &value)
{
    size_t start = 0;
    size_t end = value.size();
    while (start < end && std::isspace(static_cast<unsigned char>(value[start]))) {
        start++;
    }
    while (end > start && std::isspace(static_cast<unsigned char>(value[end - 1]))) {
        end--;
    }
    return value.substr(start, end - start);
}

std::string ToLower(const std::string &value)
{
    std::string out(value);
    for (char &c : out) {
        c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    }
    return out;
}

std::string RandomHex(size_t byteCount)
{
    static const char kHex[] = "0123456789abcdef";
    std::vector<unsigned char> bytes(byteCount);
    if (RAND_bytes(bytes.data(), static_cast<int>(bytes.size())) != 1) {
        int fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
            ssize_t got = read(fd, bytes.data(), bytes.size());
            (void)got;
            close(fd);
        }
    }
    std::string out;
    out.reserve(byteCount * 2);
    for (unsigned char b : bytes) {
        out.push_back(kHex[(b >> 4) & 0x0f]);
        out.push_back(kHex[b & 0x0f]);
    }
    return out;
}

std::string UrlEncodeComponent(const std::string &value)
{
    static const char kHex[] = "0123456789ABCDEF";
    std::string out;
    out.reserve(value.size() * 3);
    for (unsigned char c : value) {
        if (std::isalnum(c) || c == '-' || c == '_' || c == '.' || c == '!' || c == '~' || c == '*' ||
            c == '\'' || c == '(' || c == ')') {
            out.push_back(static_cast<char>(c));
        } else {
            out.push_back('%');
            out.push_back(kHex[(c >> 4) & 0x0f]);
            out.push_back(kHex[c & 0x0f]);
        }
    }
    return out;
}

std::string FormEncodeComponent(const std::string &value)
{
    std::string encoded = UrlEncodeComponent(value);
    std::string out;
    out.reserve(encoded.size());
    for (size_t i = 0; i < encoded.size(); i++) {
        if (encoded.compare(i, 3, "%20") == 0) {
            out.push_back('+');
            i += 2;
        } else {
            out.push_back(encoded[i]);
        }
    }
    return out;
}

bool ReadFile(const std::string &path, std::string &out, std::string &err)
{
    FILE *fp = fopen(path.c_str(), "rb");
    if (fp == nullptr) {
        err = "open " + path + " failed: " + strerror(errno);
        return false;
    }
    out.clear();
    char buf[65536];
    size_t n = 0;
    while ((n = fread(buf, 1, sizeof(buf), fp)) > 0) {
        out.append(buf, n);
    }
    const bool failed = ferror(fp) != 0;
    fclose(fp);
    if (failed) {
        err = "read " + path + " failed";
        return false;
    }
    return true;
}

bool WriteFile(const std::string &path, const std::string &data, std::string &err, int mode)
{
    const std::string tmp = path + ".tmp";
    int fd = open(tmp.c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, mode);
    if (fd < 0) {
        err = "create " + tmp + " failed: " + strerror(errno);
        return false;
    }
    size_t off = 0;
    while (off < data.size()) {
        ssize_t n = write(fd, data.data() + off, data.size() - off);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            err = "write " + tmp + " failed: " + strerror(errno);
            close(fd);
            unlink(tmp.c_str());
            return false;
        }
        off += static_cast<size_t>(n);
    }
    if (close(fd) != 0 || rename(tmp.c_str(), path.c_str()) != 0) {
        err = "finalize " + path + " failed: " + strerror(errno);
        unlink(tmp.c_str());
        return false;
    }
    return true;
}

bool Sha256File(const std::string &path, std::string &hexOut, std::string &err)
{
    FILE *fp = fopen(path.c_str(), "rb");
    if (fp == nullptr) {
        err = "open " + path + " failed: " + strerror(errno);
        return false;
    }
    EVP_MD_CTX *ctx = EVP_MD_CTX_new();
    if (ctx == nullptr || EVP_DigestInit_ex(ctx, EVP_sha256(), nullptr) != 1) {
        EVP_MD_CTX_free(ctx);
        fclose(fp);
        err = "sha256 init failed";
        return false;
    }
    char buf[65536];
    size_t n = 0;
    while ((n = fread(buf, 1, sizeof(buf), fp)) > 0) {
        EVP_DigestUpdate(ctx, buf, n);
    }
    fclose(fp);
    unsigned char digest[EVP_MAX_MD_SIZE];
    unsigned int len = 0;
    EVP_DigestFinal_ex(ctx, digest, &len);
    EVP_MD_CTX_free(ctx);
    static const char kHex[] = "0123456789abcdef";
    hexOut.clear();
    for (unsigned int i = 0; i < len; i++) {
        hexOut.push_back(kHex[(digest[i] >> 4) & 0x0f]);
        hexOut.push_back(kHex[digest[i] & 0x0f]);
    }
    return true;
}

bool MakeDirs(const std::string &path, int mode)
{
    if (path.empty()) {
        return false;
    }
    std::string current;
    size_t pos = 0;
    while (pos <= path.size()) {
        size_t next = path.find('/', pos);
        if (next == std::string::npos) {
            next = path.size();
        }
        current = path.substr(0, next);
        if (!current.empty() && mkdir(current.c_str(), mode) != 0 && errno != EEXIST) {
            return false;
        }
        pos = next + 1;
    }
    struct stat st {};
    return stat(path.c_str(), &st) == 0 && S_ISDIR(st.st_mode);
}

bool MakeTempDir(const std::string &parent, const std::string &prefix, std::string &out, std::string &err)
{
    if (!MakeDirs(parent)) {
        err = "create " + parent + " failed: " + strerror(errno);
        return false;
    }
    std::string templ = parent + "/" + prefix + "XXXXXX";
    std::vector<char> buf(templ.begin(), templ.end());
    buf.push_back('\0');
    if (mkdtemp(buf.data()) == nullptr) {
        err = "mkdtemp in " + parent + " failed: " + strerror(errno);
        return false;
    }
    out = buf.data();
    chmod(out.c_str(), 0700);
    return true;
}

void RemoveTree(const std::string &path)
{
    struct stat st {};
    if (lstat(path.c_str(), &st) != 0) {
        return;
    }
    if (S_ISDIR(st.st_mode)) {
        DIR *dir = opendir(path.c_str());
        if (dir != nullptr) {
            struct dirent *entry = nullptr;
            while ((entry = readdir(dir)) != nullptr) {
                if (strcmp(entry->d_name, ".") == 0 || strcmp(entry->d_name, "..") == 0) {
                    continue;
                }
                RemoveTree(path + "/" + entry->d_name);
            }
            closedir(dir);
        }
        rmdir(path.c_str());
    } else {
        unlink(path.c_str());
    }
}

bool FileExists(const std::string &path)
{
    struct stat st {};
    return stat(path.c_str(), &st) == 0;
}

} // namespace hda
