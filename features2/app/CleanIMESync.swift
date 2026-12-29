//
//  CleanIMESync.swift
//  清风输入法第二版：主 App 同步侧（WebDAV + 本地文件导出/导入）
//
//  合入落点：Packages/HamsteriOS/Sources/CleanIME/CleanIMESync.swift
//  （HamsteriOS 的 SPM target path 为 Sources，子目录自动纳入，无需改 Package.swift。）
//  本文件由 features/Sync/ 三份草稿（KeychainStore / WebDAVClient / SyncPackage）
//  整合修正为单文件，类型统一加 CleanIME 前缀防与 Hamster 现有符号冲突。
//  只进主 App：键盘扩展永不联网、永不读 WebDAV 凭据，不给键盘 target 加
//  Keychain sharing entitlement。
//
//  企业签无 App Group 的现实约束（与草稿的关键差异）：
//  - 主 App 与键盘扩展沙盒分离，同步的是主 App 沙盒内的数据：
//    Documents/CleanIME/phrases.json、Documents/Rime/hamster.yaml、
//    Documents/Rime 下的 *.userdb / 自造词 *.txt、CleanIME 开关。
//  - FileManager.shareURL 对 App Group 容器强制解包，无 App Group 时
//    访问 appGroupUserDataDirectoryURL 会直接崩溃。因此本文件访问
//    App Group 路径前必须先判 containerURL 是否可用，可用才合并/写入，
//    不可用时只走主 App 沙盒，绝不触碰 shareURL。
//  - 无 App Group 时键盘侧数据与主 App 不互通：恢复写入的是主 App 沙盒，
//    键盘读不到；UI 文案必须如实说明（见 CleanIMESyncViewController）。
//
//  同步包格式（单个 zip）：
//    manifest.json   格式版本/生成时间/设备名/App 版本
//    phrases.json    常用短语 [CleanIMEPhraseEntry]
//    settings.json   { hamsterYAML: 主App沙盒 hamster.yaml 文本（读不到为空串）,
//                      switches: CleanIME 开关 [String: Bool] }
//    userdb/         *.userdb 目录 + 自造词 *.txt
//  明确不包含：剪贴板历史、WebDAV 凭据、SharedSupport 方案文件。
//  本地导出/导入与 WebDAV 共用同一打包/解包逻辑（本地兜底）。
//
//  依赖：ZIPFoundation 0.9.20 已是 HamsteriOS 依赖（Package.swift 已核对），
//  FileManager.zipItem(at:to:) / unzipItem(at:to:) 即其扩展，
//  BackupViewModel 已在用同签名；HamsterKit 提供 FileManager 路径扩展与
//  HamsterConstants.appGroupName。不新增依赖。
//

import Foundation
import HamsterKit
import Security
import UIKit
import ZIPFoundation

// MARK: - 同步开关与状态（主 App 本机）

/// 同步开关与上次同步时间，存 UserDefaults.standard（主 App 沙盒）。
/// 不用 App Group suite：企业签无 App Group 时 suite 不共享，
/// 且同步本就是主 App 的事。开关默认关，关时不发起任何同步网络请求。
public enum CleanIMESyncSettingsStore {
  public static let enabledKey = "cleanime.webdav.enabled"
  public static let lastSyncDateKey = "cleanime.webdav.lastSyncDate"

  public static var isEnabled: Bool {
    get { UserDefaults.standard.bool(forKey: enabledKey) }
    set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
  }

  public static var lastSyncDate: Date? {
    get { UserDefaults.standard.object(forKey: lastSyncDateKey) as? Date }
    set { UserDefaults.standard.set(newValue, forKey: lastSyncDateKey) }
  }
}

// MARK: - 凭据与 Keychain

/// WebDAV 凭据。password 应为坚果云「第三方应用密码」，不是账号登录密码，
/// 设置页文案需引导用户去坚果云网页版生成应用密码。
public struct CleanIMEWebDAVCredentials: Codable, Equatable {
  /// WebDAV 根地址，如坚果云 https://dav.jianguoyun.com/dav/
  public var baseURLString: String
  public var username: String
  public var password: String
  /// 同步目录名（相对 baseURL），默认 CleanIME。
  public var remoteDirectory: String

  public static let defaultBaseURLString = "https://dav.jianguoyun.com/dav/"

