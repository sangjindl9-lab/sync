#include "native_files.h"

#include <shlobj.h>

#include <algorithm>
#include <cwctype>
#include <filesystem>
#include <utility>
#include <vector>

namespace {
namespace fs = std::filesystem;
constexpr wchar_t kRunKey[] = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr wchar_t kPrefsKey[] = L"Software\\EumSoftware\\BaroIeum";
constexpr wchar_t kAppValue[] = L"BaroIeum";
constexpr wchar_t kTrayValue[] = L"KeepInTray";

class FileHandle {
 public:
  explicit FileHandle(HANDLE handle) : handle_(handle) {}
  FileHandle(const FileHandle&) = delete;
  FileHandle& operator=(const FileHandle&) = delete;
  FileHandle(FileHandle&& other) noexcept
      : handle_(std::exchange(other.handle_, INVALID_HANDLE_VALUE)) {}
  ~FileHandle() {
    if (valid()) CloseHandle(handle_);
  }
  bool valid() const { return handle_ != INVALID_HANDLE_VALUE; }
  HANDLE get() const { return handle_; }

 private:
  HANDLE handle_;
};

std::wstring Wide(const std::string& value) {
  if (value.empty() || value.find('\0') != std::string::npos ||
      value.size() > 32000) return {};
  const auto length = static_cast<int>(value.size());
  const int size =
      MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.data(), length,
                          nullptr, 0);
  if (size <= 0 || size > 32000) return {};
  std::wstring result(static_cast<size_t>(size), L'\0');
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.data(), length,
                         result.data(), size) != size) return {};
  return result;
}

std::string Utf8(const std::wstring& value) {
  if (value.empty() || value.size() > 32767) return {};
  const int length = static_cast<int>(value.size());
  const int size = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS,
                                       value.data(), length, nullptr, 0,
                                       nullptr, nullptr);
  if (!size) return {};
  std::string result(static_cast<size_t>(size), '\0');
  if (WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS,
                          value.data(), length, result.data(), size,
                          nullptr, nullptr) != size) return {};
  return result;
}

bool IsSafeComponent(const std::wstring& component) {
  if (component.empty() || component.size() > 255 || component == L"." ||
      component == L".." || component.back() == L'.' ||
      component.back() == L' ' ||
      component.find_first_of(L"\\/:*?\"<>|") != std::wstring::npos) return false;
  if (std::any_of(component.begin(), component.end(),
                  [](wchar_t c) { return c < 32; })) return false;
  std::wstring base = component.substr(0, component.find(L'.'));
  while (!base.empty() && base.back() == L' ') base.pop_back();
  std::transform(base.begin(), base.end(), base.begin(),
                 [](wchar_t c) { return static_cast<wchar_t>(std::towupper(c)); });
  if (base == L"CON" || base == L"PRN" || base == L"AUX" ||
      base == L"NUL" || base == L"CONIN$" || base == L"CONOUT$") return false;
  if (base.size() == 4 &&
      (base.compare(0, 3, L"COM") == 0 || base.compare(0, 3, L"LPT") == 0) &&
      std::wstring(L"123456789\u00B9\u00B2\u00B3").find(base[3]) != std::wstring::npos) {
    return false;
  }
  return true;
}

fs::path LocalAbsolutePath(std::wstring value) {
  // Reject UNC/native device paths and all alternate data streams.
  if (value.size() < 4 || !((value[0] >= L'A' && value[0] <= L'Z') ||
      (value[0] >= L'a' && value[0] <= L'z')) || value[1] != L':' ||
      (value[2] != L'\\' && value[2] != L'/')) return {};
  fs::path p = fs::path(std::move(value)).make_preferred();
  if (!p.is_absolute() || p.root_name().native().size() != 2) return {};
  for (const auto& component : p.relative_path()) {
    if (!IsSafeComponent(component.native())) return {};
  }
  return p;
}

std::wstring Extended(const fs::path& path) {
  return L"\\\\?\\" + path.native();
}

