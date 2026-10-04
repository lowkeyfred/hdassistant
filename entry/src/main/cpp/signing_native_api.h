#ifndef SIGNING_NATIVE_API_H
#define SIGNING_NATIVE_API_H

#include <cstddef>

extern "C" {
int SigningNativeGenerateKeystore(const char *alias, const char *password, const char *subject, const char *p12Path,
                                  char *outBuf, size_t outBufLen);
int SigningNativeGenerateCsr(const char *p12Path, const char *password, const char *subject, const char *csrPath,
                             char *outBuf, size_t outBufLen);
int SigningNativeImportCertificate(const char *p12Path, const char *password, const char *certPath,
                                   const char *outputP12Path, char *outBuf, size_t outBufLen);
}

#endif
