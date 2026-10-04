#include "signing_native_api.h"

#include <algorithm>
#include <cctype>
#include <cstdlib>
#include <cstdio>
#include <cstring>
#include <memory>
#include <sstream>
#include <string>
#include <sys/stat.h>
#include <cerrno>
#include <vector>

#include <openssl/bio.h>
#include <openssl/buffer.h>
#include <openssl/ec.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/pkcs12.h>
#include <openssl/x509.h>
#include <openssl/x509v3.h>

namespace {
template<typename T, void (*Fn)(T *)>
using OpenSslPtr = std::unique_ptr<T, decltype(Fn)>;

using EvpPkeyPtr = OpenSslPtr<EVP_PKEY, EVP_PKEY_free>;
using X509Ptr = OpenSslPtr<X509, X509_free>;
using X509ReqPtr = OpenSslPtr<X509_REQ, X509_REQ_free>;
using X509NamePtr = OpenSslPtr<X509_NAME, X509_NAME_free>;
using Pkcs12Ptr = OpenSslPtr<PKCS12, PKCS12_free>;
struct BioDeleter {
    void operator()(BIO *bio) const
    {
        if (bio != nullptr) {
            BIO_free(bio);
        }
    }
};
using BioPtr = std::unique_ptr<BIO, BioDeleter>;

std::string JsonEscape(const std::string &value)
{
    std::string out;
    out.reserve(value.size() + 8);
    for (char c : value) {
        switch (c) {
            case '\\':
                out += "\\\\";
                break;
            case '"':
                out += "\\\"";
                break;
            case '\n':
                out += "\\n";
                break;
            case '\r':
                out += "\\r";
                break;
            case '\t':
                out += "\\t";
                break;
            default:
                out.push_back(c);
                break;
        }
    }
    return out;
}

void WriteOutBuf(const std::string &msg, char *outBuf, size_t outBufLen)
{
    if (outBuf == nullptr || outBufLen == 0) {
        return;
    }
    const size_t copyLen = std::min(msg.size(), outBufLen - 1);
    if (copyLen > 0) {
        memcpy(outBuf, msg.data(), copyLen);
    }
    outBuf[copyLen] = '\0';
}

std::string DrainOpenSslErrors()
{
    BioPtr bio(BIO_new(BIO_s_mem()));
    if (!bio) {
        return "openssl error";
    }
    ERR_print_errors(bio.get());
    BUF_MEM *mem = nullptr;
    BIO_get_mem_ptr(bio.get(), &mem);
    if (mem == nullptr || mem->data == nullptr || mem->length == 0) {
        return "openssl error";
    }
    return std::string(mem->data, mem->length);
}

std::string Trim(const std::string &input)
{
    size_t start = 0;
    while (start < input.size() && std::isspace(static_cast<unsigned char>(input[start])) != 0) {
        ++start;
    }
    size_t end = input.size();
    while (end > start && std::isspace(static_cast<unsigned char>(input[end - 1])) != 0) {
        --end;
    }
    return input.substr(start, end - start);
}

bool ParseSubjectIntoName(const std::string &subject, X509_NAME *name, std::string &err)
{
    if (name == nullptr) {
        err = "subject target missing";
        return false;
    }
    std::vector<std::string> parts;
    if (subject.find('/') != std::string::npos) {
        std::stringstream ss(subject);
        std::string part;
        while (std::getline(ss, part, '/')) {
            part = Trim(part);
            if (!part.empty()) {
                parts.push_back(part);
            }
        }
    } else {
        std::stringstream ss(subject);
        std::string part;
        while (std::getline(ss, part, ',')) {
            part = Trim(part);
            if (!part.empty()) {
                parts.push_back(part);
            }
        }
    }

    for (const std::string &part : parts) {
        const size_t eq = part.find('=');
        if (eq == std::string::npos || eq == 0 || eq == part.size() - 1) {
            err = std::string("invalid subject component: ") + part;
            return false;
        }
        const std::string key = Trim(part.substr(0, eq));
        const std::string value = Trim(part.substr(eq + 1));
        if (X509_NAME_add_entry_by_txt(name, key.c_str(), MBSTRING_ASC,
                                       reinterpret_cast<const unsigned char *>(value.c_str()), -1, -1, 0) != 1) {
            err = std::string("failed to add subject component: ") + key;
            return false;
        }
    }
    return true;
}

bool EnsureDirectoryRecursive(const std::string &dir)
{
    if (dir.empty()) {
        return true;
    }
    std::string current;
    if (dir.front() == '/') {
        current = "/";
    }
    size_t start = dir.front() == '/' ? 1 : 0;
    while (start <= dir.size()) {
        const size_t slash = dir.find('/', start);
        const size_t end = slash == std::string::npos ? dir.size() : slash;
        if (end > start) {
            if (!current.empty() && current.back() != '/') {
                current.push_back('/');
            }
            current.append(dir.substr(start, end - start));
            if (::mkdir(current.c_str(), 0700) != 0 && errno != EEXIST) {
                return false;
            }
            struct stat status = {};
            if (::stat(current.c_str(), &status) != 0 || !S_ISDIR(status.st_mode)) {
                return false;
            }
        }
        if (slash == std::string::npos) {
            break;
        }
        start = slash + 1;
    }
    return true;
}

bool EnsureParentDir(const std::string &path)
{
    const size_t pos = path.find_last_of('/');
    if (pos == std::string::npos || pos == 0) {
        return true;
    }
    return EnsureDirectoryRecursive(path.substr(0, pos));
}

bool WriteBytesToFile(const std::string &path, const unsigned char *data, size_t len, std::string &err)
{
    if (!EnsureParentDir(path)) {
        err = std::string("failed to create parent dir for ") + path;
        return false;
    }
    FILE *fp = fopen(path.c_str(), "wb");
    if (fp == nullptr) {
        err = std::string("failed to open file for write: ") + path;
        return false;
    }
    const size_t written = fwrite(data, 1, len, fp);
    fclose(fp);
    if (written != len) {
        err = std::string("failed to write file: ") + path;
        return false;
    }
    return true;
}

bool ReadAllBytes(const std::string &path, std::vector<unsigned char> &out, std::string &err)
{
    FILE *fp = fopen(path.c_str(), "rb");
    if (fp == nullptr) {
        err = std::string("failed to open file: ") + path;
        return false;
    }
    fseek(fp, 0, SEEK_END);
    long size = ftell(fp);
    rewind(fp);
    if (size < 0) {
        fclose(fp);
        err = std::string("failed to get file size: ") + path;
        return false;
    }
    out.resize(static_cast<size_t>(size));
    const size_t readBytes = fread(out.data(), 1, out.size(), fp);
    fclose(fp);
    if (readBytes != out.size()) {
        err = std::string("failed to read file: ") + path;
        return false;
    }
    return true;
}

EvpPkeyPtr GenerateEcKey(std::string &err)
{
    EVP_PKEY_CTX *ctx = EVP_PKEY_CTX_new_id(EVP_PKEY_EC, nullptr);
    if (ctx == nullptr) {
        err = DrainOpenSslErrors();
        return EvpPkeyPtr(nullptr, EVP_PKEY_free);
    }
    if (EVP_PKEY_keygen_init(ctx) != 1 ||
        EVP_PKEY_CTX_set_ec_paramgen_curve_nid(ctx, NID_secp384r1) != 1 ||
        EVP_PKEY_CTX_set_ec_param_enc(ctx, OPENSSL_EC_NAMED_CURVE) != 1) {
        err = DrainOpenSslErrors();
        EVP_PKEY_CTX_free(ctx);
        return EvpPkeyPtr(nullptr, EVP_PKEY_free);
    }
    EVP_PKEY *pkey = nullptr;
    if (EVP_PKEY_keygen(ctx, &pkey) != 1) {
        err = DrainOpenSslErrors();
        EVP_PKEY_CTX_free(ctx);
        return EvpPkeyPtr(nullptr, EVP_PKEY_free);
    }
    EVP_PKEY_CTX_free(ctx);
    return EvpPkeyPtr(pkey, EVP_PKEY_free);
}

X509Ptr CreateSelfSignedCert(EVP_PKEY *pkey, const std::string &subject, std::string &err)
{
    X509Ptr cert(X509_new(), X509_free);
    if (!cert) {
        err = DrainOpenSslErrors();
        return cert;
    }

    if (X509_set_version(cert.get(), 2) != 1 ||
        ASN1_INTEGER_set(X509_get_serialNumber(cert.get()), 1) != 1 ||
        X509_gmtime_adj(X509_get_notBefore(cert.get()), 0) == nullptr ||
        X509_gmtime_adj(X509_get_notAfter(cert.get()), 60L * 60L * 24L * 365L) == nullptr ||
        X509_set_pubkey(cert.get(), pkey) != 1) {
        err = DrainOpenSslErrors();
        return X509Ptr(nullptr, X509_free);
    }

    X509_NAME *name = X509_get_subject_name(cert.get());
    if (!ParseSubjectIntoName(subject, name, err)) {
        return X509Ptr(nullptr, X509_free);
    }
    if (X509_set_issuer_name(cert.get(), name) != 1 ||
        X509_sign(cert.get(), pkey, EVP_sha256()) <= 0) {
        err = DrainOpenSslErrors();
        return X509Ptr(nullptr, X509_free);
    }
    return cert;
}

bool CreatePkcs12File(EVP_PKEY *pkey, X509 *cert, STACK_OF(X509) *otherCerts, const std::string &alias,
                      const std::string &password, const std::string &path, std::string &err)
{
    Pkcs12Ptr pkcs12(PKCS12_create(password.c_str(), alias.c_str(), pkey, cert, otherCerts, 0, 0, 0, 0, 0), PKCS12_free);
    if (!pkcs12) {
        err = DrainOpenSslErrors();
        return false;
    }
    if (!EnsureParentDir(path)) {
        err = std::string("failed to create parent dir for ") + path;
        return false;
    }
    FILE *fp = fopen(path.c_str(), "wb");
    if (fp == nullptr) {
        err = std::string("failed to open p12 for write: ") + path;
        return false;
    }
    const int ok = i2d_PKCS12_fp(fp, pkcs12.get());
    fclose(fp);
    if (ok != 1) {
        err = DrainOpenSslErrors();
        return false;
    }
    return true;
}

bool LoadPkcs12(const std::string &path, const std::string &password, EVP_PKEY **outPkey, X509 **outCert,
                STACK_OF(X509) **outCa, std::string &err)
{
    FILE *fp = fopen(path.c_str(), "rb");
    if (fp == nullptr) {
        err = std::string("failed to open p12: ") + path;
        return false;
    }
    PKCS12 *raw = d2i_PKCS12_fp(fp, nullptr);
    fclose(fp);
    if (raw == nullptr) {
        err = DrainOpenSslErrors();
        return false;
    }
    Pkcs12Ptr p12(raw, PKCS12_free);
    EVP_PKEY *pkey = nullptr;
    X509 *cert = nullptr;
    STACK_OF(X509) *ca = nullptr;
    if (PKCS12_parse(p12.get(), password.c_str(), &pkey, &cert, &ca) != 1) {
        err = DrainOpenSslErrors();
        return false;
    }
    *outPkey = pkey;
    *outCert = cert;
    *outCa = ca;
    return true;
}

X509Ptr LoadCertificateFile(const std::string &certPath, std::string &err)
{
    BioPtr bio(BIO_new_file(certPath.c_str(), "rb"));
    if (!bio) {
        err = std::string("failed to open cert file: ") + certPath;
        return X509Ptr(nullptr, X509_free);
    }
    X509 *pemCert = PEM_read_bio_X509(bio.get(), nullptr, nullptr, nullptr);
    if (pemCert != nullptr) {
        return X509Ptr(pemCert, X509_free);
    }
    BIO_reset(bio.get());
    X509 *derCert = d2i_X509_bio(bio.get(), nullptr);
    if (derCert != nullptr) {
        return X509Ptr(derCert, X509_free);
    }
    err = DrainOpenSslErrors();
    return X509Ptr(nullptr, X509_free);
}

// AGC .cer downloads are PEM chains whose first entry is not necessarily the leaf.
bool LoadCertificateChainFile(const std::string &certPath, std::vector<X509 *> &out, std::string &err)
{
    BioPtr bio(BIO_new_file(certPath.c_str(), "rb"));
    if (!bio) {
        err = std::string("failed to open cert file: ") + certPath;
        return false;
    }
    X509 *cert = nullptr;
    while ((cert = PEM_read_bio_X509(bio.get(), nullptr, nullptr, nullptr)) != nullptr) {
        out.push_back(cert);
    }
    ERR_clear_error();
    if (out.empty()) {
        X509Ptr der = LoadCertificateFile(certPath, err);
        if (!der) {
            return false;
        }
        out.push_back(der.release());
    }
    return true;
}

std::string BuildJsonResult(std::initializer_list<std::pair<std::string, std::string>> fields)
{
    std::string json = "{";
    bool first = true;
    for (const auto &field : fields) {
        if (!first) {
            json += ",";
        }
        first = false;
        json += "\"";
        json += JsonEscape(field.first);
        json += "\":\"";
        json += JsonEscape(field.second);
        json += "\"";
    }
    json += "}";
    return json;
}
} // namespace

