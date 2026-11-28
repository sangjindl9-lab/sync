import Flutter
import UIKit

/// Share Extension 이 App Group 컨테이너에 넣어 둔 항목을 앱으로 넘겨받는다.
/// 확장은 네트워크를 쓰지 않고 파일 복사와 목록(manifest.json) 기록만 한다.
@main
@objc class AppDelegate: FlutterAppDelegate {
  static let appGroup = "group.kr.eumsoft.baroieum"
  private var shareChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    if let controller = window?.rootViewController as? FlutterViewController {
      let channel = FlutterMethodChannel(name: "kr.eumsoft.baroieum/share", binaryMessenger: controller.binaryMessenger)
      channel.setMethodCallHandler { [weak self] call, result in
        if call.method == "takePending" {
          DispatchQueue.global(qos: .userInitiated).async {
            let items = self?.takePending() ?? []
            DispatchQueue.main.async { result(items) }
          }
        } else {
          result(FlutterMethodNotImplemented)
        }
      }
      shareChannel = channel
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  /// 앱 그룹 컨테이너의 share_inbox/<묶음>/manifest.json 을 읽어 앱 캐시로 옮긴다.
  private func takePending() -> [[String: Any]] {
    let fm = FileManager.default
    guard let container = fm.containerURL(forSecurityApplicationGroupIdentifier: AppDelegate.appGroup) else { return [] }
    let inbox = container.appendingPathComponent("share_inbox", isDirectory: true)
    guard let batches = try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil) else { return [] }
    let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("share_inbox", isDirectory: true)
    var out: [[String: Any]] = []
    for batch in batches {
      let manifest = batch.appendingPathComponent("manifest.json")
      guard let data = try? Data(contentsOf: manifest),
            let entries = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { continue }
      let dest = caches.appendingPathComponent(batch.lastPathComponent, isDirectory: true)
      try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
      for var entry in entries {
        if entry["type"] as? String == "file", let file = entry["file"] as? String, entry["error"] == nil {
          let from = batch.appendingPathComponent(file)
          let to = dest.appendingPathComponent(file)
          do {
            try? fm.removeItem(at: to)
            try fm.moveItem(at: from, to: to)
            entry["path"] = to.path
          } catch {
            entry["path"] = ""
            entry["error"] = "공유된 항목을 읽을 수 없습니다."
          }
        }
        entry.removeValue(forKey: "file")
        out.append(entry)
      }
      try? fm.removeItem(at: batch)
    }
    return out
  }

  override func applicationDidBecomeActive(_ application: UIApplication) {
    super.applicationDidBecomeActive(application)
    shareChannel?.invokeMethod("onShare", arguments: nil)
  }
}
