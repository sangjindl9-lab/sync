import UIKit
import UniformTypeIdentifiers

/// 바로이음 Share Extension.
/// 공유된 항목을 App Group 컨테이너로 복사하고 목록을 남긴 뒤 "바로이음 앱을 열면 전송됩니다"를 보여 준다.
/// 확장 실행 시간과 메모리가 제한되므로 여기서는 업로드하지 않는다.
class ShareViewController: UIViewController {
  private let appGroup = "group.kr.eumsoft.baroieum"
  private let label = UILabel()
  private let button = UIButton(type: .system)
  private let spinner = UIActivityIndicatorView(style: .large)

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    label.text = "항목을 준비하는 중…"
    label.numberOfLines = 0
    label.textAlignment = .center
    label.font = .preferredFont(forTextStyle: .title3)
    label.adjustsFontForContentSizeCategory = true
    button.setTitle("확인", for: .normal)
    button.titleLabel?.font = .preferredFont(forTextStyle: .headline)
    button.isHidden = true
    button.addTarget(self, action: #selector(done), for: .touchUpInside)
    let stack = UIStackView(arrangedSubviews: [spinner, label, button])
    stack.axis = .vertical
    stack.spacing = 20
    stack.alignment = .center
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
    ])
    spinner.startAnimating()
    collect()
  }

  @objc private func done() {
    extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
  }

  private func collect() {
    let fm = FileManager.default
    guard let container = fm.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else {
      finish(saved: 0, failed: 1)
      return
    }
    let batch = container.appendingPathComponent("share_inbox/\(UUID().uuidString)", isDirectory: true)
    try? fm.createDirectory(at: batch, withIntermediateDirectories: true)

    let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
    var entries: [[String: Any]] = []
    let lock = NSLock()
    let group = DispatchGroup()

    for provider in providers {
      group.enter()
      if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) || !(provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) || provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)) {
        // 파일(사진·동영상·PDF·일반 파일): 접근 권한이 있는 동안 컨테이너로 복사한다.
        let type = provider.registeredTypeIdentifiers.first ?? UTType.data.identifier
        provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
          var entry: [String: Any] = ["type": "file", "name": provider.suggestedName ?? url?.lastPathComponent ?? "공유 파일"]
          if let url = url {
            let name = url.lastPathComponent
            entry["name"] = name
            entry["mime"] = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
            let stored = "\(UUID().uuidString.prefix(8))_\(name)"
            do {
              try fm.copyItem(at: url, to: batch.appendingPathComponent(stored))
              entry["file"] = stored
            } catch {
              entry["error"] = "공유된 항목을 복사하지 못했습니다."
            }
          } else {
            entry["error"] = "공유된 항목을 읽을 수 없습니다."
          }
          lock.lock(); entries.append(entry); lock.unlock()
          group.leave()
        }
      } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
        provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
          if let url = item as? URL {
            lock.lock(); entries.append(["type": "text", "text": url.absoluteString]); lock.unlock()
          }
          group.leave()
        }
      } else {
        provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
          if let text = item as? String {
            lock.lock(); entries.append(["type": "text", "text": text]); lock.unlock()
          }
          group.leave()
        }
      }
    }

    group.notify(queue: .main) {
      let failed = entries.filter { $0["error"] != nil }.count
      if let data = try? JSONSerialization.data(withJSONObject: entries) {
        try? data.write(to: batch.appendingPathComponent("manifest.json"), options: .atomic)
      }
      self.finish(saved: entries.count - failed, failed: failed)
    }
  }

  private func finish(saved: Int, failed: Int) {
    spinner.stopAnimating()
    spinner.isHidden = true
    var message = saved > 0 ? "바로이음 앱을 열면 전송됩니다\n(\(saved)개 준비됨)" : "보낼 수 있는 항목이 없습니다"
    if failed > 0 { message += "\n복사하지 못한 항목 \(failed)개는 앱에서 따로 표시됩니다" }
    label.text = message
    button.isHidden = false
    UIAccessibility.post(notification: .announcement, argument: message)
  }
}
