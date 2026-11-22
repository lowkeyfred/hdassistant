#include "hapsigntool_cpp_bridge.h"
#include "hap_signer_block_utils.h"

#include <cstdio>
#include <cstring>
#include <fstream>
#include <iostream>
#include <mutex>
#include <sstream>
#include <string>
#include <vector>

#include "options.h"
#include "param_constants.h"
#include "sign_tool_service_impl.h"

namespace {
std::mutex g_signMutex;

std::string SafeArg(const char *value)
{
    return value == nullptr ? "" : std::string(value);
}

bool IsJsonProfileFile(const std::string &filePath)
{
    if (filePath.empty()) {
        return false;
    }
    std::ifstream in(filePath, std::ios::binary);
    if (!in.good()) {
        return false;
    }
    char ch = '\0';
    while (in.get(ch)) {
        if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') {
            continue;
        }
        return ch == '{' || ch == '[';
    }
    return false;
}

std::vector<char> ToMutableCString(const std::string &value)
{
    std::vector<char> buffer(value.size() + 1, '\0');
    if (!value.empty()) {
        memcpy(buffer.data(), value.data(), value.size());
    }
    buffer[value.size()] = '\0';
    return buffer;
}

int FillOutput(char *output, size_t outputLen, const std::string &message)
{
    if (output == nullptr || outputLen == 0) {
        return 0;
    }
    size_t copyLen = message.size();
    if (copyLen > outputLen - 1) {
        copyLen = outputLen - 1;
    }
    if (copyLen > 0) {
        memcpy(output, message.data(), copyLen);
    }
    output[copyLen] = '\0';
    return 0;
}

bool ContainsText(const std::string &text, const std::string &needle)
{
    return text.find(needle) != std::string::npos;
}

std::string SanitizeForOutput(const std::string &text)
{
    std::string sanitized;
    sanitized.reserve(text.size());
    for (char c : text) {
        if (c == '\n' || c == '\r' || c == '\t' || (c >= 32 && c <= 126)) {
            sanitized.push_back(c);
        } else {
            sanitized.push_back('?');
        }
    }
    return sanitized;
}
} // namespace

bool HapsigntoolCppHasSignature(const char *path)
{
    OHOS::SignatureTools::RandomAccessFile file;
    OHOS::SignatureTools::SignatureInfo info;
    return path != nullptr && file.Init(path) &&
        OHOS::SignatureTools::HapSignerBlockUtils::FindHapSignature(file, info) &&
        info.hapSignatureBlock.GetCapacity() > 0;
}

