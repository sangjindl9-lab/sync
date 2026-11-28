import UIKit
import UniformTypeIdentifiers
import Darwin

/// The extension never makes network requests or attempts to open its host app.
final class ShareViewController: UIViewController {
    private let status = UILabel()
    private let commit = UIButton(type: .system)
    private let cancel = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        status.text = "선택한 항목을 준비할까요? 바로동기화 앱에서 대상 기기를 선택하고 보낼 수 있습니다."
        status.numberOfLines = 0
        status.font = .preferredFont(forTextStyle: .body)
        status.adjustsFontForContentSizeCategory = true
        status.accessibilityTraits.insert(.updatesFrequently)
        commit.setTitle("공유 항목 준비", for: .normal)
        commit.addTarget(self, action: #selector(prepare), for: .touchUpInside)
        cancel.setTitle("취소", for: .normal)
        cancel.addTarget(self, action: #selector(close), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [status, commit, cancel])
        stack.axis = .vertical
        stack.spacing = 24
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            commit.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            cancel.heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
        ])
    }

    @objc private func close() {
        extensionContext?.completeRequest(returningItems: nil)
    }

    @objc private func prepare() {
        commit.isEnabled = false
        cancel.isEnabled = false
        status.text = "공유 항목을 복사하는 중입니다…"
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        let attributed = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).compactMap { $0.attributedContentText?.string }
        ShareStage.start(providers, fallback: attributed) { [weak self] message in
            DispatchQueue.main.async {
                self?.status.text = message
                self?.commit.isHidden = true
                self?.cancel.setTitle("닫기", for: .normal)
                self?.cancel.isEnabled = true
            }
        }
    }
}

private enum ShareStage {
    private static let access = DispatchQueue(label: "kr.eumsoft.baroieum.share.extension")
    private static let maxFile: Int64 = 1_073_741_824
    private static let maxBatch: Int64 = 2_147_483_648
    private static let maxLocal: Int64 = 5_368_709_120
    private static let fm = FileManager.default

