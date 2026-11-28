#include "native_files.h"

#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <string>

namespace fs = std::filesystem;

int main() {
  if (baroieum::DefaultReceiveFolder().empty()) {
    std::cerr << "desktop known folder is unavailable\n";
    return 1;
  }
  const fs::path root = fs::temp_directory_path() /
      (L"baro-native-test-" + std::to_wstring(GetCurrentProcessId()) + L"-" +
       std::to_wstring(GetTickCount64()));
  fs::create_directory(root);
  struct Cleanup {
    const fs::path path;
    ~Cleanup() { std::error_code ec; fs::remove_all(path, ec); }
  } cleanup{root};

  const fs::path leaf = root / L"approved";
  if (baroieum::ValidateReceiveFolder(leaf.u8string(), false).error.empty() ||
      baroieum::ValidateReceiveFolder(leaf.u8string(), true).path != leaf.u8string() ||
      baroieum::ValidateReceiveFolder((root / L"missing" / L"child").u8string(), true).error.empty() ||
      !fs::is_directory(leaf)) {
    std::cerr << "safe folder validation and leaf creation failed\n";
    return 5;
  }

  const fs::path first = root / L".pending-123";
  const fs::path original = root / L"\uC0AC\uC9C4.jpg";
  const fs::path distinct = root / L"\uC0AC\uC9C4 (1).jpg";
  const fs::path reserved = root / L"CON.jpg";
  const fs::path stream = root / L"alternate.jpg:stream";
  const auto read = [](const fs::path& path) {
    std::ifstream input(path, std::ios::binary);
    return std::string(std::istreambuf_iterator<char>(input), {});
  };
  std::ofstream(first, std::ios::binary) << "verified payload";
  std::ofstream(original, std::ios::binary) << "keep original";

  auto commit = [](const fs::path& src, const fs::path& dst) {
    return baroieum::CommitVerifiedFile(src.u8string(), dst.u8string());
  };
  if (commit(first, original).error != "FILE_EXISTS" ||
      read(original) != "keep original" || read(first) != "verified payload") {
    std::cerr << "collision must preserve both files\n";
    return 2;
  }
  if (commit(first, reserved).error != "FOLDER_ACCESS_DENIED" ||
      commit(first, stream).error != "FOLDER_ACCESS_DENIED" ||
      commit(first, root / L".." / L"outside.jpg").error != "FOLDER_ACCESS_DENIED") {
    std::cerr << "reserved, stream and traversal paths must fail closed\n";
    return 3;
  }
  if (commit(first, distinct).path != distinct.u8string() ||
      fs::exists(first) || read(distinct) != "verified payload" ||
      read(original) != "keep original") {
    std::cerr << "verified original bytes were not committed to the new name\n";
    return 4;
  }
  return 0;
}
