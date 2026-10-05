// HDA shared core: HTTPS client, DevEco login, AGC signing API and HAP metadata.
// Used by the hda CLI (bootstrap / hnp) and, later, by the HAP NAPI module.
#ifndef HDA_CORE_H
#define HDA_CORE_H

#include <atomic>
#include <cstddef>
#include <functional>
#include <string>
#include <utility>
#include <vector>

namespace hda {

// ---------------------------------------------------------------- util
// Set by SIGINT/SIGTERM handlers; long-running loops abort when it becomes true.
extern std::atomic<bool> g_interrupted;

using LogFn = std::function<void(const std::string &line)>;
void SetLogger(LogFn info, LogFn verbose);
void LogInfo(const std::string &line);
void LogVerbose(const std::string &line);

std::string Trim(const std::string &value);
std::string ToLower(const std::string &value);
std::string RandomHex(size_t byteCount);
// Same escaping rules as JavaScript encodeURIComponent.
std::string UrlEncodeComponent(const std::string &value);
// encodeURIComponent with %20 replaced by '+', matching the HAP implementation.
std::string FormEncodeComponent(const std::string &value);
bool ReadFile(const std::string &path, std::string &out, std::string &err);
bool WriteFile(const std::string &path, const std::string &data, std::string &err, int mode = 0600);
bool Sha256File(const std::string &path, std::string &hexOut, std::string &err);
bool MakeDirs(const std::string &path, int mode = 0700);
bool MakeTempDir(const std::string &parent, const std::string &prefix, std::string &out, std::string &err);
void RemoveTree(const std::string &path);
bool FileExists(const std::string &path);

// ---------------------------------------------------------------- http
using HttpHeaders = std::vector<std::pair<std::string, std::string>>;

struct HttpRequest {
    std::string method = "GET";
    std::string url;
    HttpHeaders headers;
    std::string body;
    int timeoutMs = 60000;
    int maxRedirects = 0;
    size_t maxBodyBytes = 64u * 1024u * 1024u;
};

struct HttpResponse {
    int status = 0;
    HttpHeaders headers;
    std::string body;
    std::string finalUrl;
    std::string Header(const std::string &name) const;
};

bool HttpSend(const HttpRequest &request, HttpResponse &response, std::string &err);
// GET with redirects, written atomically to outPath.
bool HttpDownload(const std::string &url, const std::string &outPath, size_t maxBytes, std::string &err);

// ---------------------------------------------------------------- DevEco login
struct DevEcoSession {
    std::string userId;
    std::string nickName;
    std::string teamId;
    std::string accessToken;
    std::string jwtToken;
};

struct LoginOptions {
    int port = 3904;
    int timeoutMs = 300000;
    // Called once the callback server listens; receives the login URL to open.
    std::function<void(const std::string &loginUrl)> openLoginUrl;
    // Allow pasting the redirect URL / token on stdin as a fallback.
    bool allowManualInput = true;
};

bool DevEcoLogin(const LoginOptions &options, DevEcoSession &session, std::string &err);
bool DevEcoExchangeTempToken(const std::string &tempToken, DevEcoSession &session, std::string &err);
// Re-issues the access token from a saved JWT (the login stays valid while the JWT does).
bool DevEcoRefreshFromJwt(const std::string &jwt, DevEcoSession &session, std::string &err);

// ---------------------------------------------------------------- AGC signing API
struct AgcDevice {
    std::string id;
    std::string deviceName;
    std::string udid;
};

struct AgcCert {
    std::string id;
    std::string certName;
    std::string certObjectId;
    int certType = 0;       // 1 = debug, 2 = release
    long long createTime = 0;  // ms, 0 when unknown
    long long expireTime = 0;  // ms, 0 when unknown
};

class AgcClient {
public:
    explicit AgcClient(DevEcoSession session) : session_(std::move(session)) {}

