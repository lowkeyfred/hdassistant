// HAP metadata from module.json (stage model), plus label / icon resolved through resources.index.
#include "hda/core.h"

#include <algorithm>
#include <cctype>
#include <cstdlib>
#include <cstring>
#include <map>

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
        } else if (out.size() > kMaxModuleJsonBytes) {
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

const size_t kMaxHnpBytes = 512u * 1024u * 1024u;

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

} // namespace hda