const char* ErrorCode(DWORD error) {
  if (error == ERROR_ALREADY_EXISTS || error == ERROR_FILE_EXISTS)
    return "FILE_EXISTS";
  if (error == ERROR_DISK_FULL || error == ERROR_HANDLE_DISK_FULL)
    return "DISK_FULL";
  return "FOLDER_ACCESS_DENIED";
}

const char* PinFolder(const fs::path& folder,
                      std::vector<FileHandle>& ancestors) {
  fs::path running = folder.root_path();
  const UINT drive = GetDriveTypeW(running.c_str());
  if (drive != DRIVE_FIXED && drive != DRIVE_REMOVABLE)
    return "FOLDER_ACCESS_DENIED";
  for (const auto& component : folder.relative_path()) {
    running /= component;
    FileHandle handle(CreateFileW(Extended(running).c_str(),
                                  FILE_READ_ATTRIBUTES, FILE_SHARE_READ,
                                  nullptr, OPEN_EXISTING,
                                  FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
                                  nullptr));
    if (!handle.valid()) return ErrorCode(GetLastError());
    BY_HANDLE_FILE_INFORMATION info{};
    if (!GetFileInformationByHandle(handle.get(), &info) ||
        !(info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) ||
        (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT))
      return "FOLDER_ACCESS_DENIED";
    ancestors.emplace_back(std::move(handle));
  }
  return nullptr;
}
}

namespace baroieum {
std::string DefaultReceiveFolder() {
  PWSTR desktop = nullptr;
  const HRESULT hr = SHGetKnownFolderPath(FOLDERID_Desktop, KF_FLAG_DEFAULT,
                                           nullptr, &desktop);
  if (FAILED(hr) || !desktop) {
    CoTaskMemFree(desktop);
    return {};
  }
  fs::path result = fs::path(desktop) / L"\uD734\uB300\uD3F0\uC5D0\uC11C \uBC1B\uC740 \uD30C\uC77C";
  CoTaskMemFree(desktop);
  return Utf8(result.native());
}

CommitResult ValidateReceiveFolder(const std::string& folder_path,
                                  bool create_if_missing) {
  const fs::path folder = LocalAbsolutePath(Wide(folder_path));
  if (folder.empty()) return {{}, "FOLDER_ACCESS_DENIED"};
  std::vector<FileHandle> ancestors;
  if (!create_if_missing) {
    if (const auto err = PinFolder(folder, ancestors)) return {{}, err};
  } else {
    if (const auto err = PinFolder(folder.parent_path(), ancestors)) return {{}, err};
    if (!CreateDirectoryW(Extended(folder).c_str(), nullptr)) {
      const auto err = GetLastError();
      if (err != ERROR_ALREADY_EXISTS) return {{}, ErrorCode(err)};
    }
    if (const auto err = PinFolder(folder, ancestors)) return {{}, err};
  }
  return {Utf8(folder.native()), {}};
}

CommitResult CommitVerifiedFile(const std::string& temporary_path,
                                const std::string& final_path) {
  const fs::path source = LocalAbsolutePath(Wide(temporary_path));
  const fs::path dest = LocalAbsolutePath(Wide(final_path));
  if (source.empty() || dest.empty()) return {{}, "FOLDER_ACCESS_DENIED"};
  const auto src_parent = source.parent_path().native();
  const auto dst_parent = dest.parent_path().native();
  // Same directory is required, not just same drive. Pin handles without
  // FILE_SHARE_DELETE or FILE_SHARE_WRITE, rejecting reparse points at every
  // component, so directories cannot be replaced while the rename is pending.
  if (CompareStringOrdinal(src_parent.c_str(), -1, dst_parent.c_str(), -1,
                           FALSE) != CSTR_EQUAL ||
      CompareStringOrdinal(source.filename().c_str(), -1, dest.filename().c_str(), -1,
                           TRUE) == CSTR_EQUAL) return {{}, "FOLDER_ACCESS_DENIED"};

  std::vector<FileHandle> ancestors;
  if (const auto err = PinFolder(dest.parent_path(), ancestors))
    return {{}, err};
  // Guard against substituted files/symlinks. Source and destination are
  // app-created same-directory staging/journal paths. Verification is done
  // upstream; this handle denies concurrent content writes during rename.
  const auto source_name = Extended(source);
  FileHandle file(CreateFileW(source_name.c_str(), GENERIC_READ | GENERIC_WRITE | DELETE,
                              FILE_SHARE_READ, nullptr, OPEN_EXISTING,
                              FILE_FLAG_OPEN_REPARSE_POINT, nullptr));
  if (!file.valid()) return {{}, ErrorCode(GetLastError())};
  BY_HANDLE_FILE_INFORMATION info{};
  if (!GetFileInformationByHandle(file.get(), &info) || info.nNumberOfLinks != 1 ||
      (info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)))
    return {{}, "FOLDER_ACCESS_DENIED"};
  if (!FlushFileBuffers(file.get())) return {{}, ErrorCode(GetLastError())};

