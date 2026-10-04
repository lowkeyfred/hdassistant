// Embedding API for the official hdc host (Native/hdc/src), used by the HAP (server child process,
// in-app client) and the hda CLI. Built into hdc_core (Native/hdc/hdc.cmake).
#ifndef HDA_HDC_EMBED_H
#define HDA_HDC_EMBED_H

#include <string>

namespace HdcEmbed {

// Base::InitProcess (once per process) + log level (0 fatal .. 5 all). Call before anything else.
void Init(int logLevel);

std::string Version();

// Host RSA key file (its public key is "<path>.pub"); default is $HOME/.harmony/hdckey.
void SetHostKeyPath(const std::string &path);

// UDS socket the server also listens on (OHOS hosts always do). Default
// /data/hdc/hdc_debug/hdc_server is the system/terminal hdc's; give each embedder its own.
// Must stay under 108 bytes (sun_path).
void SetServerSocket(const std::string &path);

// USB device discovery of the server (default on). Turn off where another hdc server on this
// machine owns the USB devices. Call before RunServer.
void SetUsbEnabled(bool enabled);

// Runs an `hdc -m` server listening on listen ("::ffff:127.0.0.1:<port>"); blocks until killed.
// The server lock file lives in $HOME, so set HOME to a writable directory first.
int RunServer(const std::string &listen);

// Runs one `hdc [-t connectKey] <command>` against the server at listen; output goes to
// stdout/stderr. Never starts a server. Not reentrant (hdc keeps the options in a global).
int RunClient(const std::string &command, const std::string &listen, const std::string &connectKey);

}  // namespace HdcEmbed

#endif  // HDA_HDC_EMBED_H
