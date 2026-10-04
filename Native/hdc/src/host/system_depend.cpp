/*
 * HDA: replaces upstream system_depend.cpp, which reads system parameters through begetutil
 * (not part of the public NDK). An app cannot read persist.hdc.* anyway, so every lookup misses.
 */
#include "system_depend.h"

namespace Hdc {
namespace SystemDepend {
bool GetDevItem(const char *key, string &out, const char *preDefine)
{
    (void)key;
    if (preDefine != nullptr) {
        out = preDefine;
    }
    return false;
}
}  // namespace SystemDepend
}  // namespace Hdc
