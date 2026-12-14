import Foundation

/// UNNotificationSound loads custom audio only from the application bundle
/// or Library/Sounds. Keep one replaceable local copy per audible group.
enum PaPackSound {
  static func prepare(group: String, path: String?) -> String? {
    let fm = FileManager.default
    guard let path, ["3", "4", "gentle"].contains(group),
          let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
          let library = fm.urls(for: .libraryDirectory, in: .userDomainMask).first else { return nil }
    let root = support.appendingPathComponent("pa_packs").resolvingSymlinksInPath()
    let source = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    guard source.path.hasPrefix(root.path + "/"), source.pathExtension.lowercased() == "wav",
          fm.isReadableFile(atPath: source.path) else { return nil }

    let folder = library.appendingPathComponent("Sounds", isDirectory: true)
    let name = "pa-pack-\(group).wav"
    let target = folder.appendingPathComponent(name)
    do {
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
      if !fm.contentsEqual(atPath: source.path, andPath: target.path) {
        try Data(contentsOf: source, options: .mappedIfSafe).write(to: target, options: .atomic)
      }
      return name
    } catch {
      return nil
    }
  }

  static func notificationName(group: String, inbox: PaInbox) -> String? {
    let preference = try? inbox.meta("ui.sound." + group)
    if preference == "silent" { return nil }
    if let preference, ["alarm", "bell", "chime", "xylophone", "purr"].contains(preference) {
      return "pa_\(preference).wav"
    }
    return prepare(group: group, path: try? inbox.meta("pack.sound." + group)) ?? "pa_bell.wav"
  }
}
