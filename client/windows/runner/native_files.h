#ifndef BAROIEUM_NATIVE_FILES_H_
#define BAROIEUM_NATIVE_FILES_H_
#include <windows.h>
#include <string>

namespace baroieum {
std::string DefaultReceiveFolder();
struct CommitResult {
  std::string path;
  std::string error;
};
CommitResult ValidateReceiveFolder(const std::string& folder_path,
                                   bool create_if_missing);
CommitResult CommitVerifiedFile(const std::string& temporary_path,
                                const std::string& final_path);
bool ReadKeepInTray();
bool ReadStartOnLogin();
bool WriteKeepInTray(bool enabled);
bool WriteStartOnLogin(bool enabled);
}
#endif
