import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  private let shareQueue = DispatchQueue(label: "kr.eumsoft.baroieum.share")
  private var shareChannel: FlutterMethodChannel?
  private let shareId = try! NSRegularExpression(pattern: "^[a-f0-9-]{36}$")

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    let launched = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    if let root = window?.rootViewController as? FlutterViewController {
      let channel = FlutterMethodChannel(name: "kr.eumsoft.baroieum/transfer", binaryMessenger: root.binaryMessenger)
      shareChannel = channel
      channel.setMethodCallHandler { [weak self] call, result in
        guard let self = self else { return result(FlutterMethodNotImplemented) }
        guard ["takeSharedItems", "ackSharedItems"].contains(call.method) else { return result(FlutterMethodNotImplemented) }
        self.shareQueue.async {
          do {
            guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.kr.eumsoft.baroieum") else {
              throw NSError(domain: "ShareGroup", code: 1)
            }
            let dir = container.appendingPathComponent("IncomingShares", isDirectory: true)
            if call.method == "takeSharedItems" {
              let entries = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
              let values = entries.filter { $0.pathExtension == "json" && self.isShareId($0.deletingPathExtension().lastPathComponent) }.compactMap { item -> [String: String]? in
                guard let data = try? Data(contentsOf: item),
                      let dictionary = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
                var result = dictionary
                if let id = dictionary["shareId"], dictionary["file"] == "true", self.isShareId(id) {
                  result["file"] = nil
                  result["path"] = dir.appendingPathComponent(id + ".payload").path
                }
                return result
              }
              DispatchQueue.main.async { result(values) }
            } else {
              let arguments = call.arguments as? [String: Any]
              for id in (arguments?["ids"] as? [String] ?? []) where self.isShareId(id) {
                let payload = dir.appendingPathComponent(id + ".payload")
                let index = dir.appendingPathComponent(id + ".json")
                if FileManager.default.fileExists(atPath: payload.path) { try FileManager.default.removeItem(at: payload) }
                if FileManager.default.fileExists(atPath: index.path) { try FileManager.default.removeItem(at: index) }
              }
              DispatchQueue.main.async { result(nil) }
            }
          } catch {
            DispatchQueue.main.async { result(FlutterError(code: "SHARE_IO", message: "공유 폴더를 열거나 항목을 확인하지 못했습니다.", details: nil)) }
          }
        }
      }
    }
    return launched
  }

  override func applicationDidBecomeActive(_ application: UIApplication) {
    super.applicationDidBecomeActive(application)
    shareChannel?.invokeMethod("sharesAvailable", arguments: nil)
  }

  private func isShareId(_ value: String) -> Bool {
    shareId.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
  }
}