extern "C" int SigningNativeGenerateKeystore(const char *alias, const char *password, const char *subject,
                                              const char *p12Path, char *outBuf, size_t outBufLen)
{
    ERR_clear_error();
    const std::string aliasStr = alias != nullptr ? alias : "hda";
    const std::string passwordStr = password != nullptr ? password : "";
    const std::string subjectStr = subject != nullptr ? subject : "C=CN,O=HDA,OU=Signing,CN=HDA";
    const std::string pathStr = p12Path != nullptr ? p12Path : "";
    std::string err;

    EvpPkeyPtr pkey = GenerateEcKey(err);
    if (!pkey) {
        WriteOutBuf(err, outBuf, outBufLen);
        return -1;
    }
    X509Ptr cert = CreateSelfSignedCert(pkey.get(), subjectStr, err);
    if (!cert) {
        WriteOutBuf(err, outBuf, outBufLen);
        return -1;
    }
    if (!CreatePkcs12File(pkey.get(), cert.get(), nullptr, aliasStr, passwordStr, pathStr, err)) {
        WriteOutBuf(err, outBuf, outBufLen);
        return -1;
    }

    WriteOutBuf(BuildJsonResult({
        {"alias", aliasStr},
        {"subject", subjectStr},
        {"p12Path", pathStr}
    }), outBuf, outBufLen);
    return 0;
}

