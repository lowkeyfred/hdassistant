// HAP metadata from module.json (stage model), plus label / icon resolved through resources.index.
#include "hda/core.h"

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <sys/stat.h>

#include <zlib.h>

#include "json_util.h"
#include "unzip.h"

namespace hda {
namespace {

const size_t kMaxModuleJsonBytes = 4u * 1024u * 1024u;

bool ReadZipEntry(const std::string &zipPath, const char *entry, std::string &out, std::string &err,
                  size_t limit = kMaxModuleJsonBytes)
{
    unzFile zip = unzOpen(zipPath.c_str());
    if (zip == nullptr) {
        err = "not a zip/HAP file: " + zipPath;
        return false;
    }
    bool ok = false;
    if (unzLocateFile(zip, entry, 1) != UNZ_OK) {
        err = std::string(entry) + " not found in " + zipPath;
    } else if (unzOpenCurrentFile(zip) != UNZ_OK) {
        err = std::string("open ") + entry + " failed";
    } else {
        out.clear();
        char buf[16384];
        int n = 0;
        while ((n = unzReadCurrentFile(zip, buf, sizeof(buf))) > 0) {
            out.append(buf, static_cast<size_t>(n));
            if (out.size() > limit) {
                break;
            }
        }
        unzCloseCurrentFile(zip);
        if (n < 0) {
            err = std::string("read ") + entry + " failed";
        } else if (out.size() > limit) {
            err = std::string(entry) + " too large";
        } else {
            ok = true;
        }
    }
    unzClose(zip);
    return ok;
}

// ---------------------------------------------------------------- resources.index

struct ResValue {
    uint32_t config = 0; // index into the key-config table
    std::string value;
};

struct ResEntry {
    uint32_t type = 0;
    std::string name;
    std::vector<ResValue> values;
};

// Key-config index -> language ("" for the base config).
using ConfigLanguages = std::map<uint32_t, std::string>;

const uint32_t kResTypeString = 9;
const uint32_t kResTypeMedia = 19;
const uint32_t kKeyLanguage = 0;

class Reader {
public:
    explicit Reader(const std::string &data) : data_(data) {}
    bool U16(size_t off, uint32_t &out) const
    {
        if (off + 2 > data_.size()) {
            return false;
        }
        out = static_cast<uint8_t>(data_[off]) | (static_cast<uint8_t>(data_[off + 1]) << 8);
        return true;
    }
    bool U32(size_t off, uint32_t &out) const
    {
        if (off + 4 > data_.size()) {
            return false;
        }
        out = 0;
        for (int i = 3; i >= 0; i--) {
            out = (out << 8) | static_cast<uint8_t>(data_[off + static_cast<size_t>(i)]);
        }
        return true;
    }
    bool Str(size_t off, size_t len, std::string &out) const
    {
        if (off + len > data_.size()) {
            return false;
        }
        out = data_.substr(off, len);
        while (!out.empty() && out.back() == '\0') {
            out.pop_back();
        }
        return true;
    }
    bool Tag(size_t off, const char *tag) const
    {
        return off + 4 <= data_.size() && data_.compare(off, 4, tag) == 0;
    }

private:
    const std::string &data_;
};

// Languages are stored as the characters of a little-endian u32, reversed ("hz" -> "zh").
std::string LanguageOf(uint32_t value)
{
    std::string out;
    for (int shift = 24; shift >= 0; shift -= 8) {
        const char c = static_cast<char>((value >> shift) & 0xff);
        if (c != 0) {
            out.push_back(c);
        }
    }
    return out;
}

// Key-config table: "KEYS" index keyCount (type value)*keyCount, repeated `count` times from `off`.
bool ParseKeyConfigs(const Reader &r, size_t off, uint32_t count, bool hasIndex, ConfigLanguages &langs,
                     std::vector<uint32_t> *offsets, size_t &end)
{
    for (uint32_t i = 0; i < count; i++) {
        uint32_t index = i;
        uint32_t keyCount = 0;
        if (!r.Tag(off, "KEYS")) {
            return false;
        }
        size_t p = off + 4;
        if (hasIndex) {
            if (!r.U32(p, index)) {
                return false;
            }
        } else {
            uint32_t idsOffset = 0;
            if (!r.U32(p, idsOffset)) {
                return false;
            }
            offsets->push_back(idsOffset);
        }
        if (!r.U32(p + 4, keyCount)) {
            return false;
        }
        p += 8;
        std::string lang;
        for (uint32_t k = 0; k < keyCount; k++) {
            uint32_t type = 0;
            uint32_t value = 0;
            if (!r.U32(p, type) || !r.U32(p + 4, value)) {
                return false;
            }
            if (type == kKeyLanguage) {
                lang = LanguageOf(value);
            }
            p += 8;
        }
        langs[index] = lang;
        off = p;
    }
    end = off;
    return true;
}

// RestoolV2: header, KEYS table, then "IDSS" grouped by type; each id points to a record listing
// (config index, value offset) pairs; values are u16 length + bytes.
bool ParseIndexV2(const std::string &data, std::map<uint32_t, ResEntry> &entries, ConfigLanguages &langs)
{
    Reader r(data);
    uint32_t configCount = 0;
    if (!r.U32(132, configCount)) {
        return false;
    }
    size_t off = 0;
    if (!ParseKeyConfigs(r, 140, configCount, true, langs, nullptr, off) || !r.Tag(off, "IDSS")) {
        return false;
    }
    uint32_t typeCount = 0;
    if (!r.U32(off + 8, typeCount)) {
        return false;
    }
    size_t p = off + 16;
    for (uint32_t t = 0; t < typeCount; t++) {
        uint32_t type = 0;
        uint32_t blockSize = 0;
        uint32_t count = 0;
        if (!r.U32(p, type) || !r.U32(p + 4, blockSize) || !r.U32(p + 8, count) || blockSize < 12) {
            return false;
        }
        size_t q = p + 12;
        for (uint32_t i = 0; i < count; i++) {
            uint32_t id = 0;
            uint32_t recordOff = 0;
            uint32_t nameLen = 0;
            ResEntry entry;
            entry.type = type;
            if (!r.U32(q, id) || !r.U32(q + 4, recordOff) || !r.U32(q + 8, nameLen) ||
                !r.Str(q + 12, nameLen, entry.name)) {
                return false;
            }
            q += 12 + nameLen;
            uint32_t valueCount = 0;
            if (!r.U32(recordOff + 8, valueCount)) {
                return false;
            }
            for (uint32_t v = 0; v < valueCount; v++) {
                ResValue value;
                uint32_t valueOff = 0;
                uint32_t len = 0;
                if (!r.U32(recordOff + 12 + v * 8, value.config) || !r.U32(recordOff + 16 + v * 8, valueOff) ||
                    !r.U16(valueOff, len) || !r.Str(valueOff + 2, len, value.value)) {
                    return false;
                }
                entry.values.push_back(value);
            }
            entries[id] = entry;
        }
        p += blockSize;
    }
    return true;
}

// Older format: each KEYS config points to its own "IDSS" (id, record offset); records are
// size, type, id, u16 value length + value, u16 name length + name.
bool ParseIndexV1(const std::string &data, std::map<uint32_t, ResEntry> &entries, ConfigLanguages &langs)
{
    Reader r(data);
    uint32_t configCount = 0;
    if (!r.U32(132, configCount)) {
        return false;
    }
    std::vector<uint32_t> idsOffsets;
    size_t end = 0;
    if (!ParseKeyConfigs(r, 136, configCount, false, langs, &idsOffsets, end)) {
        return false;
    }
    for (uint32_t config = 0; config < idsOffsets.size(); config++) {
        const size_t off = idsOffsets[config];
        uint32_t count = 0;
        if (!r.Tag(off, "IDSS") || !r.U32(off + 4, count)) {
            return false;
        }
        for (uint32_t i = 0; i < count; i++) {
            uint32_t id = 0;
            uint32_t recordOff = 0;
            uint32_t type = 0;
            uint32_t valueLen = 0;
            uint32_t nameLen = 0;
            ResValue value;
            value.config = config;
            std::string name;
            if (!r.U32(off + 8 + i * 8, id) || !r.U32(off + 12 + i * 8, recordOff) || !r.U32(recordOff + 4, type) ||
                !r.U16(recordOff + 12, valueLen) || !r.Str(recordOff + 14, valueLen, value.value) ||
                !r.U16(recordOff + 14 + valueLen, nameLen) || !r.Str(recordOff + 16 + valueLen, nameLen, name)) {
                return false;
            }
            ResEntry &entry = entries[id];
            entry.type = type;
            entry.name = name;
            entry.values.push_back(value);
        }
    }
    return true;
}

class ResourceIndex {
public:
    bool Load(const std::string &data)
    {
        if (data.size() < 140) {
            return false;
        }
        const bool v2 = data.compare(0, 9, "RestoolV2") == 0;
        return v2 ? ParseIndexV2(data, entries_, langs_) : ParseIndexV1(data, entries_, langs_);
    }