  public init(
    baseURLString: String = CleanIMEWebDAVCredentials.defaultBaseURLString,
    username: String = "",
    password: String = "",
    remoteDirectory: String = "CleanIME"
  ) {
    self.baseURLString = baseURLString
    self.username = username
    self.password = password
    self.remoteDirectory = remoteDirectory
  }

  public var isComplete: Bool {
    guard let url = URL(string: baseURLString),
          url.scheme?.lowercased() == "https",
          url.host != nil
    else { return false }
    return !username.isEmpty && !password.isEmpty
  }
}

/// 极简 Keychain 封装：单条 generic password 存 JSON 编码的凭据。
/// 凭据不进 UserDefaults、不进同步包、不进源码仓库。
public enum CleanIMEKeychainStore {
  private static let service = "cleanime.webdav"
  private static let account = "credentials"

  public static func save(_ credentials: CleanIMEWebDAVCredentials) throws {
    let data = try JSONEncoder().encode(credentials)
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    let attributes: [String: Any] = [
      kSecValueData as String: data,
      // 首次解锁后可读、本机独有；不同步到 iCloud 钥匙串（换机重新填）。
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
      kSecAttrSynchronizable as String: false,
    ]
    let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound {
      var addQuery = query
      attributes.forEach { addQuery[$0.key] = $0.value }
      let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
      guard addStatus == errSecSuccess else { throw CleanIMEKeychainError.status(addStatus) }
    } else if status != errSecSuccess {
      throw CleanIMEKeychainError.status(status)
    }
  }

  public static func load() -> CleanIMEWebDAVCredentials? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
          let data = item as? Data
    else { return nil }
    return try? JSONDecoder().decode(CleanIMEWebDAVCredentials.self, from: data)
  }

  public static func delete() {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    SecItemDelete(query as CFDictionary)
  }
}

public enum CleanIMEKeychainError: Error, LocalizedError {
  case status(OSStatus)
  public var errorDescription: String? {
    switch self {
    case .status(let code): return "钥匙串操作失败（\(code)）"
    }
  }
}

// MARK: - WebDAV 客户端

public enum CleanIMEWebDAVError: Error, LocalizedError {
  case invalidBaseURL
  case unauthorized          // 401/403：账号或应用密码错误
  case notFound              // 404：远端还没有同步包（首次恢复时属正常）
  case httpStatus(Int)
  case transport(Error)

  public var errorDescription: String? {
    switch self {
    case .invalidBaseURL: return "WebDAV 地址无效（必须是 https:// 开头的完整地址）"
    case .unauthorized: return "WebDAV 登录失败，请检查账号与应用密码（坚果云需使用第三方应用密码，不是登录密码）"
    case .notFound: return "远端尚无同步数据，请先在另一台设备上备份"
    case .httpStatus(let code): return "WebDAV 服务器返回错误（\(code)）"
    case .transport(let error): return "网络错误：\(error.localizedDescription)"
    }
  }
}

/// 最小 WebDAV 客户端：只实现同步所需的 PROPFIND / MKCOL / PUT / GET。
/// 强制 https（Basic Auth 是明文编码，http 会泄露应用密码）、Basic Auth。
/// 坚果云要点：地址 https://dav.jianguoyun.com/dav/，必须用第三方应用密码；
/// 免费版有上传/下载流量配额，同步包只含 userdb 快照+短语+设置（通常几 MB 内）。
public struct CleanIMEWebDAVClient {
  private let credentials: CleanIMEWebDAVCredentials
  private let session: URLSession

  public init(credentials: CleanIMEWebDAVCredentials, session: URLSession = .shared) {
    self.credentials = credentials
    self.session = session
  }

  /// 固定远端路径：<base>/<remoteDirectory>/backup-latest.zip
  /// 另保留一份带时间戳的历史包，防 latest 被坏包覆盖后无路可退。
  public static let latestFileName = "backup-latest.zip"

