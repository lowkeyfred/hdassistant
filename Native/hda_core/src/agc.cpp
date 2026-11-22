// AGC (connect-api.cloud.huawei.com) signing endpoints used by DevEco auto-signing.
// Mirrors entry/src/main/ets/services/cloud/HuaweiSigningApiService.ets.
#include "hda/core.h"

#include <cstdlib>

#include "json_util.h"

namespace hda {
namespace {

const char *kApiBase = "https://connect-api.cloud.huawei.com";
const char *kUserAgent = "Dart/3.7 (dart:io)";
const char *kFormType = "application/x-www-form-urlencoded; charset=UTF-8";
const size_t kMaxSigningDownloadBytes = 32u * 1024u * 1024u;

bool RetOk(const Json &body, std::string &err, const std::string &what, const std::string &raw)
{
    if (!body.is_object()) {
        err = what + " failed: invalid response, raw=" + Compact(raw);
        return false;
    }
    auto ret = body.find("ret");
    if (ret == body.end() || !ret->is_object() || JsonStr(*ret, "code") != "0") {
        const std::string code = ret != body.end() ? JsonStr(*ret, "code") : "";
        const std::string msg = ret != body.end() ? JsonStr(*ret, "msg") : "";
        err = what + " failed: retCode=" + code + ", retMsg=" + msg + ", raw=" + Compact(raw);
        return false;
    }
    return true;
}

} // namespace

const std::vector<std::string> &AutoAclPermissions()
{
    static const std::vector<std::string> kList = {
#include "acl_permissions.inc"
    };
    return kList;
}

HttpHeaders AgcClient::BaseHeaders(const std::string &contentType) const
{
    HttpHeaders headers = {
        {"user-agent", kUserAgent},
        {"uid", session_.userId},
        {"oauth2token", session_.accessToken},
        {"teamid", session_.teamId},
    };
    if (!contentType.empty()) {
        headers.emplace_back("content-type", contentType);
    }
    return headers;
}

bool AgcClient::Call(const std::string &method, const std::string &path, const std::string &contentType,
                     const std::string &body, std::string &responseBody, std::string &err)
{
    HttpRequest req;
    req.method = method;
    req.url = std::string(kApiBase) + path;
    req.headers = BaseHeaders(contentType);
    req.body = body;
    HttpResponse resp;
    if (!HttpSend(req, resp, err)) {
        return false;
    }
    responseBody = resp.body;
    if (resp.status != 200) {
        err = "HTTP " + std::to_string(resp.status) + ", raw=" + Compact(resp.body);
        return false;
    }
    return true;
}

bool AgcClient::ListDevices(std::vector<AgcDevice> &out, std::string &err)
{
    std::string raw;
    if (!Call("GET", "/api/cps/device-manage/v1/device/list?start=1&pageSize=100&encodeFlag=0", "", "", raw, err)) {
        err = "device list failed: " + err;
        return false;
    }
    Json body;
    ParseJson(raw, body);
    if (!RetOk(body, err, "device list", raw)) {
        return false;
    }
    out.clear();
    auto list = body.find("list");
    if (list != body.end() && list->is_array()) {
        for (const auto &item : *list) {
            AgcDevice device;
            device.id = JsonStr(item, "id");
            device.deviceName = JsonStr(item, "deviceName");
            device.udid = JsonStr(item, "udid");
            out.push_back(device);
        }
    }
    return true;
}

bool AgcClient::AddDevice(const std::string &udid, const std::string &deviceName, int deviceType, std::string &err)
{
    Json req = {{"deviceName", deviceName}, {"udid", udid}, {"deviceType", deviceType}};
    std::string raw;
    if (!Call("POST", "/api/cps/device-manage/v1/device/add", "application/json; charset=utf-8", req.dump(), raw,
              err)) {
        err = "add device failed: " + err;
        return false;
    }
    Json body;
    ParseJson(raw, body);
    return RetOk(body, err, "add device", raw);
}

bool AgcClient::AddCert(const std::string &certName, const std::string &csrPem, int certType, AgcCert &out,
                        std::string &err)
{
    const std::string form = "certType=" + std::to_string(certType) + "&csr=" + FormEncodeComponent(csrPem) +
                             "&certName=" + FormEncodeComponent(certName);
    std::string raw;
    if (!Call("POST", "/api/cps/harmony-cert-manage/v1/cert/add", kFormType, form, raw, err)) {
        err = "cert add failed: " + err;
        return false;
    }
    Json body;
    ParseJson(raw, body);
    if (!RetOk(body, err, "cert add", raw)) {
        return false;
    }
    auto cert = body.find("harmonyCert");
    if (cert == body.end() || !cert->is_object()) {
        err = "cert add failed: empty harmonyCert, raw=" + Compact(raw);
        return false;
    }
    out.id = JsonStr(*cert, "id");
    out.certName = JsonStr(*cert, "certName");
    out.certObjectId = JsonStr(*cert, "certObjectId");
    if (out.id.empty() || out.certObjectId.empty()) {
        err = "cert add failed: missing id/certObjectId, raw=" + Compact(raw);
        return false;
    }
    return true;
}

bool AgcClient::ListCerts(std::vector<AgcCert> &out, std::string &err, std::string *rawOut)
{
    std::string raw;
    if (!Call("POST", "/api/cps/harmony-cert-manage/v1/cert/list", "application/json", "", raw, err)) {
        err = "cert list failed: " + err;
        return false;
    }
    if (rawOut != nullptr) {
        *rawOut = raw;
    }
    Json body;
    ParseJson(raw, body);
    if (!RetOk(body, err, "cert list", raw)) {
        return false;
    }
    out.clear();
    auto list = body.find("certList");
    if (list != body.end() && list->is_array()) {
        for (const auto &item : *list) {
            AgcCert cert;
            cert.id = JsonStr(item, "id");
            cert.certName = JsonStr(item, "certName");
            cert.certObjectId = JsonStr(item, "certObjectId");
            cert.certType = atoi(JsonStr(item, "certType").c_str());
            cert.createTime = atoll(JsonStr(item, "createTime").c_str());
            cert.expireTime = atoll(JsonStr(item, "expireTime").c_str());
            out.push_back(cert);
        }
    }
    return true;
}

bool AgcClient::DeleteCert(const std::string &certId, std::string &err)
{
    Json req = {{"certIds", Json::array({certId})}};
    std::string raw;
    if (!Call("DELETE", "/api/cps/harmony-cert-manage/v1/cert/delete", "application/json", req.dump(), raw, err)) {
        err = "delete cert failed: " + err;
        return false;
    }
    Json body;
    ParseJson(raw, body);
    return RetOk(body, err, "delete cert", raw);
}

bool AgcClient::CreateProvision(const std::string &provisionName, const std::string &certId,
                                const std::vector<std::string> &deviceIds, const std::string &packageName,
                                const std::vector<std::string> &aclPermissions, std::string &provisionFileUrl,
                                std::string &err)
{
    Json req = {
        {"provisionName", provisionName},
        {"aclPermissionList", aclPermissions},
        {"deviceList", deviceIds},
        {"certList", Json::array({certId})},
        {"packageName", packageName},
    };
    // Official ACCESS_DDK_DRIVERS ACL syntax:
    // "app-services-capabilities": {
    //   "ohos.permission.ACCESS_DDK_DRIVERS": { "bundleNames": "<driver-bundle>" }
    // }
    for (const auto &permission : aclPermissions) {
        if (permission == "ohos.permission.ACCESS_DDK_DRIVERS") {
            Json capabilities = {
                {"ohos.permission.ACCESS_DDK_DRIVERS", {{"bundleNames", packageName}}}
            };
            req["app-services-capabilities"] = capabilities;
            break;
        }
    }
    std::string raw;
    if (!Call("POST", "/api/cps/provision-manage/v1/ide/test/provision/add", "application/json", req.dump(), raw,
              err)) {
        err = "create provision failed: " + err;
        return false;
    }
    Json body;
    ParseJson(raw, body);
    if (!RetOk(body, err, "create provision", raw)) {
        return false;
    }
    provisionFileUrl = JsonStr(body, "provisionFileUrl");
    if (provisionFileUrl.empty()) {
        err = "create provision failed: empty provisionFileUrl, raw=" + Compact(raw);
        return false;
    }
    return true;
}

bool AgcClient::DownloadObject(const std::string &sourceUrl, const std::string &outPath, std::string &err)
{
    std::string raw;
    if (!Call("POST", "/api/amis/app-manage/v1/objects/url/reapply", kFormType,
              "sourceUrls=" + FormEncodeComponent(sourceUrl), raw, err)) {
        err = "download url failed: " + err;
        return false;
    }
    Json body;
    ParseJson(raw, body);
    if (!RetOk(body, err, "download url", raw)) {
        return false;
    }
    std::string newUrl;
    auto infos = body.find("urlsInfo");
    if (infos != body.end() && infos->is_array() && !infos->empty()) {
        newUrl = JsonStr((*infos)[0], "newUrl");
    }
    if (newUrl.empty()) {
        err = "download url failed: empty urlsInfo, raw=" + Compact(raw);
        return false;
    }
    return HttpDownload(newUrl, outPath, kMaxSigningDownloadBytes, err);
}

} // namespace hda
