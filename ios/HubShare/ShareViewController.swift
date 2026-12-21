import UIKit
import UniformTypeIdentifiers

/// The extension never opens a host connection or reads pairing credentials.
final class ShareViewController: UIViewController {
  private let label = UILabel()
  private let button = UIButton(type: .system)
  private var requestedScope: String?
  private var group: URL? {
    FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: "group.dev.paopen.paMobile")
  }
  private var scope: String? {
    guard let group else { return nil }
    return try? String(contentsOf: group.appendingPathComponent("scope"), encoding: .utf8)
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    requestedScope = scope
    label.numberOfLines = 0
    label.textAlignment = .center
    label.text = requestedScope == nil ? "请先在 PA 配对电脑" : "仅保存到电脑收件箱\n下次打开 PA 时开始传输"
    button.setTitle("加入传输队列", for: .normal)
    button.isEnabled = requestedScope != nil
    button.addTarget(self, action: #selector(stage), for: .touchUpInside)
    let cancel = UIButton(type: .system)
    cancel.setTitle("关闭", for: .normal)
    cancel.addTarget(self, action: #selector(done), for: .touchUpInside)
    let stack = UIStackView(arrangedSubviews: [label, button, cancel])
    stack.axis = .vertical
    stack.spacing = 16
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      stack.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.88),
    ])
  }
  @objc private func done() { extensionContext?.completeRequest(returningItems: nil) }
  @objc private func stage() {
    guard let group, let key = requestedScope, key == scope, UUID(uuidString: key) != nil,
      let input = extensionContext?.inputItems as? [NSExtensionItem]
    else {
      label.text = "请重新配对后再分享"
      return
    }
    let providers = input.flatMap { $0.attachments ?? [] }
    guard providers.count == 1, let p = providers.first,
      let type = p.registeredTypeIdentifiers.compactMap({ UTType($0) }).first(where: {
        $0.conforms(to: .data) && !$0.conforms(to: .fileURL)
      }) ?? (p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) ? UTType.fileURL : nil)
    else {
      label.text = "请分享单个文件、图片或视频"
      return
    }
    button.isEnabled = false
    isModalInPresentation = true
    label.text = "正在复制到 PA…"
    let stageURL: (URL?) -> Void = { [self] url in
      let folder = group.appendingPathComponent(key)
      let dest = folder.appendingPathComponent(UUID().uuidString)
      do {
        guard let url, url.isFileURL else { throw CocoaError(.fileReadUnknown) }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard key == scope,
          try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
          let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_073_741_824
        else { throw CocoaError(.fileReadUnknown) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: url, to: dest)
        guard key == scope else { throw CocoaError(.userCancelled) }
        let meta = [
          "name": url.lastPathComponent,
          "mime": UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? type
            .preferredMIMEType ?? "application/octet-stream",
        ]
        try JSONSerialization.data(withJSONObject: meta).write(
          to: dest.appendingPathExtension("json"), options: .atomic)
        DispatchQueue.main.async { self.done() }
      } catch {
        try? FileManager.default.removeItem(at: dest)
        DispatchQueue.main.async {
          self.label.text = "无法复制，请确认文件不超过 1 GiB 并重试"
          self.isModalInPresentation = false
          self.button.isEnabled = true
        }
      }
    }
    if type == .fileURL {
      p.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
        if let bytes = item as? Data {
          stageURL(URL(dataRepresentation: bytes, relativeTo: nil))
        } else {
          stageURL(item as? URL)
        }
      }
    } else {
      p.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in stageURL(url) }
    }
  }
}