  const auto target = Extended(dest);
  if (GetFileAttributesW(target.c_str()) != INVALID_FILE_ATTRIBUTES)
    return {{}, "FILE_EXISTS"};
  const std::string committed = Utf8(dest.native());
  if (committed.empty()) return {{}, "FOLDER_ACCESS_DENIED"};
  const auto name_bytes = static_cast<DWORD>(target.size() * sizeof(wchar_t));
  const auto size = sizeof(FILE_RENAME_INFO) + static_cast<size_t>(name_bytes);
  std::vector<unsigned char> buffer(size, 0);
  auto* rename = reinterpret_cast<FILE_RENAME_INFO*>(buffer.data());
  rename->ReplaceIfExists = FALSE;
  rename->RootDirectory = nullptr;
  rename->FileNameLength = name_bytes;
  std::copy(target.begin(), target.end(), rename->FileName);
  if (!SetFileInformationByHandle(file.get(), FileRenameInfo, rename,
                                  static_cast<DWORD>(size)))
    return {{}, ErrorCode(GetLastError())};
  return {committed, {}};
}

bool ReadKeepInTray() {
  DWORD flag = 0;
  DWORD size = sizeof(flag);
  return RegGetValueW(HKEY_CURRENT_USER, kPrefsKey, kTrayValue, RRF_RT_REG_DWORD,
                      nullptr, &flag, &size) == ERROR_SUCCESS && flag == 1;
}

bool ReadStartOnLogin() {
  DWORD size = 0;
  return RegGetValueW(HKEY_CURRENT_USER, kRunKey, kAppValue, RRF_RT_REG_SZ,
                      nullptr, nullptr, &size) == ERROR_SUCCESS && size > sizeof(wchar_t);
}

bool WriteKeepInTray(bool enabled) {
  DWORD flag = enabled ? 1 : 0;
  return RegSetKeyValueW(HKEY_CURRENT_USER, kPrefsKey, kTrayValue, REG_DWORD,
                         &flag, sizeof(flag)) == ERROR_SUCCESS;
}

bool WriteStartOnLogin(bool enabled) {
  if (!enabled) {
    const LSTATUS result = RegDeleteKeyValueW(HKEY_CURRENT_USER, kRunKey, kAppValue);
    return result == ERROR_SUCCESS || result == ERROR_FILE_NOT_FOUND;
  }
  std::wstring executable(32768, L'\0');
  const DWORD n = GetModuleFileNameW(nullptr, executable.data(),
                                     static_cast<DWORD>(executable.size()));
  if (!n || n >= executable.size()) return false;
  executable.resize(n);
  std::wstring command = L"\"" + executable + L"\"";
  if (command.size() >= 260) return false;
  const auto bytes = static_cast<DWORD>((command.size() + 1) * sizeof(wchar_t));
  return RegSetKeyValueW(HKEY_CURRENT_USER, kRunKey, kAppValue, REG_SZ,
                         command.c_str(), bytes) == ERROR_SUCCESS;
}
}