    bool ListDevices(std::vector<AgcDevice> &out, std::string &err);
    bool AddDevice(const std::string &udid, const std::string &deviceName, int deviceType, std::string &err);
    bool AddCert(const std::string &certName, const std::string &csrPem, int certType, AgcCert &out, std::string &err);
    bool DeleteCert(const std::string &certId, std::string &err);
    // All HarmonyOS certificates of the account; raw (optional) receives the response body.
    bool ListCerts(std::vector<AgcCert> &out, std::string &err, std::string *raw = nullptr);
    bool CreateProvision(const std::string &provisionName, const std::string &certId,
                         const std::vector<std::string> &deviceIds, const std::string &packageName,
                         const std::vector<std::string> &aclPermissions, std::string &provisionFileUrl,
                         std::string &err);
    // Resolves an AGC object reference (certObjectId / provisionFileUrl) and downloads it.
    bool DownloadObject(const std::string &sourceUrl, const std::string &outPath, std::string &err);

private:
    HttpHeaders BaseHeaders(const std::string &contentType) const;
    bool Call(const std::string &method, const std::string &path, const std::string &contentType,
              const std::string &body, std::string &responseBody, std::string &err);

    DevEcoSession session_;
};

// Permissions that the IDE test-provision API accepts in aclPermissionList.
const std::vector<std::string> &AutoAclPermissions();

// ---------------------------------------------------------------- HAP metadata
// A native software package (.hnp) carried in the HAP (hnp/<abi>/<name>.hnp).
struct HnpFile {
    std::string path;      // inside the package, first level (<name>_<version>/) stripped
    long long size = 0;
    unsigned mode = 0;     // unix permission bits, 0 when the zip has none
};

struct HnpPackage {
    std::string package;   // file name declared in module.json, e.g. "hda.hnp"
    std::string type;      // "public" (commands on the terminal PATH) or "private"
    long long size = 0;    // compressed .hnp size, 0 when missing from the HAP
    std::string name;      // from hnp.json
    std::string version;
    std::vector<std::string> links;  // "command -> source" from hnp.json install.links
    std::vector<HnpFile> files;
};

struct HapMeta {
    std::string bundleName;
    std::string versionName;
    long long versionCode = 0;
    int minApiVersion = 0;
    int targetApiVersion = 0;
    std::string mainElement; // entry ability of the module, "" when absent
    std::vector<std::string> requestPermissions;
    std::vector<HnpPackage> hnpPackages;
};

bool ReadHapMeta(const std::string &hapPath, HapMeta &meta, std::string &err);

// ---------------------------------------------------------------- .app (multi-module package)
// An .app is a zip with pack.info at the root and the modules (<name>.hap / <name>.hsp) next to it.
struct AppModule {
    std::string name;        // package name from pack.info, e.g. "entry-default"
    std::string moduleType;  // entry / feature / shared (shared = in-app HSP)
    std::string path;        // extracted file
    std::vector<std::string> deviceTypes;
};

bool IsAppPackage(const std::string &path);

// Extracts the modules that support deviceType ("" = all) into outDir, entry modules first.
// Fails when no entry module supports the device type.
bool ExtractAppModules(const std::string &appPath, const std::string &outDir, const std::string &deviceType,
                       std::vector<AppModule> &modules, std::string &err);

// Repacks the signed modules together with the original pack.info / pac.json into outPath (.app, all
// entries stored). bm verifies the APP package signature itself, so the caller still has to run
// sign-app on the result before installing it.
bool PackApp(const std::string &sourceApp, const std::vector<std::string> &moduleFiles,
             const std::string &outPath, std::string &err);

// Display info resolved through resources.index (RestoolV2 and the older format).
struct HapAppInfo {
    std::string label;          // zh_CN preferred, then the base config; "" when unresolved
    std::string iconPath;       // extracted single-layer icon, or ""
    std::string foregroundPath; // extracted layered icon parts, or ""
    std::string backgroundPath;
};

// Extracts the app icon into outDir (created by the caller). Missing label/icon is not an error.
bool ReadHapAppInfo(const std::string &hapPath, const std::string &outDir, HapAppInfo &info, std::string &err);

} // namespace hda

#endif // HDA_CORE_H
