#ifndef HAPSIGNTOOL_CPP_BRIDGE_H
#define HAPSIGNTOOL_CPP_BRIDGE_H

#include <cstddef>

// Detect signature presence only; the device installer verifies its validity and trust.
bool HapsigntoolCppHasSignature(const char *path);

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
                          size_t outputLen);

#endif // HAPSIGNTOOL_CPP_BRIDGE_H