  public static func historyFileName(date: Date = Date()) -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    return "backup-\(formatter.string(from: date)).zip"
  }

  // MARK: 操作

  /// 测试连接：PROPFIND 根目录，Depth: 0。
  public func testConnection() async throws {
    _ = try await request(method: "PROPFIND", pathComponents: [], headers: ["Depth": "0"])
  }

  /// 确保同步目录存在。MKCOL 已存在时坚果云返回 405，视为成功；
  /// 个别服务器对已存在目录返回 301/302 跳转到带斜杠地址，同样视为成功。
  public func ensureRemoteDirectory() async throws {
    do {
      _ = try await request(method: "MKCOL", pathComponents: [credentials.remoteDirectory])
    } catch CleanIMEWebDAVError.httpStatus(let code) where code == 405 || code == 301 || code == 302 {
      // 目录已存在
    }
  }

  /// 上传同步包到 latest，并额外存一份历史包（历史包失败不阻断主流程）。
  /// 返回历史包文件名。
  @discardableResult
  public func uploadBackup(data: Data) async throws -> String {
    try await ensureRemoteDirectory()
    _ = try await request(
      method: "PUT",
      pathComponents: [credentials.remoteDirectory, Self.latestFileName],
      body: data,
      headers: ["Content-Type": "application/zip"])
    let historyName = Self.historyFileName()
    _ = try? await request(
      method: "PUT",
      pathComponents: [credentials.remoteDirectory, historyName],
      body: data,
      headers: ["Content-Type": "application/zip"])
    return historyName
  }

  /// 下载 latest 同步包。远端无包时抛 .notFound。
  public func downloadLatestBackup() async throws -> Data {
    try await request(
      method: "GET",
      pathComponents: [credentials.remoteDirectory, Self.latestFileName])
  }

  // MARK: 内部

  private func request(
    method: String,
    pathComponents: [String],
    body: Data? = nil,
    headers: [String: String] = [:]
  ) async throws -> Data {
    guard var url = URL(string: credentials.baseURLString),
          url.scheme?.lowercased() == "https",
          url.host != nil
    else { throw CleanIMEWebDAVError.invalidBaseURL }
    for component in pathComponents where !component.isEmpty {
      url.appendPathComponent(component)
    }

    var urlRequest = URLRequest(url: url)
    urlRequest.httpMethod = method
    urlRequest.httpBody = body
    urlRequest.timeoutInterval = 60
    let auth = Data("\(credentials.username):\(credentials.password)".utf8)
      .base64EncodedString()
    urlRequest.setValue("Basic \(auth)", forHTTPHeaderField: "Authorization")
    headers.forEach { urlRequest.setValue($0.value, forHTTPHeaderField: $0.key) }

    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await session.data(for: urlRequest)
    } catch {
      throw CleanIMEWebDAVError.transport(error)
    }
    guard let http = response as? HTTPURLResponse else {
      throw CleanIMEWebDAVError.httpStatus(-1)
    }
    switch http.statusCode {
    case 200...299, 207: // 207 Multi-Status 是 PROPFIND 的正常返回
      return data
    case 401, 403:
      throw CleanIMEWebDAVError.unauthorized
    case 404:
      throw CleanIMEWebDAVError.notFound
    default:
      throw CleanIMEWebDAVError.httpStatus(http.statusCode)
    }
  }
}

// MARK: - 同步包模型

public struct CleanIMESyncManifest: Codable, Equatable {
  public var formatVersion: Int
  public var createdAt: Date
  public var deviceName: String
  public var appVersion: String

  public static let currentFormatVersion = 1
}

/// 一条常用短语。字段与键盘侧草稿 CleanIMEClipboardStore 的 PhraseEntry
/// 完全一致（id/text/isPinned/sortOrder/createdAt/updatedAt），JSON 互通；
/// 主 App 侧独立定义，避免依赖键盘侧存储实现。日期 ISO8601 编解码，
/// 与草稿存储的落盘格式一致。
public struct CleanIMEPhraseEntry: Codable, Identifiable, Equatable {
  public var id: UUID
  public var text: String
  /// 置顶短语排在短语区靠前。
  public var isPinned: Bool
  /// 手动排序权重，越小越靠前；同权重按创建时间。
  public var sortOrder: Int
  public var createdAt: Date
  public var updatedAt: Date

  public init(
    id: UUID = UUID(), text: String, isPinned: Bool = false,
    sortOrder: Int = 0, createdAt: Date = Date(), updatedAt: Date = Date()
  ) {
    self.id = id
    self.text = text
    self.isPinned = isPinned
    self.sortOrder = sortOrder
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }
}

