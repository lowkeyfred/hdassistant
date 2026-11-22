// NAPI bridge to the shared hda core (Native/hda_core): HAP metadata, DevEco login and the AGC
// signing API. The same code drives the hda CLI; here ArkTS decides what to persist and reuse.
//
// Every call returns Promise<string> holding JSON and rejects with Error(message).
#include <algorithm>
#include <atomic>
#include <functional>
#include <string>
#include <vector>

#include "napi/native_api.h"
#include "hda/core.h"
#include "hapsigntool_cpp_bridge.h"
#include "json_util.h"

namespace {

using hda::Json;

struct CoreJob {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    // Runs on a worker thread; sets result (JSON text) or err.
    std::function<bool(std::string &result, std::string &err)> run;
    napi_threadsafe_function onUrl = nullptr;
    bool ok = false;
    std::string result;
    std::string err;
};

std::atomic<bool> g_loginRunning{false};

bool GetString(napi_env env, napi_value value, std::string &out)
{
    size_t len = 0;
    if (napi_get_value_string_utf8(env, value, nullptr, 0, &len) != napi_ok) {
        return false;
    }
    out.assign(len, '\0');
    size_t copied = 0;
    napi_get_value_string_utf8(env, value, out.data(), len + 1, &copied);
    out.resize(copied);
    return true;
}

napi_value Reject(napi_env env, const std::string &message)
{
    napi_value promise = nullptr;
    napi_deferred deferred = nullptr;
    napi_create_promise(env, &deferred, &promise);
    napi_value msg = nullptr;
    napi_value error = nullptr;
    napi_create_string_utf8(env, message.c_str(), message.size(), &msg);
    napi_create_error(env, nullptr, msg, &error);
    napi_reject_deferred(env, deferred, error);
    return promise;
}

napi_value Queue(napi_env env, CoreJob *job, const char *name)
{
    napi_value promise = nullptr;
    napi_create_promise(env, &job->deferred, &promise);
    napi_value resourceName = nullptr;
    napi_create_string_utf8(env, name, NAPI_AUTO_LENGTH, &resourceName);
    napi_create_async_work(
        env, nullptr, resourceName,
        [](napi_env, void *data) {
            auto *job = static_cast<CoreJob *>(data);
            job->ok = job->run(job->result, job->err);
        },
        [](napi_env env, napi_status, void *data) {
            auto *job = static_cast<CoreJob *>(data);
            if (job->ok) {
                napi_value value = nullptr;
                napi_create_string_utf8(env, job->result.c_str(), job->result.size(), &value);
                napi_resolve_deferred(env, job->deferred, value);
            } else {
                napi_value msg = nullptr;
                napi_value error = nullptr;
                napi_create_string_utf8(env, job->err.c_str(), job->err.size(), &msg);
                napi_create_error(env, nullptr, msg, &error);
                napi_reject_deferred(env, job->deferred, error);
            }
            if (job->onUrl != nullptr) {
                napi_release_threadsafe_function(job->onUrl, napi_tsfn_release);
            }
            napi_delete_async_work(env, job->work);
            delete job;
        },
        job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

Json SessionToJson(const hda::DevEcoSession &s)
{
    return Json{{"userId", s.userId}, {"nickName", s.nickName}, {"teamId", s.teamId},
                {"accessToken", s.accessToken}, {"jwtToken", s.jwtToken}};
}

bool SessionFromJson(const std::string &text, hda::DevEcoSession &s, std::string &err)
{
    Json obj;
    if (!hda::ParseJson(text, obj) || !obj.is_object()) {
        err = "invalid session";
        return false;
    }
    s.userId = hda::JsonStr(obj, "userId");
    s.nickName = hda::JsonStr(obj, "nickName");
    s.teamId = hda::JsonStr(obj, "teamId");
    s.accessToken = hda::JsonStr(obj, "accessToken");
    s.jwtToken = hda::JsonStr(obj, "jwtToken");
    if (s.userId.empty() || s.accessToken.empty()) {
        err = "session is missing userId/accessToken";
        return false;
    }
    return true;
}

std::vector<std::string> StringList(const Json &obj, const char *key)
{
    std::vector<std::string> out;
    auto it = obj.find(key);
    if (it != obj.end() && it->is_array()) {
        for (const auto &item : *it) {
            if (item.is_string()) {
                out.push_back(item.get<std::string>());
            }
        }
    }
    return out;
}

int IntField(const Json &obj, const char *key, int fallback)
{
    auto it = obj.find(key);
    return (it != obj.end() && it->is_number_integer()) ? it->get<int>() : fallback;
}

// One AGC operation; args and result are JSON.
bool RunAgc(const hda::DevEcoSession &session, const std::string &op, const Json &args, std::string &result,
            std::string &err)
{
    hda::AgcClient agc(session);
    if (op == "listDevices") {
        std::vector<hda::AgcDevice> devices;
        if (!agc.ListDevices(devices, err)) {
            return false;
        }
        Json list = Json::array();
        for (const auto &d : devices) {
            list.push_back(Json{{"id", d.id}, {"deviceName", d.deviceName}, {"udid", d.udid}});
        }
        result = list.dump();
        return true;
    }
    if (op == "addDevice") {
        if (!agc.AddDevice(hda::JsonStr(args, "udid"), hda::JsonStr(args, "deviceName"),
                           IntField(args, "deviceType", 0), err)) {
            return false;
        }
        result = "{}";
        return true;
    }
    if (op == "addCert") {
        hda::AgcCert cert;
        if (!agc.AddCert(hda::JsonStr(args, "certName"), hda::JsonStr(args, "csrPem"), IntField(args, "certType", 1),
                         cert, err)) {
            return false;
        }
        result = Json{{"id", cert.id}, {"certName", cert.certName}, {"certObjectId", cert.certObjectId}}.dump();
        return true;
    }
    if (op == "listCerts") {
        std::vector<hda::AgcCert> certs;
        if (!agc.ListCerts(certs, err)) {
            return false;
        }
        Json list = Json::array();
        for (const auto &c : certs) {
            list.push_back(Json{{"id", c.id}, {"certName", c.certName}, {"certType", c.certType},
                                {"createTime", c.createTime}, {"expireTime", c.expireTime}});
        }
        result = list.dump();
        return true;
    }
    if (op == "deleteCert") {
        if (!agc.DeleteCert(hda::JsonStr(args, "certId"), err)) {
            return false;
        }
        result = "{}";
        return true;
    }
    if (op == "createProvision") {
        std::string url;
        if (!agc.CreateProvision(hda::JsonStr(args, "provisionName"), hda::JsonStr(args, "certId"),
                                 StringList(args, "deviceIds"), hda::JsonStr(args, "packageName"),
                                 StringList(args, "acl"), url, err)) {
            return false;
        }
        result = Json{{"provisionFileUrl", url}}.dump();
        return true;
    }
    if (op == "download") {
        if (!agc.DownloadObject(hda::JsonStr(args, "sourceUrl"), hda::JsonStr(args, "outPath"), err)) {
            return false;
        }
        result = "{}";
        return true;
    }
    err = "unknown AGC operation: " + op;
    return false;
}

// coreHapMetaAsync(hapPath, iconDir) -> {hnp: [{package, type, size, name, version, links, files}], bundleName, versionName, versionCode, minApiVersion, targetApiVersion, mainElement,
//   permissions[], acl[], label, icon, foreground, background}; iconDir "" skips label / icon.
napi_value HapMetaAsync(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string path;
    std::string iconDir;
    if (argc < 1 || !GetString(env, argv[0], path) || (argc >= 2 && !GetString(env, argv[1], iconDir))) {
        return Reject(env, "coreHapMetaAsync(hapPath, iconDir)");
    }
    auto *job = new CoreJob();
    job->run = [path, iconDir](std::string &result, std::string &err) {
        hda::HapMeta meta;
        if (!hda::ReadHapMeta(path, meta, err)) {
            return false;
        }
        const auto &autoAcl = hda::AutoAclPermissions();
        Json acl = Json::array();
        for (const auto &perm : meta.requestPermissions) {
            if (std::find(autoAcl.begin(), autoAcl.end(), perm) != autoAcl.end()) {
                acl.push_back(perm);
            }
        }
        hda::HapAppInfo app;
        std::string ignored;
        if (!iconDir.empty()) {
            hda::ReadHapAppInfo(path, iconDir, app, ignored);
        }
        Json hnp = Json::array();
        for (const auto &pkg : meta.hnpPackages) {
            Json files = Json::array();
            for (const auto &file : pkg.files) {
                files.push_back(Json{{"path", file.path}, {"size", file.size}, {"mode", file.mode}});
            }
            hnp.push_back(Json{{"package", pkg.package}, {"type", pkg.type}, {"size", pkg.size},
                               {"name", pkg.name}, {"version", pkg.version}, {"links", pkg.links},
                               {"files", files}});
        }
        result = Json{{"hnp", hnp}, {"bundleName", meta.bundleName}, {"versionName", meta.versionName},
                      {"versionCode", meta.versionCode}, {"minApiVersion", meta.minApiVersion},
                      {"targetApiVersion", meta.targetApiVersion}, {"mainElement", meta.mainElement},
                      {"permissions", meta.requestPermissions},
                      {"acl", acl}, {"label", app.label}, {"icon", app.iconPath},
                      {"foreground", app.foregroundPath}, {"background", app.backgroundPath}}.dump();
        return true;
    };
    return Queue(env, job, "coreHapMetaAsync");
}

// coreAppModulesAsync(path, outDir) -> {isApp, modules: [{name, moduleType, path, deviceTypes}]}
// .app：把各模块（HAP / 应用内 HSP）解到 outDir，entry 在前；不是 .app 时 isApp=false、modules 为空。
napi_value AppModulesAsync(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string path;
    std::string outDir;
    if (argc < 2 || !GetString(env, argv[0], path) || !GetString(env, argv[1], outDir)) {
        return Reject(env, "coreAppModulesAsync(path, outDir)");
    }
    auto *job = new CoreJob();
    job->run = [path, outDir](std::string &result, std::string &err) {
        if (!hda::IsAppPackage(path)) {
            result = Json{{"isApp", false}, {"hasSignature", HapsigntoolCppHasSignature(path.c_str())},
                          {"modules", Json::array()}}.dump();
            return true;
        }
        std::vector<hda::AppModule> modules;
        if (!hda::ExtractAppModules(path, outDir, "", modules, err)) {
            return false;
        }
        Json list = Json::array();
        for (const auto &m : modules) {
            list.push_back(Json{{"name", m.name}, {"moduleType", m.moduleType}, {"path", m.path},
                                {"deviceTypes", m.deviceTypes}});
        }
        const bool signedPackage = HapsigntoolCppHasSignature(path.c_str()) &&
            std::all_of(modules.begin(), modules.end(), [](const hda::AppModule &m) {
                return HapsigntoolCppHasSignature(m.path.c_str());
            });
        result = Json{{"isApp", true}, {"hasSignature", signedPackage}, {"modules", list}}.dump();
        return true;
    };
    return Queue(env, job, "coreAppModulesAsync");
}

// corePackAppAsync(sourceApp, modules[], outPath) -> "ok"
// .app：把签名后的模块和原始 pack.info / pac.json 回包成 .app（stored）；调用方还要对整包 sign-app。
bool GetStringArray(napi_env env, napi_value value, std::vector<std::string> &out)
{
    uint32_t length = 0;
    if (napi_get_array_length(env, value, &length) != napi_ok) {
        return false;
    }
    for (uint32_t i = 0; i < length; i++) {
        napi_value item = nullptr;
        std::string text;
        if (napi_get_element(env, value, i, &item) != napi_ok || !GetString(env, item, text)) {
            return false;
        }
        out.push_back(text);
    }
    return true;
}

napi_value PackAppAsync(napi_env env, napi_callback_info info)
{
    size_t argc = 3;
    napi_value argv[3] = {nullptr, nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string sourceApp;
    std::string outPath;
    std::vector<std::string> modules;
    if (argc < 3 || !GetString(env, argv[0], sourceApp) || !GetStringArray(env, argv[1], modules) ||
        !GetString(env, argv[2], outPath)) {
        return Reject(env, "corePackAppAsync(sourceApp, modules, outPath)");
    }
    auto *job = new CoreJob();
    job->run = [sourceApp, modules, outPath](std::string &result, std::string &err) {
        if (!hda::PackApp(sourceApp, modules, outPath, err)) {
            return false;
        }
        result = "ok";
        return true;
    };
    return Queue(env, job, "corePackAppAsync");
}

void CallOnUrl(napi_env env, napi_value callback, void *, void *data)
{
    auto *url = static_cast<std::string *>(data);
    if (env != nullptr && callback != nullptr) {
        napi_value arg = nullptr;
        napi_value undefined = nullptr;
        napi_create_string_utf8(env, url->c_str(), url->size(), &arg);
        napi_get_undefined(env, &undefined);
        napi_call_function(env, undefined, callback, 1, &arg, nullptr);
    }
    delete url;
}

// coreLoginAsync(port, timeoutMs, onUrl(url)) -> session
napi_value LoginAsync(napi_env env, napi_callback_info info)
{
    size_t argc = 3;
    napi_value argv[3] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t port = 0;
    int32_t timeoutMs = 0;
    napi_valuetype cbType = napi_undefined;
    if (argc < 3 || napi_get_value_int32(env, argv[0], &port) != napi_ok ||
        napi_get_value_int32(env, argv[1], &timeoutMs) != napi_ok || napi_typeof(env, argv[2], &cbType) != napi_ok ||
        cbType != napi_function) {
        return Reject(env, "coreLoginAsync(port, timeoutMs, onUrl)");
    }
    if (g_loginRunning.exchange(true)) {
        return Reject(env, "已有登录正在进行");
    }
    hda::g_interrupted.store(false);
    auto *job = new CoreJob();
    napi_value name = nullptr;
    napi_create_string_utf8(env, "coreLoginOnUrl", NAPI_AUTO_LENGTH, &name);
    napi_create_threadsafe_function(env, argv[2], nullptr, name, 0, 1, nullptr, nullptr, nullptr, CallOnUrl,
                                    &job->onUrl);
    napi_threadsafe_function tsfn = job->onUrl;
    job->run = [port, timeoutMs, tsfn](std::string &result, std::string &err) {
        hda::LoginOptions options;
        options.port = port;
        options.timeoutMs = timeoutMs;
        options.allowManualInput = false;
        options.openLoginUrl = [tsfn](const std::string &url) {
            napi_call_threadsafe_function(tsfn, new std::string(url), napi_tsfn_blocking);
        };
        hda::DevEcoSession session;
        const bool ok = hda::DevEcoLogin(options, session, err);
        g_loginRunning.store(false);
        if (ok) {
            result = SessionToJson(session).dump();
        } else if (err == "interrupted") {
            err = "登录已取消";
        }
        return ok;
    };
    return Queue(env, job, "coreLoginAsync");
}

// coreCancelLogin(): aborts a pending coreLoginAsync.
napi_value CancelLogin(napi_env env, napi_callback_info)
{
    if (g_loginRunning.load()) {
        hda::g_interrupted.store(true);
    }
    napi_value undefined = nullptr;
    napi_get_undefined(env, &undefined);
    return undefined;
}

// coreRefreshSessionAsync(jwt) -> session
napi_value RefreshSessionAsync(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string jwt;
    if (argc < 1 || !GetString(env, argv[0], jwt)) {
        return Reject(env, "coreRefreshSessionAsync(jwt)");
    }
    auto *job = new CoreJob();
    job->run = [jwt](std::string &result, std::string &err) {
        hda::DevEcoSession session;
        if (!hda::DevEcoRefreshFromJwt(jwt, session, err)) {
            return false;
        }
        result = SessionToJson(session).dump();
        return true;
    };
    return Queue(env, job, "coreRefreshSessionAsync");
}

// coreAgcAsync(sessionJson, op, argsJson) -> JSON (see RunAgc)
napi_value AgcAsync(napi_env env, napi_callback_info info)
{
    size_t argc = 3;
    napi_value argv[3] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string sessionText;
    std::string op;
    std::string argsText;
    if (argc < 3 || !GetString(env, argv[0], sessionText) || !GetString(env, argv[1], op) ||
        !GetString(env, argv[2], argsText)) {
        return Reject(env, "coreAgcAsync(session, op, args)");
    }
    auto *job = new CoreJob();
    job->run = [sessionText, op, argsText](std::string &result, std::string &err) {
        hda::DevEcoSession session;
        if (!SessionFromJson(sessionText, session, err)) {
            return false;
        }
        Json args;
        if (!hda::ParseJson(argsText.empty() ? "{}" : argsText, args) || !args.is_object()) {
            err = "invalid AGC arguments";
            return false;
        }
        return RunAgc(session, op, args, result, err);
    };
    return Queue(env, job, "coreAgcAsync");
}

} // namespace

// Registered by hdc_napi.cpp's module Init.
void HdaCoreRegister(napi_env env, napi_value exports)
{
    napi_property_descriptor desc[] = {
        {"coreHapMetaAsync", nullptr, HapMetaAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreAppModulesAsync", nullptr, AppModulesAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"corePackAppAsync", nullptr, PackAppAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreLoginAsync", nullptr, LoginAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreCancelLogin", nullptr, CancelLogin, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreRefreshSessionAsync", nullptr, RefreshSessionAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"coreAgcAsync", nullptr, AgcAsync, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
}
