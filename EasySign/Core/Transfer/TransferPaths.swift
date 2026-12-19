import Foundation

enum TransferPaths {
    static let receiveDirDefaultsKey = "transferReceiveDir"

    /// 旧版内部收件箱: ~/Library/Application Support/EasySign/Transfer/inbox
    /// 保留用于兼容旧历史记录与安全清理。
    static var inbox: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EasySign/Transfer/inbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    /// 推荐默认接收目录: ~/Downloads/EasySign (用户一眼可见，又不会弄乱 Downloads 根目录)
    static var defaultReceiveDirectory: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EasySign", isDirectory: true)
    }

    /// 当前生效的接收目录（读 UserDefaults；未设置时使用 ~/Downloads/EasySign）。
    static var receiveDirectory: URL {
        let target: URL
        if let raw = UserDefaults.standard.string(forKey: receiveDirDefaultsKey), !raw.isEmpty {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("file://"), let url = URL(string: trimmed) {
                target = url
            } else {
                target = URL(fileURLWithPath: trimmed, isDirectory: true)
            }
        } else {
            target = defaultReceiveDirectory
        }
        if (try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)) != nil {
            return target
        }
        return inbox
    }

    /// 判断路径是否位于旧版内部 inbox（只有此目录可安全按 mtime 整目录扫描清理）。
    static func isInLegacyInbox(_ url: URL) -> Bool {
        let inboxPath = inbox.standardizedFileURL.path
        let targetPath = url.standardizedFileURL.path
        return targetPath.hasPrefix(inboxPath.hasSuffix("/") ? inboxPath : inboxPath + "/")
    }

    /// 删除 dir 下「最后修改时间」早于 cutoff 的文件,返回删除的文件数。
    /// 抽成独立函数便于单测(对临时目录跑),并被 TransferService 的定时/启动清理复用。
    @discardableResult
    static func pruneFiles(in dir: URL, olderThan cutoff: Date) -> Int {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir,
                                                       includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return 0
        }
        var deleted = 0
        for f in files {
            guard let mtime = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            else { continue }
            if mtime < cutoff, (try? fm.removeItem(at: f)) != nil {
                deleted += 1
            }
        }
        return deleted
    }

    /// 为接收的文件生成唯一落盘路径（写入当前生效的 receiveDirectory）。
    static func uniqueInboxURL(for name: String) -> URL {
        uniqueURL(for: name, in: receiveDirectory)
    }

    static func uniqueURL(for name: String, in directory: URL) -> URL {
        // 只取最后一段文件名,剥离任何 ../ 或 / 路径分隔,防止越权写出目标目录
        let comp = (name as NSString).lastPathComponent
        let safe = (comp.isEmpty || comp == "." || comp == "..") ? "file" : comp
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var url = directory.appendingPathComponent(safe)
        var i = 1
        let ext = (safe as NSString).pathExtension
        let stem = (safe as NSString).deletingPathExtension
        while FileManager.default.fileExists(atPath: url.path) {
            let candidate = ext.isEmpty ? "\(stem) (\(i))" : "\(stem) (\(i)).\(ext)"
            url = directory.appendingPathComponent(candidate); i += 1
        }
        // 防御性兜底:解析后必须仍在目标目录内
        let basePrefix = directory.standardizedFileURL.path
        let normalizedPrefix = basePrefix.hasSuffix("/") ? basePrefix : basePrefix + "/"
        if !url.standardizedFileURL.path.hasPrefix(normalizedPrefix) {
            return directory.appendingPathComponent("file")
        }
        return url
    }
}