/// settings.json 内容。
/// - hamsterYAML：主 App 沙盒内 hamster.yaml 全文（读不到为空串，
///   恢复时空串表示不覆盖本机文件）。
/// - switches：CleanIME 功能开关（cleanime.* 的 Bool 项），
///   不含 WebDAV 同步开关本身与上次同步时间（那是本机状态，不跨设备）。
/// 剪贴板只同步「开关偏好」，不同步任何历史内容。
public struct CleanIMESyncSettings: Codable, Equatable {
  public var hamsterYAML: String
  public var switches: [String: Bool]

  public init(hamsterYAML: String = "", switches: [String: Bool] = [:]) {
    self.hamsterYAML = hamsterYAML
    self.switches = switches
  }
}

public enum CleanIMESyncPackageError: Error, LocalizedError {
  case unsupportedFormatVersion(Int)
  case missingManifest
  case corruptPackage

  public var errorDescription: String? {
    switch self {
    case .unsupportedFormatVersion(let v): return "同步包格式版本 \(v) 不受当前版本支持，请升级 App"
    case .missingManifest: return "同步包缺少 manifest.json，不是有效的备份文件"
    case .corruptPackage: return "同步包损坏或无法解压"
    }
  }
}

// MARK: - 同步包打包 / 解包 / 恢复

public enum CleanIMESyncPackage {
  // MARK: 本机路径（主 App 沙盒）

