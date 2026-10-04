// Shim for OHOS::system parameters (c_utils/begetutil are not in the NDK).
// Apps cannot read persist.hdc.* anyway, so every lookup yields the default.
#ifndef HDA_SHIM_PARAMETERS_H
#define HDA_SHIM_PARAMETERS_H
#include <string>
namespace OHOS {
namespace system {
inline std::string GetParameter(const std::string &key, const std::string &def)
{
    (void)key;
    return def;
}
}  // namespace system
}  // namespace OHOS
#endif
