#ifndef HDA_CLI_HDC_BACKEND_H
#define HDA_CLI_HDC_BACKEND_H

#include <string>
#include <sys/types.h>

namespace hda {
namespace cli {

// Runs the embedded hdc-lite server in a forked child (like `hdc -m`) and talks to it as a
// regular hdc client from this process. Fork happens before any thread exists.
class HdcBackend {
public:
    ~HdcBackend();

    // workDir: writable dir for hdc logs / temp files; keyPath: persistent host key file.
    bool Start(const std::string &workDir, const std::string &keyPath, const std::string &target, std::string &err);
    // Runs `hdc shell <command>` against the connected target and returns its output.
    bool Shell(const std::string &command, std::string &output, std::string &err);
    // Runs `hdc install -r <hap>`; output holds the hdc client messages.
    bool Install(const std::string &hapPath, std::string &output, std::string &err);
    void Stop();

private:
    bool RunClient(const std::string &command, std::string &output, std::string &err);

    pid_t serverPid_ = -1;
    std::string workDir_;
    std::string target_;
    std::string listen_;
};

} // namespace cli
} // namespace hda

#endif // HDA_CLI_HDC_BACKEND_H