  /// 主 App 沙盒 Documents 目录。
  static var documentsDirectory: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
  }

  /// 主 App 沙盒短语文件：Documents/CleanIME/phrases.json。
  public static var phrasesFileURL: URL {
    documentsDirectory
      .appendingPathComponent("CleanIME", isDirectory: true)
      .appendingPathComponent("phrases.json")
  }

  /// App Group 容器是否可用。企业签剥离 App Group 时为 false，
  /// 此时绝不能访问 FileManager.shareURL / appGroupUserDataDirectoryURL
  /// （内部强制解包会崩溃）。
  public static var isAppGroupAvailable: Bool {
    FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: HamsterConstants.appGroupName) != nil
  }

  /// userdb 收集/写入目录：主 App 沙盒 Rime 目录必含；
  /// App Group 可用时追加其 Rime 目录（键盘开启完全访问时词频学习写在那里）。
  /// 收集时靠前的目录优先（App Group 在前，同名以它为准）；
  /// 恢复时全部目录都写。
  static var userDataDirectoriesForCollect: [URL] {
    var dirs: [URL] = []
    if isAppGroupAvailable {
      dirs.append(FileManager.appGroupUserDataDirectoryURL)
    }
    dirs.append(FileManager.sandboxUserDataDirectory)
    return dirs
  }

  static var userDataDirectoriesForRestore: [URL] {
    var dirs = [FileManager.sandboxUserDataDirectory]
    if isAppGroupAvailable {
      dirs.append(FileManager.appGroupUserDataDirectoryURL)
    }
    return dirs
  }

  // MARK: 打包

  /// 生成同步包 zip 数据。纯文件 IO，调用方应在后台线程执行。
  ///
  /// ⚠️ 待真机验证：*.userdb 是 LevelDB 目录，键盘进程正在运行时直接拷贝
  ///    可能拿到不一致快照。主 App 在前台、键盘未唤起时打包风险最低；
  ///    UI 文案已提示备份/恢复前先收起键盘。
  public static func makePackageData(now: Date = Date()) throws -> Data {
    let staging = FileManager.default.temporaryDirectory
      .appendingPathComponent("CleanIMESync-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: staging) }
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

    let manifest = CleanIMESyncManifest(
      formatVersion: CleanIMESyncManifest.currentFormatVersion,
      createdAt: now,
      deviceName: UIDevice.current.name,
      appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
    try writeJSON(manifest, to: staging.appendingPathComponent("manifest.json"))
    try writeJSON(loadLocalPhrases(), to: staging.appendingPathComponent("phrases.json"))
    try writeJSON(
      CleanIMESyncSettings(hamsterYAML: loadLocalHamsterYAML(), switches: collectSwitches()),
      to: staging.appendingPathComponent("settings.json"))

    // userdb：*.userdb 目录 + 自造词 *.txt。
    let userdbStaging = staging.appendingPathComponent("userdb", isDirectory: true)
    try FileManager.default.createDirectory(at: userdbStaging, withIntermediateDirectories: true)
    var copiedNames = Set<String>()
    for sourceDir in userDataDirectoriesForCollect {
      let items = (try? FileManager.default.contentsOfDirectory(
        at: sourceDir, includingPropertiesForKeys: nil)) ?? []
      for item in items where item.lastPathComponent.hasSuffix(".userdb")
        || item.pathExtension.lowercased() == "txt" {
        guard !copiedNames.contains(item.lastPathComponent) else { continue }
        copiedNames.insert(item.lastPathComponent)
        try? FileManager.default.copyItem(
          at: item, to: userdbStaging.appendingPathComponent(item.lastPathComponent))
      }
    }

    let zipURL = staging.appendingPathExtension("zip")
    defer { try? FileManager.default.removeItem(at: zipURL) }
    try FileManager.default.zipItem(at: staging, to: zipURL)
    return try Data(contentsOf: zipURL)
  }

  // MARK: 解包与恢复

  /// 解包并校验，返回 manifest 供 UI 做覆盖确认弹窗。
  /// 本方法不写入任何用户数据。
  public static func inspect(packageData: Data) throws -> CleanIMESyncManifest {
    let staging = try unzipToStaging(packageData)
    defer { try? FileManager.default.removeItem(at: staging.root) }
    return try readManifest(in: staging.content)
  }

  /// 应用同步包：整体替换短语、写回 hamster.yaml 与开关、替换词库。
  /// 调用方必须先 inspect 并经用户确认覆盖。纯文件 IO，后台线程执行。
  /// 恢复后需提示用户重新唤起键盘；无 App Group 时键盘读不到主 App 沙盒，
  /// 该限制由 UI 文案如实说明，本方法不假装已互通。
  public static func apply(packageData: Data) throws {
    let staging = try unzipToStaging(packageData)
    defer { try? FileManager.default.removeItem(at: staging.root) }
    _ = try readManifest(in: staging.content) // 版本校验
    let content = staging.content

    // 短语：整体替换主 App 沙盒 phrases.json（覆盖确认已在 UI 层完成）。
    // 包内缺 phrases.json 时不动本机短语。
    if let phrases = try? readJSON(
      [CleanIMEPhraseEntry].self, from: content.appendingPathComponent("phrases.json")) {
      let url = phrasesFileURL
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try writeJSON(phrases, to: url)
    }

    // 设置：hamster.yaml 非空才覆盖；开关写回 UserDefaults.standard。
    if let settings = try? readJSON(
      CleanIMESyncSettings.self, from: content.appendingPathComponent("settings.json")) {
      if !settings.hamsterYAML.isEmpty {
        let url = FileManager.hamsterConfigFileOnUserData
        try FileManager.default.createDirectory(
          at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try settings.hamsterYAML.write(to: url, atomically: true, encoding: .utf8)
      }
      for (key, value) in settings.switches where isSyncableSwitchKey(key) {
        UserDefaults.standard.set(value, forKey: key)
      }
    }

    // 词库：写入主 App 沙盒 Rime 目录，App Group 可用时一并写入。
    // 包内 userdb 为空时不清空本机词库（防坏包/空包误删）。
    let userdbStaging = content.appendingPathComponent("userdb", isDirectory: true)
    let items = ((try? FileManager.default.contentsOfDirectory(
      at: userdbStaging, includingPropertiesForKeys: nil)) ?? [])
      .filter {
        $0.lastPathComponent.hasSuffix(".userdb")
          || $0.pathExtension.lowercased() == "txt"
      }
    guard !items.isEmpty else { return }
    for destinationDir in userDataDirectoriesForRestore {
      try? FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)
      for item in items {
        // 防 zip-slip：只接受 userdb 的直接子项，且文件名不含路径分隔符。
        guard item.deletingLastPathComponent().path == userdbStaging.path,
              !item.lastPathComponent.contains("/")
        else { continue }
        let destination = destinationDir.appendingPathComponent(item.lastPathComponent)
        try? FileManager.default.removeItem(at: destination)
        try? FileManager.default.copyItem(at: item, to: destination)
      }
    }
  }

  // MARK: 本机数据读取

  /// 读主 App 沙盒 phrases.json；不存在/损坏按空处理（不阻断备份）。
  static func loadLocalPhrases() -> [CleanIMEPhraseEntry] {
    guard let data = try? Data(contentsOf: phrasesFileURL) else { return [] }
    // 主格式 ISO8601（与键盘侧草稿一致）；容忍默认 Date 编码的旧/异写文件。
    let isoDecoder = JSONDecoder()
    isoDecoder.dateDecodingStrategy = .iso8601
    if let phrases = try? isoDecoder.decode([CleanIMEPhraseEntry].self, from: data) {
      return phrases
    }
    return (try? JSONDecoder().decode([CleanIMEPhraseEntry].self, from: data)) ?? []
  }

  /// 读主 App 沙盒 hamster.yaml：优先 Documents/Rime/hamster.yaml，
  /// 其次 Documents/SharedSupport/hamster.yaml；都读不到返回空串。
  static func loadLocalHamsterYAML() -> String {
    for url in [FileManager.hamsterConfigFileOnUserData,
                FileManager.hamsterConfigFileOnSandboxSharedSupport] {
      if let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty {
        return text
      }
    }
    return ""
  }

  /// 收集 CleanIME 开关：UserDefaults.standard 中 cleanime.* 的 Bool 项，
  /// 排除同步开关与上次同步时间（本机状态）。剪贴板开关草稿存 App Group
  /// suite，容器可用时一并读取（standard 已有值时以 standard 为准）。
  static func collectSwitches() -> [String: Bool] {
    var switches: [String: Bool] = [:]
    for (key, value) in UserDefaults.standard.dictionaryRepresentation()
    where isSyncableSwitchKey(key) {
      if let bool = value as? Bool { switches[key] = bool }
    }
    if isAppGroupAvailable,
       let suite = UserDefaults(suiteName: HamsterConstants.appGroupName) {
      for key in ["cleanime.clipboard.enabled", "cleanime.clipboard.showButton"]
      where switches[key] == nil {
        if let bool = suite.object(forKey: key) as? Bool { switches[key] = bool }
      }
    }
    return switches
  }

  static func isSyncableSwitchKey(_ key: String) -> Bool {
    key.hasPrefix("cleanime.")
      && key != CleanIMESyncSettingsStore.enabledKey
      && key != CleanIMESyncSettingsStore.lastSyncDateKey
  }

  // MARK: 内部 IO

  /// 解压到临时目录。返回 (root: 需清理的根目录, content: 含 manifest 的目录)。
  /// zipItem(at:) 打包目录本身，解压后可能多一层同名目录，自动下钻一层。
  private static func unzipToStaging(_ packageData: Data) throws -> (root: URL, content: URL) {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("CleanIMESyncRestore-\(UUID().uuidString)", isDirectory: true)
    let zipURL = root.appendingPathExtension("zip")
    defer { try? FileManager.default.removeItem(at: zipURL) }
    do {
      try packageData.write(to: zipURL, options: .atomic)
      try FileManager.default.unzipItem(at: zipURL, to: root)
    } catch {
      try? FileManager.default.removeItem(at: root)
      throw CleanIMESyncPackageError.corruptPackage
    }
    if FileManager.default.fileExists(
      atPath: root.appendingPathComponent("manifest.json").path) {
      return (root, root)
    }
    if let children = try? FileManager.default.contentsOfDirectory(
        at: root, includingPropertiesForKeys: [.isDirectoryKey]),
       let nested = children.first(where: {
         FileManager.default.fileExists(
           atPath: $0.appendingPathComponent("manifest.json").path)
       }) {
      return (root, nested)
    }
    return (root, root) // 交给 readManifest 抛 missingManifest
  }

  private static func readManifest(in content: URL) throws -> CleanIMESyncManifest {
    let url = content.appendingPathComponent("manifest.json")
    guard FileManager.default.fileExists(atPath: url.path) else {
      throw CleanIMESyncPackageError.missingManifest
    }
    guard let manifest = try? readJSON(CleanIMESyncManifest.self, from: url) else {
      throw CleanIMESyncPackageError.corruptPackage
    }
    guard manifest.formatVersion <= CleanIMESyncManifest.currentFormatVersion else {
      throw CleanIMESyncPackageError.unsupportedFormatVersion(manifest.formatVersion)
    }
    return manifest
  }

  private static func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(value).write(to: url, options: .atomic)
  }

  private static func readJSON<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(type, from: Data(contentsOf: url))
  }
}