    // ref is "$type:name" or "$type:<numeric id>"; prefers zh, then the base config, then any value.
    std::string Resolve(const std::string &ref, uint32_t type) const
    {
        const size_t colon = ref.find(':');
        if (ref.empty() || ref[0] != '$' || colon == std::string::npos) {
            return ref;
        }
        const std::string key = ref.substr(colon + 1);
        const ResEntry *entry = nullptr;
        if (!key.empty() && std::all_of(key.begin(), key.end(), ::isdigit)) {
            auto it = entries_.find(static_cast<uint32_t>(std::strtoul(key.c_str(), nullptr, 10)));
            entry = it != entries_.end() ? &it->second : nullptr;
        } else {
            for (const auto &item : entries_) {
                if (item.second.type == type && item.second.name == key) {
                    entry = &item.second;
                    break;
                }
            }
        }
        if (entry == nullptr || entry->values.empty()) {
            return "";
        }
        const ResValue *base = nullptr;
        for (const ResValue &value : entry->values) {
            auto lang = langs_.find(value.config);
            const std::string language = lang != langs_.end() ? lang->second : "";
            if (language == "zh") {
                return value.value;
            }
            if (language.empty() && base == nullptr) {
                base = &value;
            }
        }
        return base != nullptr ? base->value : entry->values.front().value;
    }

private:
    std::map<uint32_t, ResEntry> entries_;
    ConfigLanguages langs_;
};

// Media values are "<module>/resources/..."; the HAP stores them as "resources/...".
std::string ZipPathOfMedia(const std::string &value)
{
    const size_t pos = value.find("resources/");
    return pos == std::string::npos ? value : value.substr(pos);
}

bool ExtractEntry(const std::string &hapPath, const std::string &entry, const std::string &outPath, std::string &err)
{
    std::string data;
    return ReadZipEntry(hapPath, entry.c_str(), data, err) && WriteFile(outPath, data, err, 0644);
}

std::string Extension(const std::string &path)
{
    const size_t dot = path.find_last_of('.');
    return dot == std::string::npos ? "" : path.substr(dot);
}

} // namespace

bool ReadHapAppInfo(const std::string &hapPath, const std::string &outDir, HapAppInfo &info, std::string &err)
{
    std::string text;
    Json root;
    if (!ReadZipEntry(hapPath, "module.json", text, err) || !ParseJson(text, root) || !root.is_object()) {
        if (err.empty()) {
            err = "module.json is not valid JSON";
        }
        return false;
    }
    std::string iconRef;
    std::string labelRef;
    auto app = root.find("app");
    if (app != root.end()) {
        iconRef = JsonStr(*app, "icon");
        labelRef = JsonStr(*app, "label");
    }
    std::string indexData;
    std::string ignored;
    ResourceIndex index;
    if (!ReadZipEntry(hapPath, "resources.index", indexData, ignored) || !index.Load(indexData)) {
        return true; // no usable index: leave label / icon empty
    }
    info.label = index.Resolve(labelRef, kResTypeString);
    const std::string media = ZipPathOfMedia(index.Resolve(iconRef, kResTypeMedia));
    if (media.empty()) {
        return true;
    }
    if (Extension(media) != ".json") {
        const std::string out = outDir + "/icon" + Extension(media);
        if (ExtractEntry(hapPath, media, out, ignored)) {
            info.iconPath = out;
        }
        return true;
    }
    // Layered icon: {"layered-image": {"background": "$media:..", "foreground": "$media:.."}}
    std::string layered;
    Json layers;
    if (!ReadZipEntry(hapPath, media.c_str(), layered, ignored) || !ParseJson(layered, layers)) {
        return true;
    }
    auto image = layers.find("layered-image");
    if (image == layers.end() || !image->is_object()) {
        return true;
    }
    const std::string fg = ZipPathOfMedia(index.Resolve(JsonStr(*image, "foreground"), kResTypeMedia));
    const std::string bg = ZipPathOfMedia(index.Resolve(JsonStr(*image, "background"), kResTypeMedia));
    if (!fg.empty() && ExtractEntry(hapPath, fg, outDir + "/foreground" + Extension(fg), ignored)) {
        info.foregroundPath = outDir + "/foreground" + Extension(fg);
    }
    if (!bg.empty() && ExtractEntry(hapPath, bg, outDir + "/background" + Extension(bg), ignored)) {
        info.backgroundPath = outDir + "/background" + Extension(bg);
    }
    return true;
}

// ---- .hnp（一个 zip）：在内存里读中央目录，hnp.json 用 zlib 解压 ----

const size_t kMaxHnpBytes = static_cast<size_t>(512) * 1024 * 1024;
// .app 里单个模块（HAP / HSP）的上限
const size_t kMaxModuleBytes = static_cast<size_t>(2048) * 1024 * 1024;

uint32_t Le32(const std::string &d, size_t off)
{
    return static_cast<uint32_t>(static_cast<unsigned char>(d[off])) |
           static_cast<uint32_t>(static_cast<unsigned char>(d[off + 1])) << 8 |
           static_cast<uint32_t>(static_cast<unsigned char>(d[off + 2])) << 16 |
           static_cast<uint32_t>(static_cast<unsigned char>(d[off + 3])) << 24;
}

uint16_t Le16(const std::string &d, size_t off)
{
    return static_cast<uint16_t>(static_cast<unsigned char>(d[off]) |
                                 static_cast<unsigned char>(d[off + 1]) << 8);
}

bool InflateRaw(const std::string &in, size_t outSize, std::string &out)
{
    z_stream zs;
    memset(&zs, 0, sizeof(zs));
    if (inflateInit2(&zs, -MAX_WBITS) != Z_OK) {
        return false;
    }
    out.assign(outSize, '\0');
    zs.next_in = reinterpret_cast<Bytef *>(const_cast<char *>(in.data()));
    zs.avail_in = static_cast<uInt>(in.size());
    zs.next_out = reinterpret_cast<Bytef *>(&out[0]);
    zs.avail_out = static_cast<uInt>(outSize);
    const int rc = inflate(&zs, Z_FINISH);
    inflateEnd(&zs);
    return rc == Z_STREAM_END;
}

void ParseHnp(const std::string &data, HnpPackage &pkg)
{
    // End of central directory: the last 0x06054b50 within the trailing 64 KiB
    if (data.size() < 22) {
        return;
    }
    size_t eocd = std::string::npos;
    const size_t floor = data.size() > 65557 ? data.size() - 65557 : 0;
    for (size_t i = data.size() - 22 + 1; i-- > floor;) {
        if (Le32(data, i) == 0x06054b50) {
            eocd = i;
            break;
        }
    }
    if (eocd == std::string::npos) {
        return;
    }
    const uint16_t count = Le16(data, eocd + 10);
    size_t off = Le32(data, eocd + 16);
    std::string rootPrefix;
    std::string configJson;
    for (uint16_t i = 0; i < count && off + 46 <= data.size() && Le32(data, off) == 0x02014b50; i++) {
        const uint16_t method = Le16(data, off + 10);
        const uint32_t compSize = Le32(data, off + 20);
        const uint32_t size = Le32(data, off + 24);
        const uint16_t nameLen = Le16(data, off + 28);
        const uint16_t extraLen = Le16(data, off + 30);
        const uint16_t commentLen = Le16(data, off + 32);
        const uint32_t attr = Le32(data, off + 38);
        const uint32_t localOff = Le32(data, off + 42);
        if (off + 46 + nameLen > data.size()) {
            break;
        }
        const std::string name = data.substr(off + 46, nameLen);
        off += 46u + nameLen + extraLen + commentLen;
        // 安装时去掉第一级目录（<name>_<version>/）
        const size_t slash = name.find('/');
        if (slash == std::string::npos || slash + 1 >= name.size() || name.back() == '/') {
            continue;
        }
        if (rootPrefix.empty()) {
            rootPrefix = name.substr(0, slash + 1);
        }
        HnpFile file;
        file.path = name.substr(slash + 1);
        file.size = size;
        file.mode = (attr >> 16) & 0777;
        pkg.files.push_back(file);
        if (file.path == "hnp.json" && size < 1024 * 1024 && localOff + 30 <= data.size() &&
            Le32(data, localOff) == 0x04034b50) {
            const size_t start = localOff + 30u + Le16(data, localOff + 26) + Le16(data, localOff + 28);
            if (start + compSize <= data.size()) {
                const std::string raw = data.substr(start, compSize);
                if (method == 0) {
                    configJson = raw;
                } else if (method == 8) {
                    InflateRaw(raw, size, configJson);
                }
            }
        }
    }
    Json config;
    if (!configJson.empty() && ParseJson(configJson, config) && config.is_object()) {
        pkg.name = JsonStr(config, "name");
        pkg.version = JsonStr(config, "version");
        auto install = config.find("install");
        auto links = install != config.end() && install->is_object() ? install->find("links") : config.end();
        if (install != config.end() && install->is_object() && links != install->end() && links->is_array()) {
            for (const auto &link : *links) {
                const std::string target = JsonStr(link, "target");
                if (!target.empty()) {
                    pkg.links.push_back(target + " -> " + JsonStr(link, "source"));
                }
            }
        }
    }
}

void ReadHnpPackages(const std::string &hapPath, const Json &module, std::vector<HnpPackage> &out)
{
    out.clear();
    auto list = module.find("hnpPackages");
    if (list == module.end() || !list->is_array()) {
        return;
    }
    for (const auto &item : *list) {
        HnpPackage pkg;
        pkg.package = JsonStr(item, "package");
        pkg.type = JsonStr(item, "type");
        if (pkg.package.empty()) {
            continue;
        }
        std::string data;
        std::string ignored;
        for (const char *abi : {"arm64-v8a", "x86_64"}) {
            const std::string entry = std::string("hnp/") + abi + "/" + pkg.package;
            if (ReadZipEntry(hapPath, entry.c_str(), data, ignored, kMaxHnpBytes)) {
                break;
            }
            data.clear();
        }
        pkg.size = static_cast<long long>(data.size());
        ParseHnp(data, pkg);
        out.push_back(pkg);
    }
}

bool ReadHapMeta(const std::string &hapPath, HapMeta &meta, std::string &err)
{
    std::string text;
    if (!ReadZipEntry(hapPath, "module.json", text, err)) {
        return false;
    }
    Json root;
    if (!ParseJson(text, root) || !root.is_object()) {
        err = "module.json is not valid JSON";
        return false;
    }
    auto app = root.find("app");
    if (app != root.end()) {
        meta.bundleName = JsonStr(*app, "bundleName");
        meta.versionName = JsonStr(*app, "versionName");
        meta.versionCode = std::atoll(JsonStr(*app, "versionCode").c_str());
        meta.minApiVersion = std::atoi(JsonStr(*app, "minAPIVersion").c_str());
        meta.targetApiVersion = std::atoi(JsonStr(*app, "targetAPIVersion").c_str());
    }
    meta.requestPermissions.clear();
    auto module = root.find("module");
    if (module != root.end() && module->is_object()) {
        meta.mainElement = JsonStr(*module, "mainElement");
        ReadHnpPackages(hapPath, *module, meta.hnpPackages);
        auto perms = module->find("requestPermissions");
        if (perms != module->end() && perms->is_array()) {
            for (const auto &item : *perms) {
                const std::string name = Trim(JsonStr(item, "name"));
                if (!name.empty()) {
                    meta.requestPermissions.push_back(name);
                }
            }
        }
    }
    if (meta.bundleName.empty()) {
        err = "bundleName not found in module.json";
        return false;
    }
    return true;
}

bool IsAppPackage(const std::string &path)
{
    std::string data;
    std::string ignored;
    return !ReadZipEntry(path, "module.json", data, ignored) && ReadZipEntry(path, "pack.info", data, ignored);
}

bool ExtractAppModules(const std::string &appPath, const std::string &outDir, const std::string &deviceType,
                       std::vector<AppModule> &modules, std::string &err)
{
    modules.clear();
    std::string text;
    Json root;
    if (!ReadZipEntry(appPath, "pack.info", text, err) || !ParseJson(text, root) || !root.is_object()) {
        if (err.empty()) {
            err = "pack.info is not valid JSON";
        }
        return false;
    }
    auto packages = root.find("packages");
    if (packages == root.end() || !packages->is_array()) {
        err = "pack.info has no packages";
        return false;
    }
    if (!MakeDirs(outDir, 0700)) {
        err = "create " + outDir + " failed";
        return false;
    }
    std::vector<std::string> skipped;
    for (const auto &item : *packages) {
        AppModule module;
        module.name = JsonStr(item, "name");
        module.moduleType = JsonStr(item, "moduleType");
        auto types = item.find("deviceType");
        if (types != item.end() && types->is_array()) {
            for (const auto &type : *types) {
                if (type.is_string()) {
                    module.deviceTypes.push_back(type.get<std::string>());
                }
            }
        }
        if (module.name.empty()) {
            continue;
        }
        if (!deviceType.empty() && std::find(module.deviceTypes.begin(), module.deviceTypes.end(), deviceType) ==
                                       module.deviceTypes.end()) {
            skipped.push_back(module.name);
            continue;
        }
        const std::vector<std::string> names = module.moduleType == "shared" ?
            std::vector<std::string>{module.name + ".hsp", module.name + ".hap"} :
            std::vector<std::string>{module.name + ".hap", module.name + ".hsp"};
        std::string data;
        std::string fileName;
        for (const auto &name : names) {
            std::string ignored;
            if (ReadZipEntry(appPath, name.c_str(), data, ignored, kMaxModuleBytes)) {
                fileName = name;
                break;
            }
        }
        if (fileName.empty()) {
            err = "pack.info lists " + module.name + " but the .app does not contain it";
            return false;
        }
        module.path = outDir + "/" + fileName;
        if (!WriteFile(module.path, data, err, 0644)) {
            return false;
        }
        modules.push_back(module);
    }
    std::stable_sort(modules.begin(), modules.end(), [](const AppModule &a, const AppModule &b) {
        return (a.moduleType == "entry") > (b.moduleType == "entry");
    });
    if (modules.empty() || modules.front().moduleType != "entry") {
        err = deviceType.empty() ? "the .app has no entry module" :
            "the .app has no entry module for device type " + deviceType;
        return false;
    }
    return true;
}

// ---- .app 回包：把签名后的模块和原始 pack.info / pac.json 打成 stored zip ----
namespace {

void PutLe16(std::string &out, uint32_t value)
{
    out.push_back(static_cast<char>(value & 0xff));
    out.push_back(static_cast<char>((value >> 8) & 0xff));
}

void PutLe32(std::string &out, uint32_t value)
{
    for (int i = 0; i < 4; i++) {
        out.push_back(static_cast<char>((value >> (8 * i)) & 0xff));
    }
}

// 逐块读文件算 CRC32 与大小：模块可达上百 MB，不整个读进内存
bool FileCrc32(const std::string &path, uint32_t &crc, uint32_t &size, std::string &err)
{
    FILE *in = fopen(path.c_str(), "rb");
    if (in == nullptr) {
        err = "open " + path + " failed";
        return false;
    }
    std::vector<char> buffer(256 * 1024);
    crc = crc32(0L, Z_NULL, 0);
    size = 0;
    for (;;) {
        const size_t n = fread(buffer.data(), 1, buffer.size(), in);
        if (n > 0) {
            crc = crc32(crc, reinterpret_cast<const Bytef *>(buffer.data()), static_cast<uInt>(n));
            size += static_cast<uint32_t>(n);
            if (size < n) {
                fclose(in);
                err = path + " is too large for a zip entry";
                return false;
            }
        }
        if (n < buffer.size()) {
            const bool bad = ferror(in) != 0;
            fclose(in);
            if (bad) {
                err = "read " + path + " failed";
                return false;
            }
            return true;
        }
    }
}

bool FileAppendTo(FILE *out, const std::string &path, std::string &err)
{
    FILE *in = fopen(path.c_str(), "rb");
    if (in == nullptr) {
        err = "open " + path + " failed";
        return false;
    }
    std::vector<char> buffer(256 * 1024);
    for (;;) {
        const size_t n = fread(buffer.data(), 1, buffer.size(), in);
        if (n > 0 && fwrite(buffer.data(), 1, n, out) != n) {
            fclose(in);
            err = "write failed";
            return false;
        }
        if (n < buffer.size()) {
            const bool bad = ferror(in) != 0;
            fclose(in);
            if (bad) {
                err = "read " + path + " failed";
                return false;
            }
            return true;
        }
    }
}

} // namespace

bool PackApp(const std::string &sourceApp, const std::vector<std::string> &moduleFiles,
             const std::string &outPath, std::string &err)
{
    if (moduleFiles.empty()) {
        err = "no module to pack";
        return false;
    }
    std::string packInfo;
    if (!ReadZipEntry(sourceApp, "pack.info", packInfo, err)) {
        return false;
    }
    std::string pacJson;
    std::string ignored;
    if (!ReadZipEntry(sourceApp, "pac.json", pacJson, ignored)) {
        pacJson = "{\"dataProcess\":[],\"specialAPIs\":[]}";
    }
    struct Item {
        std::string name;
        std::string file;         // 文件条目：签名后的模块
        const std::string *data;  // 内存条目：pack.info / pac.json
    };
    std::vector<Item> items;
    for (const std::string &file : moduleFiles) {
        Item item;
        item.name = file.substr(file.find_last_of('/') + 1);
        item.file = file;
        item.data = nullptr;
        items.push_back(item);
    }
    items.push_back(Item{"pack.info", "", &packInfo});
    items.push_back(Item{"pac.json", "", &pacJson});

    const uint16_t dosDate = 0x0021;  // 1980-01-01，与打包工具一致
    FILE *out = fopen(outPath.c_str(), "wb");
    if (out == nullptr) {
        err = "create " + outPath + " failed";
        return false;
    }
    bool ok = true;
    std::string central;
    for (const Item &item : items) {
        if (item.name.empty() || item.name.size() > 0xffff) {
            err = "bad zip entry name: " + item.name;
            ok = false;
            break;
        }
        uint32_t crc = 0;
        uint32_t size = 0;
        if (item.data != nullptr) {
            size = static_cast<uint32_t>(item.data->size());
            crc = crc32(0L, Z_NULL, 0);
            if (size > 0) {
                crc = crc32(crc, reinterpret_cast<const Bytef *>(item.data->data()), static_cast<uInt>(size));
            }
        } else if (!FileCrc32(item.file, crc, size, err)) {
            ok = false;
            break;
        }
        const uint32_t offset = static_cast<uint32_t>(ftell(out));
        std::string header;
        PutLe32(header, 0x04034b50);   // local file header
        PutLe16(header, 20);           // version needed
        PutLe16(header, 0);            // flags
        PutLe16(header, 0);            // method: stored
        PutLe16(header, 0);            // time
        PutLe16(header, dosDate);
        PutLe32(header, crc);
        PutLe32(header, size);
        PutLe32(header, size);
        PutLe16(header, static_cast<uint32_t>(item.name.size()));
        PutLe16(header, 0);            // extra length
        header += item.name;
        bool written = fwrite(header.data(), 1, header.size(), out) == header.size();
        if (written && item.data != nullptr) {
            written = size == 0 || fwrite(item.data->data(), 1, size, out) == size;
        } else if (written && !FileAppendTo(out, item.file, err)) {
            written = false;
        }
        if (!written) {
            if (err.empty()) {
                err = "write " + outPath + " failed";
            }
            ok = false;
            break;
        }
        std::string entry;
        PutLe32(entry, 0x02014b50);    // central directory header
        PutLe16(entry, 20);            // version made by
        PutLe16(entry, 20);            // version needed
        PutLe16(entry, 0);             // flags
        PutLe16(entry, 0);             // method
        PutLe16(entry, 0);             // time
        PutLe16(entry, dosDate);
        PutLe32(entry, crc);
        PutLe32(entry, size);
        PutLe32(entry, size);
        PutLe16(entry, static_cast<uint32_t>(item.name.size()));
        PutLe16(entry, 0);             // extra
        PutLe16(entry, 0);             // comment
        PutLe16(entry, 0);             // disk start
        PutLe16(entry, 0);             // internal attrs
        PutLe32(entry, 0);             // external attrs
        PutLe32(entry, offset);
        entry += item.name;
        central += entry;
    }
    if (ok) {
        const uint32_t centralOffset = static_cast<uint32_t>(ftell(out));
        std::string end;
        PutLe32(end, 0x06054b50);      // end of central directory
        PutLe16(end, 0);
        PutLe16(end, 0);
        PutLe16(end, static_cast<uint32_t>(items.size()));
        PutLe16(end, static_cast<uint32_t>(items.size()));
        PutLe32(end, static_cast<uint32_t>(central.size()));
        PutLe32(end, centralOffset);
        PutLe16(end, 0);
        if (fwrite(central.data(), 1, central.size(), out) != central.size() ||
            fwrite(end.data(), 1, end.size(), out) != end.size()) {
            err = "write " + outPath + " failed";
            ok = false;
        }
    }
    if (fclose(out) != 0 && ok) {
        err = "close " + outPath + " failed";
        ok = false;
    }
    if (ok) {
        chmod(outPath.c_str(), 0644);
    }
    return ok;
}

} // namespace hda