extern "C" int SigningNativeGenerateCsr(const char *p12Path, const char *password, const char *subject,
                                         const char *csrPath, char *outBuf, size_t outBufLen)
{
    ERR_clear_error();
    const std::string p12PathStr = p12Path != nullptr ? p12Path : "";
    const std::string passwordStr = password != nullptr ? password : "";
    const std::string subjectStr = subject != nullptr ? subject : "C=CN,O=HDA,OU=Signing,CN=HDA";
    const std::string csrPathStr = csrPath != nullptr ? csrPath : "";
    std::string err;

    EVP_PKEY *rawPkey = nullptr;
    X509 *rawCert = nullptr;
    STACK_OF(X509) *rawCa = nullptr;
    if (!LoadPkcs12(p12PathStr, passwordStr, &rawPkey, &rawCert, &rawCa, err)) {
        WriteOutBuf(err, outBuf, outBufLen);
        return -1;
    }
    EvpPkeyPtr pkey(rawPkey, EVP_PKEY_free);
    X509Ptr cert(rawCert, X509_free);
    if (rawCa != nullptr) {
        sk_X509_pop_free(rawCa, X509_free);
    }

    X509ReqPtr req(X509_REQ_new(), X509_REQ_free);
    if (!req) {
        WriteOutBuf(DrainOpenSslErrors(), outBuf, outBufLen);
        return -1;
    }
    if (X509_REQ_set_version(req.get(), 0L) != 1 || X509_REQ_set_pubkey(req.get(), pkey.get()) != 1) {
        WriteOutBuf(DrainOpenSslErrors(), outBuf, outBufLen);
        return -1;
    }

    X509NamePtr name(X509_NAME_new(), X509_NAME_free);
    if (!name || !ParseSubjectIntoName(subjectStr, name.get(), err)) {
        WriteOutBuf(err.empty() ? DrainOpenSslErrors() : err, outBuf, outBufLen);
        return -1;
    }
    if (X509_REQ_set_subject_name(req.get(), name.get()) != 1 ||
        X509_REQ_sign(req.get(), pkey.get(), EVP_sha256()) <= 0) {
        WriteOutBuf(DrainOpenSslErrors(), outBuf, outBufLen);
        return -1;
    }

    BioPtr mem(BIO_new(BIO_s_mem()));
    if (!mem || PEM_write_bio_X509_REQ(mem.get(), req.get()) != 1) {
        WriteOutBuf(DrainOpenSslErrors(), outBuf, outBufLen);
        return -1;
    }
    BUF_MEM *buf = nullptr;
    BIO_get_mem_ptr(mem.get(), &buf);
    if (buf == nullptr || buf->data == nullptr || buf->length == 0) {
        WriteOutBuf("failed to serialize csr", outBuf, outBufLen);
        return -1;
    }
    const std::string csrPem(buf->data, buf->length);
    if (!WriteBytesToFile(csrPathStr, reinterpret_cast<const unsigned char *>(csrPem.data()), csrPem.size(), err)) {
        WriteOutBuf(err, outBuf, outBufLen);
        return -1;
    }

    WriteOutBuf(BuildJsonResult({
        {"csrPath", csrPathStr},
        {"subject", subjectStr},
        {"csrPem", csrPem}
    }), outBuf, outBufLen);
    return 0;
}