    static func start(_ inputs: [NSItemProvider], fallback: [String], completion: @escaping (String) -> Void) {
        access.async {
            guard let group = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.kr.eumsoft.baroieum") else {
                completion("공유 저장소에 접근할 수 없습니다. 앱의 서명 및 공유 공간 설정을 확인해 주세요.")
                return
            }
            let dir = group.appendingPathComponent("IncomingShares", isDirectory: true)
            do { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
            catch { completion("공유 폴더를 준비하지 못했습니다."); return }
            let fd = open(dir.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
            guard fd >= 0 else { completion("공유 폴더를 열지 못했습니다."); return }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { Darwin.close(fd); completion("다른 공유 항목을 준비 중입니다. 잠시 후 다시 시도해 주세요."); return }
            let entries = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? []
            let cutoff = Date().addingTimeInterval(-86_400)
            for item in entries where item.pathExtension == "part" {
                if let date = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                   date < cutoff { try? fm.removeItem(at: item) }
            }
            let slots = max(0, 500 - entries.filter { $0.pathExtension == "json" }.count)
            let remaining = max(0, maxLocal - entries.filter { $0.pathExtension == "payload" }.reduce(Int64(0)) {
                $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            })
            var done = 0
            var errors = max(0, inputs.count - min(100, slots))
            var written: Int64 = 0
            let providers = Array(inputs.prefix(min(100, slots)))
            func finish() {
                flock(fd, LOCK_UN)
                Darwin.close(fd)
                completion(done > 0 ? "준비됨 \(done)개 · 실패 \(errors)개. 닫은 뒤 바로동기화 앱에서 보낼 기기를 선택하세요." :
                    "준비된 항목이 없습니다. 공유 형식 또는 여유 공간을 확인해 주세요.")
            }
            func next(_ i: Int) {
                if i == providers.count {
                    if inputs.isEmpty, slots > 0 {
                        for text in fallback.prefix(min(100, slots)) {
                            if recordText(text, to: dir) { done += 1 } else { errors += 1 }
                        }
                    }
                    finish()
                    return
                }
                let provider = providers[i]
                let limit = min(maxFile, maxBatch - written, remaining - written)
                load(provider, at: dir, limit: limit) { size in
                    access.async {
                        if let size = size { done += 1; written += size }
                        else { errors += 1; _ = record(["error": "공유 항목을 읽지 못했거나 용량을 초과했습니다."], dir: dir) }
                        next(i + 1)
                    }
                }
            }
            next(0)
        }
    }

    private static func load(_ provider: NSItemProvider, at dir: URL, limit: Int64, done: @escaping (Int64?) -> Void) {
        let ids = provider.registeredTypeIdentifiers
        let types = ids.compactMap { UTType($0) }
        if let file = types.first(where: {
            $0.conforms(to: .data) && !$0.conforms(to: .text)
        }) {
            provider.loadFileRepresentation(forTypeIdentifier: file.identifier) { url, _ in
                done(url.flatMap { copy($0, name: provider.suggestedName, type: file, to: dir, limit: limit) })
            }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                done((item as? URL).flatMap { copy($0, name: nil, type: nil, to: dir, limit: limit) })
            }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                let text = (item as? URL)?.absoluteString ?? (item as? String)
                if let text = text, recordText(text, to: dir) { done(0) } else { done(nil) }
            }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                let text = item as? String ?? (item as? NSAttributedString)?.string
                if let text = text, recordText(text, to: dir) { done(0) } else { done(nil) }
            }
        } else if let type = types.first(where: { $0.conforms(to: .data) }) {
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                done(url.flatMap { copy($0, name: provider.suggestedName, type: type, to: dir, limit: limit) })
            }
        } else { done(nil) }
    }

    private static func copy(_ source: URL, name: String?, type: UTType?, to dir: URL, limit: Int64) -> Int64? {
        guard source.isFileURL, limit >= 0 else { return nil }
        let opened = source.startAccessingSecurityScopedResource()
        defer { if opened { source.stopAccessingSecurityScopedResource() } }
        let id = UUID().uuidString.lowercased()
        let partial = dir.appendingPathComponent(id + ".part")
        let out = dir.appendingPathComponent(id + ".payload")
        defer { try? fm.removeItem(at: partial) }
        do {
            let size = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard size.isRegularFile == true, size.isSymbolicLink != true, Int64(size.fileSize ?? 0) <= limit else { return nil }
            guard fm.createFile(atPath: partial.path, contents: nil) else { return nil }
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            let output = try FileHandle(forWritingTo: partial)
            defer { try? output.close() }
            var length: Int64 = 0
            while let data = try input.read(upToCount: 65_536), !data.isEmpty {
                length += Int64(data.count)
                guard length <= limit else { return nil }
                try output.write(contentsOf: data)
            }
            try output.synchronize()
            try fm.moveItem(at: partial, to: out)
            let raw = name ?? source.lastPathComponent
            let actualType = type ?? UTType(filenameExtension: source.pathExtension)
            let ext = actualType?.preferredFilenameExtension ?? source.pathExtension
            let display = (raw as NSString).pathExtension.isEmpty && !ext.isEmpty ? raw + "." + ext : raw
            let fields = ["file": "true", "name": String(display.prefix(240)), "mediaType": actualType?.preferredMIMEType ?? "application/octet-stream"]
            guard record(fields, dir: dir, id: id) else {
                try? fm.removeItem(at: out)
                return nil
            }
            return length
        } catch {
            try? fm.removeItem(at: out)
            return nil
        }
    }

    @discardableResult private static func recordText(_ text: String, to dir: URL) -> Bool {
        guard !text.isEmpty else { return false }
        guard text.utf8.count <= 65_536 else { return false }
        return record(["text": text], dir: dir)
    }

    @discardableResult private static func record(_ fields: [String: String], dir: URL, id: String = UUID().uuidString.lowercased()) -> Bool {
        do {
            var record = fields
            record["shareId"] = id
            try JSONEncoder().encode(record).write(to: dir.appendingPathComponent(id + ".json"), options: .atomic)
            return true
        } catch { return false }
    }
}
