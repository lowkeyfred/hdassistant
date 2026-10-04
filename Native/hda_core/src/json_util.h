#ifndef HDA_JSON_UTIL_H
#define HDA_JSON_UTIL_H

#include <string>

#include "nlohmann/json.hpp"

namespace hda {

using Json = nlohmann::json;

inline bool ParseJson(const std::string &text, Json &out)
{
    out = Json::parse(text, nullptr, false);
    return !out.is_discarded();
}

// Reads a string or number field as text; returns "" when absent.
inline std::string JsonStr(const Json &obj, const char *key)
{
    if (!obj.is_object()) {
        return "";
    }
    auto it = obj.find(key);
    if (it == obj.end()) {
        return "";
    }
    if (it->is_string()) {
        return it->get<std::string>();
    }
    if (it->is_number_integer()) {
        return std::to_string(it->get<long long>());
    }
    if (it->is_number()) {
        return it->dump();
    }
    return "";
}

inline std::string Compact(const std::string &text, size_t limit = 320)
{
    std::string out;
    bool space = false;
    for (char c : text) {
        if (c == '\r' || c == '\n' || c == '\t' || c == ' ') {
            if (!space && !out.empty()) {
                out.push_back(' ');
            }
            space = true;
        } else {
            out.push_back(c);
            space = false;
        }
        if (out.size() > limit) {
            out += "...";
            break;
        }
    }
    return out;
}

} // namespace hda

#endif // HDA_JSON_UTIL_H