extern "C" int SigningNativeImportCertificate(const char *p12Path, const char *password, const char *certPath,
                                               const char *outputP12Path, char *outBuf, size_t outBufLen)
{
    ERR_clear_error();
    const std::string p12PathStr = p12Path != nullptr ? p12Path : "";
    const std::string passwordStr = password != nullptr ? password : "";
    const std::string certPathStr = certPath != nullptr ? certPath : "";
    const std::string outputPathStr = (outputP12Path != nullptr && outputP12Path[0] != '\0') ? outputP12Path : p12PathStr;
    std::string err;

    EVP_PKEY *rawPkey = nullptr;
    X509 *rawOldCert = nullptr;
    STACK_OF(X509) *rawCa = nullptr;
    if (!LoadPkcs12(p12PathStr, passwordStr, &rawPkey, &rawOldCert, &rawCa, err)) {
        WriteOutBuf(err, outBuf, outBufLen);
        return -1;
    }
    EvpPkeyPtr pkey(rawPkey, EVP_PKEY_free);
    X509Ptr oldCert(rawOldCert, X509_free);
    std::vector<X509 *> fileCerts;
    X509Ptr newCert(nullptr, X509_free);
    if (LoadCertificateChainFile(certPathStr, fileCerts, err)) {
        for (X509 *&candidate : fileCerts) {
            if (!newCert && X509_check_private_key(candidate, pkey.get()) == 1) {
                newCert.reset(candidate);
                candidate = nullptr;
            }
        }
        ERR_clear_error();
        if (!newCert) {
            err = "certificate file does not contain a certificate for this private key";
        }
    }
    if (!newCert) {
        for (X509 *c : fileCerts) {
            X509_free(c);
        }
        if (rawCa != nullptr) {
            sk_X509_pop_free(rawCa, X509_free);
        }
        WriteOutBuf(err, outBuf, outBufLen);
        return -1;
    }

    STACK_OF(X509) *chain = rawCa;
    for (X509 *c : fileCerts) {
        if (c == nullptr) {
            continue;
        }
        if (chain == nullptr) {
            chain = sk_X509_new_null();
        }
        if (chain == nullptr || sk_X509_push(chain, c) == 0) {
            X509_free(c);
        }
    }
    if (oldCert) {
        if (chain == nullptr) {
            chain = sk_X509_new_null();
        }
        if (chain != nullptr) {
            X509 *dupCert = X509_dup(oldCert.get());
            if (dupCert != nullptr) {
                sk_X509_push(chain, dupCert);
            }
        }
    }

    // Keep the keystore's alias (PKCS12_parse sets it from friendlyName); signing looks the key up by it.
    std::string alias = "hda";
    if (oldCert) {
        int aliasLen = 0;
        const unsigned char *aliasData = X509_alias_get0(oldCert.get(), &aliasLen);
        if (aliasData != nullptr && aliasLen > 0) {
            alias.assign(reinterpret_cast<const char *>(aliasData), static_cast<size_t>(aliasLen));
        }
    }
    if (!CreatePkcs12File(pkey.get(), newCert.get(), chain, alias, passwordStr, outputPathStr, err)) {
        if (chain != nullptr) {
            sk_X509_pop_free(chain, X509_free);
        }
        WriteOutBuf(err, outBuf, outBufLen);
        return -1;
    }
    if (chain != nullptr) {
        sk_X509_pop_free(chain, X509_free);
    }

    WriteOutBuf(BuildJsonResult({
        {"p12Path", outputPathStr},
        {"certPath", certPathStr}
    }), outBuf, outBufLen);
    return 0;
}