int HapsigntoolCppSignApp(const char *keyAlias,
                          const char *keyPwd,
                          const char *keystoreFile,
                          const char *keystorePwd,
                          const char *appCertFile,
                          const char *profileFile,
                          const char *inFile,
                          const char *outFile,
                          const char *signAlg,
                          const char *inForm,
                          const char *signCode,
                          const char *compatibleVersion,
                          char *output,
                          size_t outputLen)
{
    using OHOS::SignatureTools::Options;
    using OHOS::SignatureTools::ParamConstants;
    using OHOS::SignatureTools::SignToolServiceImpl;

    const std::string keyAliasStr = SafeArg(keyAlias);
    const std::string keyPwdStr = SafeArg(keyPwd);
    const std::string keystoreFileStr = SafeArg(keystoreFile);
    const std::string keystorePwdStr = SafeArg(keystorePwd);
    const std::string appCertFileStr = SafeArg(appCertFile);
    const std::string profileFileStr = SafeArg(profileFile);
    const std::string inFileStr = SafeArg(inFile);
    const std::string outFileStr = SafeArg(outFile);
    const std::string signAlgStr = SafeArg(signAlg).empty() ? std::string("SHA256withECDSA") : SafeArg(signAlg);
    const std::string inFormStr = SafeArg(inForm).empty() ? std::string("zip") : SafeArg(inForm);
    const std::string signCodeStr = SafeArg(signCode).empty() ? std::string("1") : SafeArg(signCode);
    const std::string compatibleVersionStr =
        SafeArg(compatibleVersion).empty() ? std::string("9") : SafeArg(compatibleVersion);

    if (keyAliasStr.empty() || keyPwdStr.empty() || keystoreFileStr.empty() || keystorePwdStr.empty() ||
        appCertFileStr.empty() || profileFileStr.empty() || inFileStr.empty() || outFileStr.empty()) {
        FillOutput(output, outputLen, "missing required sign-app parameters");
        return -1;
    }

    // hapsigntool_cpp expects password parameters in Options as mutable char*.
    std::vector<char> keyPwdBuffer = ToMutableCString(keyPwdStr);
    std::vector<char> keystorePwdBuffer = ToMutableCString(keystorePwdStr);

    const std::string preferredProfileSigned = IsJsonProfileFile(profileFileStr) ? std::string("0") : std::string("1");
    const std::string fallbackProfileSigned = preferredProfileSigned == "1" ? std::string("0") : std::string("1");

    auto runSign = [&](const std::string &profileSigned, std::string &outMsg, std::string &errMsg) -> bool {
        Options options;
        options[Options::MODE] = std::string("localSign");
        options[Options::KEY_ALIAS] = keyAliasStr;
        options[Options::KEY_RIGHTS] = keyPwdBuffer.data();
        options[Options::KEY_STORE_FILE] = keystoreFileStr;
        options[Options::KEY_STORE_RIGHTS] = keystorePwdBuffer.data();
        options[Options::APP_CERT_FILE] = appCertFileStr;
        options[Options::PROFILE_FILE] = profileFileStr;
        options[Options::IN_FILE] = inFileStr;
        options[Options::OUT_FILE] = outFileStr;
        options[Options::SIGN_ALG] = signAlgStr;
        options[Options::INFORM] = inFormStr;
        options[Options::PROFILE_SIGNED] = profileSigned;
        options[ParamConstants::PARAM_SIGN_CODE] = signCodeStr;
        options[ParamConstants::PARAM_BASIC_COMPATIBLE_VERSION] = compatibleVersionStr;

        SignToolServiceImpl service;
        std::ostringstream stdoutCapture;
        std::ostringstream stderrCapture;
        std::streambuf *oldCout = std::cout.rdbuf(stdoutCapture.rdbuf());
        std::streambuf *oldCerr = std::cerr.rdbuf(stderrCapture.rdbuf());
        const bool ok = service.SignHap(&options);
        std::cout.rdbuf(oldCout);
        std::cerr.rdbuf(oldCerr);

        outMsg = stdoutCapture.str();
        errMsg = stderrCapture.str();
        return ok;
    };

    std::lock_guard<std::mutex> lock(g_signMutex);

    std::string out1;
    std::string err1;
    if (runSign(preferredProfileSigned, out1, err1)) {
        FillOutput(output, outputLen, SanitizeForOutput(out1.empty() ? "ok" : out1));
        return 0;
    }

    const std::string firstError = err1.empty() ? out1 : err1;
    bool shouldFallback = false;
    if (preferredProfileSigned == "1") {
        shouldFallback = ContainsText(firstError, "invalid p7b data");
    } else {
        shouldFallback = ContainsText(firstError, "invalid json object");
    }
    if (!shouldFallback) {
        FillOutput(output, outputLen, SanitizeForOutput(firstError.empty() ? "hapsigntool_cpp SignHap failed" : firstError));
        return -1;
    }

    std::string out2;
    std::string err2;
    if (runSign(fallbackProfileSigned, out2, err2)) {
        const std::string msg = out2.empty()
            ? std::string("ok (profileSigned fallback ") + preferredProfileSigned + "->" + fallbackProfileSigned + ")"
            : out2;
        FillOutput(output, outputLen, SanitizeForOutput(msg));
        return 0;
    }

    std::string error = std::string("sign failed in both profileSigned modes; first=") + firstError
        + " ; second=" + (err2.empty() ? out2 : err2);
    if (error.empty()) {
        error = "hapsigntool_cpp SignHap failed";
    }
    FillOutput(output, outputLen, SanitizeForOutput(error));
    return -1;
}
