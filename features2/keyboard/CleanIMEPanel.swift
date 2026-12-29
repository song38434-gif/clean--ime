//
//  CleanIMEPanel.swift
//  清风输入法第二版【键盘侧】单文件实现
//
//  落点：Packages/HamsterKeyboardKit/Sources/View/CleanIME/CleanIMEPanel.swift
//  （与 AudioFeedback / AudioFeedbackEngine 同模块，无需 import 本模块）
//
//  背景约束：
//  - 企业签无 App Group，主 App 与键盘扩展沙盒分离，键盘功能必须自包含在扩展沙盒。
//  - 剪贴板历史 / 常用短语存扩展沙盒 Documents/CleanIME/*.json，仅本机、不同步。
//  - 设置存 UserDefaults.standard（扩展自身沙盒），与主 App 不互通，这是预期降级。
//  - 皮肤：改扩展沙盒配置 hamster.yaml 中三行（见 CleanIMESkinApplier），
//    路径经 FileManager.appGroupSharedSupportDirectoryURL（HamsterKit）；
//    customize.py 已把 shareURL 改为「无 App Group 时回退扩展沙盒」，故此处安全。
//  - 音效：Bundle.module 资源 CleanIMESounds/<pack>_<1-3>.wav（customize.py 写入
//    HamsterKeyboardKit Resources/CleanIMESounds/），未选包时回退系统按键音。
//

import AudioToolbox
import AVFoundation
import HamsterKit
import UIKit

// MARK: - 通知

extension Notification.Name {
  /// 工具栏剪贴板按钮点击：切换面板显隐（KeyboardRootView 监听）。
  static let cleanIMEPanelToggle = Notification.Name("cleanIME.panelToggle")
  /// 面板点选上屏：userInfo["text"] 为要上屏的文字
  /// （KeyboardInputViewController 监听，清组字后 insertText）。
  static let cleanIMEInsertText = Notification.Name("cleanIME.insertText")
  /// 布局切换：userInfo["layout"] 为 chinese / chineseNineGrid
  /// （KeyboardInputViewController 监听，即时换键盘类型并同步 Rime 方案）。
  static let cleanIMELayoutChanged = Notification.Name("cleanIME.layoutChanged")
  /// 拖拽拉伸键盘高度结束/节流触发（Controller 监听，重建键盘视图生效）。
  static let cleanIMEKeyboardResize = Notification.Name("cleanIME.keyboardResize")
  /// 皮肤切换（图案皮肤背景图刷新，KeyboardRootView 监听）。
  static let cleanIMESkinChanged = Notification.Name("cleanIME.skinChanged")
}

// MARK: - 设置（扩展沙盒 UserDefaults.standard，与主 App 不互通）

enum CleanIMESettings {
  private static let defaults = UserDefaults.standard

  private enum Key {
    static let clipboardEnabled = "cleanIME.clipboardEnabled"
    static let soundPack = "cleanIME.soundPack"
    static let soundEnabled = "cleanIME.soundEnabled"
    static let soundVolume = "cleanIME.soundVolume"
    static let skinName = "cleanIME.skinName"
    static let keyboardLayout = "cleanIME.keyboardLayout"
    static let keyboardSizeScale = "cleanIME.keyboardSizeScale"
    static let lastPasteboardChangeCount = "cleanIME.lastPasteboardChangeCount"
    static let hapticEnabled = "cleanIME.hapticEnabled"
    static let hapticIntensity = "cleanIME.hapticIntensity"
  }

  /// 剪贴板记录开关，默认开。
  static var clipboardEnabled: Bool {
    get { defaults.object(forKey: Key.clipboardEnabled) as? Bool ?? true }
    set { defaults.set(newValue, forKey: Key.clipboardEnabled) }
  }

  /// 已选音效包 id（如 "qingzhou_blue"）；nil = 系统默认音。
  /// 不预设默认包，等用户在面板里自己选。
  static var soundPack: String? {
    get { defaults.string(forKey: Key.soundPack) }
    set {
      if let newValue {
        defaults.set(newValue, forKey: Key.soundPack)
      } else {
        defaults.removeObject(forKey: Key.soundPack)
      }
    }
  }

  /// 按键音效开关，默认开（关时回退系统音，见 CleanIMEAudioEngine）。
  static var soundEnabled: Bool {
    get { defaults.object(forKey: Key.soundEnabled) as? Bool ?? true }
    set { defaults.set(newValue, forKey: Key.soundEnabled) }
  }

  /// 音效音量 0...1，默认 0.8。
  static var soundVolume: Float {
    get {
      let value = defaults.object(forKey: Key.soundVolume) as? Float ?? 0.8
      return min(max(value, 0), 1)
    }
    set { defaults.set(min(max(newValue, 0), 1), forKey: Key.soundVolume) }
  }

  /// 已选皮肤 id："system"（跟随系统）或 clean_light / clean_dark /
  /// clean_green / clean_pink / clean_mono，默认 "system"。
  static var skinName: String {
    get { defaults.string(forKey: Key.skinName) ?? "system" }
    set { defaults.set(newValue, forKey: Key.skinName) }
  }

  /// 键盘布局：chinese=26键 / chineseNineGrid=九宫格（扩展自己保存，
  /// 无 App Group 时主 App 设置键盘读不到，故切换入口放键盘面板内）。
  static var keyboardLayout: String {
    get { defaults.string(forKey: Key.keyboardLayout) ?? "chinese" }
    set { defaults.set(newValue, forKey: Key.keyboardLayout) }
  }

  /// 键盘大小缩放（行高倍率）：0.85小 / 1.0标准 / 1.15大 / 1.3特大。
  /// 布局配置补丁读同一 key，键盘下次唤起生效。
  static var keyboardSizeScale: Double {
    get {
      let value = defaults.double(forKey: Key.keyboardSizeScale)
      return value > 0 ? value : 1.0
    }
    set { defaults.set(newValue, forKey: Key.keyboardSizeScale) }
  }

  /// 按键震动开关，默认开。
  static var hapticEnabled: Bool {
    get { defaults.object(forKey: Key.hapticEnabled) as? Bool ?? true }
    set { defaults.set(newValue, forKey: Key.hapticEnabled) }
  }

  /// 震动强度 0...4（弱到强），默认 2。
  static var hapticIntensity: Int {
    get {
      let value = defaults.object(forKey: Key.hapticIntensity) as? Int ?? 2
      return min(max(value, 0), 4)
    }
    set { defaults.set(min(max(newValue, 0), 4), forKey: Key.hapticIntensity) }
  }

  /// 上次已记录的剪贴板 changeCount，避免键盘每次唤起重复补记同一条。
  static var lastPasteboardChangeCount: Int {
    get { defaults.object(forKey: Key.lastPasteboardChangeCount) as? Int ?? -1 }
    set { defaults.set(newValue, forKey: Key.lastPasteboardChangeCount) }
  }
}

// MARK: - 数据模型

struct CleanIMEClipboardItem: Codable, Equatable {
  var id: UUID
  var text: String
  var createdAt: Date
}

struct CleanIMEPhrase: Codable, Equatable {
  var id: UUID
  var text: String
  var pinned: Bool
  /// 排序权重，越小越靠前（置顶组内同样按此排序）。
  var sortOrder: Int
  var createdAt: Date
}

// MARK: - 存储（扩展沙盒 Documents/CleanIME/*.json）

/// 剪贴板历史 + 常用短语存储。全部方法应在主线程调用
/// （采集通知与面板 UI 均在主线程），内部另有锁兜底。
final class CleanIMEStore {
  static let shared = CleanIMEStore()

  static let maxClipboardItems = 50
  static let maxClipboardTextLength = 10_000
  static let clipboardExpiryDays = 7

  private let lock = NSLock()
  private var clipboardItemsCache: [CleanIMEClipboardItem]?
  private var phrasesCache: [CleanIMEPhrase]?

  private init() {}

  // MARK: 路径

  /// 扩展沙盒 Documents/CleanIME/（键盘扩展的 documentDirectory 即其自身沙盒）。
  private var directoryURL: URL {
    let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return documents.appendingPathComponent("CleanIME", isDirectory: true)
  }

  private var clipboardFileURL: URL { directoryURL.appendingPathComponent("clipboard.json") }
  private var phrasesFileURL: URL { directoryURL.appendingPathComponent("phrases.json") }

  // MARK: 剪贴板历史

  /// 历史列表，新到旧；读取时顺带清理过期项。
  var clipboardItems: [CleanIMEClipboardItem] {
    lock.lock()
    defer { lock.unlock() }
    return loadClipboardLocked()
  }

  /// 记录一条。去重（同文案移至顶部并刷新时间）、单条截断至上限、
  /// 总数截断至上限、过期清理。空白内容不记录。
  func addClipboard(text: String) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    let stored = String(text.prefix(Self.maxClipboardTextLength))
    lock.lock()
    defer { lock.unlock() }
    var items = loadClipboardLocked()
    items.removeAll { $0.text == stored }
    items.insert(CleanIMEClipboardItem(id: UUID(), text: stored, createdAt: Date()), at: 0)
    if items.count > Self.maxClipboardItems {
      items = Array(items.prefix(Self.maxClipboardItems))
    }
    clipboardItemsCache = items
    saveLocked(items, to: clipboardFileURL)
  }

  func deleteClipboard(id: UUID) {
    lock.lock()
    defer { lock.unlock() }
    var items = loadClipboardLocked()
    items.removeAll { $0.id == id }
    clipboardItemsCache = items
    saveLocked(items, to: clipboardFileURL)
  }

  func clearClipboard() {
    lock.lock()
    defer { lock.unlock() }
    clipboardItemsCache = []
    saveLocked([CleanIMEClipboardItem](), to: clipboardFileURL)
  }

  private func loadClipboardLocked() -> [CleanIMEClipboardItem] {
    if let cached = clipboardItemsCache { return cached }
    var items: [CleanIMEClipboardItem] = loadLocked(from: clipboardFileURL) ?? []
    let cutoff = Date().addingTimeInterval(-Double(Self.clipboardExpiryDays) * 24 * 3600)
    let before = items.count
    items.removeAll { $0.createdAt < cutoff }
    items.sort { $0.createdAt > $1.createdAt }
    if items.count > Self.maxClipboardItems {
      items = Array(items.prefix(Self.maxClipboardItems))
    }
    clipboardItemsCache = items
    if items.count != before {
      saveLocked(items, to: clipboardFileURL)
    }
    return items
  }

  // MARK: 常用短语

  /// 短语列表：置顶在前，组内按 sortOrder、创建时间排序。
  var phrases: [CleanIMEPhrase] {
    lock.lock()
    defer { lock.unlock() }
    return loadPhrasesLocked()
  }

  /// 新增短语；同文案已存在时返回 false（不重复添加）。
  @discardableResult
  func addPhrase(text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    lock.lock()
    defer { lock.unlock() }
    var phrases = loadPhrasesLocked()
    guard !phrases.contains(where: { $0.text == trimmed }) else { return false }
    let nextOrder = (phrases.map(\.sortOrder).max() ?? -1) + 1
    phrases.append(CleanIMEPhrase(
      id: UUID(), text: trimmed, pinned: false,
      sortOrder: nextOrder, createdAt: Date()
    ))
    phrases = sortedPhrases(phrases)
    phrasesCache = phrases
    saveLocked(phrases, to: phrasesFileURL)
    return true
  }

  func deletePhrase(id: UUID) {
    lock.lock()
    defer { lock.unlock() }
    var phrases = loadPhrasesLocked()
    phrases.removeAll { $0.id == id }
    phrasesCache = phrases
    saveLocked(phrases, to: phrasesFileURL)
  }

  /// 置顶 / 取消置顶。置顶时移到置顶组最前，取消时回到普通组最前。
  func togglePinPhrase(id: UUID) {
    lock.lock()
    defer { lock.unlock() }
    var phrases = loadPhrasesLocked()
    guard let index = phrases.firstIndex(where: { $0.id == id }) else { return }
    phrases[index].pinned.toggle()
    let minOrder = (phrases.map(\.sortOrder).min() ?? 0) - 1
    phrases[index].sortOrder = minOrder
    phrases = sortedPhrases(phrases)
    phrasesCache = phrases
    saveLocked(phrases, to: phrasesFileURL)
  }

  private func loadPhrasesLocked() -> [CleanIMEPhrase] {
    if let cached = phrasesCache { return cached }
    let loaded: [CleanIMEPhrase] = loadLocked(from: phrasesFileURL) ?? []
    let sorted = sortedPhrases(loaded)
    phrasesCache = sorted
    return sorted
  }

  private func sortedPhrases(_ phrases: [CleanIMEPhrase]) -> [CleanIMEPhrase] {
    phrases.sorted {
      if $0.pinned != $1.pinned { return $0.pinned }
      if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
      return $0.createdAt < $1.createdAt
    }
  }

  // MARK: 文件读写

  private func loadLocked<T: Decodable>(from url: URL) -> T? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try? decoder.decode(T.self, from: data)
  }

  /// 原子写 + 文件保护（首次解锁后可读，键盘唤起时设备通常已解锁）。
  private func saveLocked<T: Encodable>(_ value: T, to url: URL) {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    guard let data = try? encoder.encode(value) else { return }
    let fm = FileManager.default
    try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
}

// MARK: - 剪贴板采集

/// 在键盘可见期间把系统剪贴板新文本记入历史。
///
/// iOS 约束：
/// - 读 UIPasteboard 需「允许完全访问」；无完全访问时 start 直接 no-op。
/// - 键盘未唤起时无法监听，只能在唤起时补记最新一条，中间复制的多条会丢
///   （第三方键盘共同限制）。
/// - 读 .string 可能触发系统粘贴提示条，故先用 changeCount + hasStrings +
///   类型检查做前置过滤，确认值得读才读。
/// - 密码管理器等的 Concealed / Transient / AutoGenerated 内容一律不记录。
final class ClipboardCapture {
  static let shared = ClipboardCapture()

  private let store: CleanIMEStore
  private var observer: NSObjectProtocol?
  private var hasFullAccess = false

  /// 不记录的 pasteboard 类型（nspasteboard.org 约定，密码管理器普遍遵守）。
  private static let sensitiveTypes: Set<String> = [
    "org.nspasteboard.ConcealedType",
    "org.nspasteboard.TransientType",
    "org.nspasteboard.AutoGeneratedType",
  ]

  init(store: CleanIMEStore = .shared) {
    self.store = store
  }

  /// 键盘唤起时调用（viewWillAppear）：补记当前剪贴板 + 监听后续变化。
  /// 记录开关关闭时仍保持监听（captureIfChanged 内检查开关），
  /// 这样面板里重新打开开关后无需重启键盘即可继续记录。
  func start(hasFullAccess: Bool) {
    self.hasFullAccess = hasFullAccess
    guard hasFullAccess else {
      stop()
      return
    }
    captureIfChanged()
    guard observer == nil else { return }
    observer = NotificationCenter.default.addObserver(
      forName: UIPasteboard.changedNotification, object: nil, queue: .main
    ) { [weak self] _ in
      self?.captureIfChanged()
    }
  }

  /// 键盘收起时调用（viewWillDisappear）。
  func stop() {
    if let observer {
      NotificationCenter.default.removeObserver(observer)
    }
    observer = nil
  }

  /// 面板里刚打开记录开关时调用：立即补记当前剪贴板一条。
  func captureNow() {
    guard hasFullAccess else { return }
    captureIfChanged()
  }

  private func captureIfChanged() {
    guard CleanIMESettings.clipboardEnabled else { return }
    let pasteboard = UIPasteboard.general
    guard pasteboard.changeCount != CleanIMESettings.lastPasteboardChangeCount else { return }
    // 先记下 changeCount，即使本次不记录（如敏感类型）也不反复检查同一条。
    CleanIMESettings.lastPasteboardChangeCount = pasteboard.changeCount
    guard pasteboard.hasStrings else { return }
    guard Set(pasteboard.types).isDisjoint(with: Self.sensitiveTypes) else { return }
    guard let text = pasteboard.string else { return }
    store.addClipboard(text: text)
  }
}

// MARK: - 音效包 / 皮肤清单

struct CleanIMESoundPack {
  let id: String
  let name: String
}

/// 11 种键盘音效（每种 3 个变体 WAV：<id>_1/_2/_3.wav）。
let cleanIMESoundPacks: [CleanIMESoundPack] = [
  CleanIMESoundPack(id: "qingzhou_blue", name: "青轴"),
  CleanIMESoundPack(id: "chazhou_brown", name: "茶轴"),
  CleanIMESoundPack(id: "hongzhou_red", name: "红轴"),
  CleanIMESoundPack(id: "heizhou_black", name: "黑轴"),
  CleanIMESoundPack(id: "jingdianrong_topre", name: "静电容"),
  CleanIMESoundPack(id: "bomo_membrane", name: "薄膜"),
  // 独特音效（程序合成，非大众机械轴款）
  CleanIMESoundPack(id: "daziji_typewriter", name: "老打字机"),
  CleanIMESoundPack(id: "muyu_woodfish", name: "木鱼"),
  CleanIMESoundPack(id: "shuidi_droplet", name: "水滴石"),
  CleanIMESoundPack(id: "jieji_arcade", name: "街机按钮"),
  CleanIMESoundPack(id: "zhutong_bamboo", name: "竹筒敲击"),
]

struct CleanIMESkin {
  /// "system" 或 hamster.yaml colorSchemas 中的 schemaName。
  let id: String
  let name: String
}

/// 皮肤清单：跟随系统 + 5 套配色预设 + 12 套图案皮肤。
let cleanIMESkins: [CleanIMESkin] = [
  CleanIMESkin(id: "system", name: "跟随系统"),
  CleanIMESkin(id: "clean_light", name: "浅色清爽"),
  CleanIMESkin(id: "clean_dark", name: "深色夜晚"),
  CleanIMESkin(id: "clean_green", name: "护眼绿"),
  CleanIMESkin(id: "clean_pink", name: "少女粉"),
  CleanIMESkin(id: "clean_mono", name: "极简黑白"),
  // 图案皮肤（程序生成背景图，低对比底纹不影响按键辨识）
  CleanIMESkin(id: "pattern_shanshui", name: "图案・山水国风"),
  CleanIMESkin(id: "pattern_xingkong", name: "图案・星空"),
  CleanIMESkin(id: "pattern_yinghua", name: "图案・樱花"),
  CleanIMESkin(id: "pattern_tanqianwei", name: "图案・碳纤维"),
  CleanIMESkin(id: "pattern_jiguang", name: "图案・极光"),
  CleanIMESkin(id: "pattern_maomi", name: "图案・猫咪"),
  // 独特图案皮肤（程序生成纹样，低对比底纹）
  CleanIMESkin(id: "pattern_dunhuang", name: "图案・敦煌飞天纹样"),
  CleanIMESkin(id: "pattern_qinghua", name: "图案・青花瓷裂纹"),
  CleanIMESkin(id: "pattern_heijiao", name: "图案・黑胶唱片纹"),
  CleanIMESkin(id: "pattern_dianluban", name: "图案・电路板霓虹"),
  CleanIMESkin(id: "pattern_zhuying", name: "图案・水墨竹影"),
  CleanIMESkin(id: "pattern_rongyan", name: "图案・熔岩黑曜石"),
]

/// 图案皮肤对应的按键配色方案（背景图 + 协调配色）。
let cleanIMEPatternSkinSchema: [String: String] = [
  "pattern_shanshui": "clean_green",
  "pattern_xingkong": "clean_dark",
  "pattern_yinghua": "clean_pink",
  "pattern_tanqianwei": "clean_dark",
  "pattern_jiguang": "clean_dark",
  "pattern_maomi": "clean_light",
  "pattern_dunhuang": "clean_light",
  "pattern_qinghua": "clean_light",
  "pattern_heijiao": "clean_dark",
  "pattern_dianluban": "clean_dark",
  "pattern_zhuying": "clean_green",
  "pattern_rongyan": "clean_dark",
]

// MARK: - 按键音效引擎

/// 替换 AudioFeedback.engine：选了音效包且开关开时播 WAV（随机变体），
/// 未选 / 关闭 / 文件缺失 / 播放失败时回退系统按键音。
final class CleanIMEAudioEngine: AudioFeedbackEngine {
  static let shared = CleanIMEAudioEngine()

  /// 当前包预加载的 player 池（3 个变体）。
  private var players: [AVAudioPlayer] = []
  private var loadedPackID: String?

  private init() {}

  /// 安装为全局按键音引擎并预加载当前包。重复调用安全。
  static func install() {
    AudioFeedback.engine = shared
    shared.reload()
  }

  /// 设置变化（选包 / 音量）后调用：重载 player 池。
  func reload() {
    guard CleanIMESettings.soundEnabled, let pack = CleanIMESettings.soundPack else {
      players = []
      loadedPackID = nil
      return
    }
    loadPlayers(packID: pack)
  }

  func trigger(_ audio: AudioFeedback) {
    guard audio != .none else { return }
    if CleanIMESettings.soundEnabled,
       let pack = CleanIMESettings.soundPack,
       playRandom(packID: pack) {
      return
    }
    // 回退系统音（与 StandardAudioFeedbackEngine 行为一致）。
    DispatchQueue.global().async {
      AudioServicesPlaySystemSound(audio.id)
    }
  }

  /// 面板点选音效包时试听：不受 soundEnabled 影响；pack 为 nil 播系统音。
  func preview(packID: String?) {
    if let packID, playRandom(packID: packID) {
      return
    }
    DispatchQueue.global().async {
      AudioServicesPlaySystemSound(AudioFeedback.input.id)
    }
  }

  // MARK: 私有

  @discardableResult
  private func playRandom(packID: String) -> Bool {
    if loadedPackID != packID || players.isEmpty {
      loadPlayers(packID: packID)
    }
    guard let player = players.randomElement() else { return false }
    player.volume = CleanIMESettings.soundVolume
    player.currentTime = 0
    return player.play()
  }

  private func loadPlayers(packID: String) {
    loadedPackID = packID
    players = (1...3).compactMap { variant in
      guard let url = soundURL(packID: packID, variant: variant),
            let player = try? AVAudioPlayer(contentsOf: url) else {
        return nil
      }
      player.volume = CleanIMESettings.soundVolume
      player.prepareToPlay()
      return player
    }
    if !players.isEmpty {
      // ambient + mixWithOthers：不打断用户正在播放的音乐/视频。
      try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
      try? AVAudioSession.sharedInstance().setActive(true)
    }
  }

  /// 资源定位多路兜底：SPM .process 资源子目录保留情况因工具链而异，
  /// 依次尝试子目录、平铺、bundle 内相对路径。
  private func soundURL(packID: String, variant: Int) -> URL? {
    let name = "\(packID)_\(variant)"
    if let url = Bundle.module.url(forResource: name, withExtension: "wav", subdirectory: "CleanIMESounds") {
      return url
    }
    if let url = Bundle.module.url(forResource: name, withExtension: "wav") {
      return url
    }
    let direct = Bundle.module.bundleURL
      .appendingPathComponent("CleanIMESounds", isDirectory: true)
      .appendingPathComponent("\(name).wav")
    return FileManager.default.fileExists(atPath: direct.path) ? direct : nil
  }
}

// MARK: - 按键震动引擎

/// 替换 HapticFeedback.engine：按面板设置决定开关与强度，
/// 不依赖主 App 配置（无 App Group 时主 App 震动设置键盘读不到）。
final class CleanIMEHapticEngine: HapticFeedbackEngine {
  static let shared = CleanIMEHapticEngine()
  private var generators: [Int: UIImpactFeedbackGenerator] = [:]
  private init() {}

  static func install() {
    HapticFeedback.engine = shared
  }

  private func style(for intensity: Int) -> UIImpactFeedbackGenerator.FeedbackStyle {
    switch intensity {
    case 0: return .soft
    case 1: return .light
    case 3: return .rigid
    case 4: return .heavy
    default: return .medium
    }
  }

  func prepare(_ feedback: HapticFeedback) {
    guard CleanIMESettings.hapticEnabled, feedback != .none else { return }
    generator().prepare()
  }

  func trigger(_ feedback: HapticFeedback) {
    guard CleanIMESettings.hapticEnabled, feedback != .none else { return }
    generator().impactOccurred()
  }

  private func generator() -> UIImpactFeedbackGenerator {
    let intensity = CleanIMESettings.hapticIntensity
    if let existing = generators[intensity] { return existing }
    let created = UIImpactFeedbackGenerator(style: style(for: intensity))
    generators[intensity] = created
    return created
  }

  /// 面板调整震动时试震一下。
  func preview() {
    guard CleanIMESettings.hapticEnabled else { return }
    generator().impactOccurred()
  }
}

// MARK: - 键盘高度拖拽拉伸手柄

/// 键盘顶部边缘拖拽条（仿微信输入法）：上下拖动手动拉伸键盘高矮。
/// 拖动中节流发 cleanIMEKeyboardResize 实时重建，松手保存倍率。
final class CleanIMEDragHandleView: UIView {
  private var startScale: Double = 1
  private var lastNotifiedScale: Double = 1
  private let indicator = UIView()

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    indicator.backgroundColor = UIColor.label.withAlphaComponent(0.25)
    indicator.layer.cornerRadius = 2
    indicator.translatesAutoresizingMaskIntoConstraints = false
    addSubview(indicator)
    NSLayoutConstraint.activate([
      indicator.centerXAnchor.constraint(equalTo: centerXAnchor),
      indicator.centerYAnchor.constraint(equalTo: centerYAnchor),
      indicator.widthAnchor.constraint(equalToConstant: 36),
      indicator.heightAnchor.constraint(equalToConstant: 4),
    ])
    let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
    addGestureRecognizer(pan)
    isUserInteractionEnabled = true
    accessibilityLabel = "拖动调整键盘高度"
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
    switch gesture.state {
    case .began:
      startScale = CleanIMESettings.keyboardSizeScale
      lastNotifiedScale = startScale
      indicator.backgroundColor = UIColor.label.withAlphaComponent(0.5)
    case .changed:
      // 上拖变高、下拖变矮；约 200pt 对应 1.0 倍率
      let delta = -Double(gesture.translation(in: self).y) / 200.0
      let scale = min(max(startScale + delta, 0.7), 1.5)
      CleanIMESettings.keyboardSizeScale = scale
      if abs(scale - lastNotifiedScale) >= 0.04 {
        lastNotifiedScale = scale
        NotificationCenter.default.post(name: .cleanIMEKeyboardResize, object: nil)
      }
    case .ended, .cancelled, .failed:
      indicator.backgroundColor = UIColor.label.withAlphaComponent(0.25)
      NotificationCenter.default.post(name: .cleanIMEKeyboardResize, object: nil)
    default:
      break
    }
  }
}

// MARK: - 皮肤应用（改扩展沙盒 hamster.yaml 三行）

enum CleanIMESkinApplier {
  /// 把皮肤选择写入扩展沙盒 hamster.yaml：
  /// - 跟随系统：enableColorSchema: false（light/dark 清空）
  /// - 其余：enableColorSchema: true，light 与 dark 都设为该 schema，
  ///   保证选什么皮肤就固定显示什么，不随系统深浅色跳变。
  /// 仅正则替换这三行，保留文件其余内容。成功返回 true。
  /// 生效时机：键盘下次唤起重新读配置，故面板提示「收起键盘重新唤起生效」。
  @discardableResult
  static func apply(skinID: String) -> Bool {
    let url = FileManager.appGroupSharedSupportDirectoryURL
      .appendingPathComponent("hamster.yaml")
    guard var text = try? String(contentsOf: url, encoding: .utf8) else {
      return false
    }
    let isSystem = skinID == "system"
    let schema = isSystem ? "" : (cleanIMEPatternSkinSchema[skinID] ?? skinID)
    guard replaceFirst(in: &text, key: "enableColorSchema",
                       value: isSystem ? "false" : "true"),
          replaceFirst(in: &text, key: "useColorSchemaForLight",
                       value: "\"\(schema)\""),
          replaceFirst(in: &text, key: "useColorSchemaForDark",
                       value: "\"\(schema)\"") else {
      return false
    }
    do {
      try text.write(to: url, atomically: true, encoding: .utf8)
      CleanIMESettings.skinName = skinID
      NotificationCenter.default.post(name: .cleanIMESkinChanged, object: nil)
      return true
    } catch {
      return false
    }
  }

  /// 替换首个「<缩进>key: ...」整行的值，保留缩进与其余行。
  static func replaceFirst(in text: inout String, key: String, value: String) -> Bool {
    let pattern = "(?m)^(\\s*\(key):).*$"
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let match = regex.firstMatch(
            in: text, range: NSRange(text.startIndex..., in: text)) else {
      return false
    }
    let replacement = "$1 \(value)"
    text = regex.stringByReplacingMatches(
      in: text, range: match.range, withTemplate: replacement)
    return true
  }
}

// MARK: - 布局应用（26键 / 九宫格，改扩展沙盒 hamster.yaml）

/// 无 App Group 时主 App 里的布局设置写在主 App 沙盒，键盘扩展读不到，
/// 故布局切换放键盘面板内：改扩展沙盒 hamster.yaml 的 useKeyboardType，
/// 并发通知即时切换。注意九宫格必须同步切 Rime 方案到 t9（26键为
/// wanxiang），只换布局不换方案时数字键不被引擎接受、直接上屏数字。
enum CleanIMELayoutApplier {
  static let layouts: [(id: String, name: String)] = [
    ("chinese", "26键全键盘"),
    ("chineseNineGrid", "九宫格（九键）"),
  ]

  static let sizes: [(scale: Double, name: String)] = [
    (0.85, "小"),
    (1.0, "标准"),
    (1.15, "大"),
    (1.3, "特大"),
  ]

  @discardableResult
  static func apply(layoutID: String) -> Bool {
    let url = FileManager.appGroupSharedSupportDirectoryURL
      .appendingPathComponent("hamster.yaml")
    guard var text = try? String(contentsOf: url, encoding: .utf8) else {
      return false
    }
    guard CleanIMESkinApplier.replaceFirst(
      in: &text, key: "useKeyboardType", value: layoutID) else {
      return false
    }
    do {
      try text.write(to: url, atomically: true, encoding: .utf8)
      CleanIMESettings.keyboardLayout = layoutID
      NotificationCenter.default.post(
        name: .cleanIMELayoutChanged, object: nil, userInfo: ["layout": layoutID])
      return true
    } catch {
      return false
    }
  }
}

// MARK: - 面板视图（剪贴板 / 短语 / 布局 / 皮肤 / 音效 五页）

/// 覆盖键盘区的面板。点选文字经 onSelect 回调交给 KeyboardRootView
/// （其再 post cleanIMEInsertText 并隐藏面板）。
/// 颜色全用系统色，深色模式自动适配。
final class CleanIMEPanelView: UIView {
  var onSelect: ((String) -> Void)?

  private let store = CleanIMEStore.shared

  private enum Page: Int, CaseIterable {
    case clipboard, phrases, layout, skins, sounds
  }

  // MARK: 子视图

  private let segmentedControl: UISegmentedControl = {
    let control = UISegmentedControl(items: ["剪贴板", "短语", "布局", "皮肤", "音效"])
    control.selectedSegmentIndex = 0
    control.translatesAutoresizingMaskIntoConstraints = false
    return control
  }()

  private var pageContainers: [UIView] = []

  // 剪贴板页
  private let clipboardTable = CleanIMEPanelView.makeTable()
  private let clipboardSwitch = UISwitch()
  private let clipboardClearButton = UIButton(type: .system)

  // 短语页
  private let phrasesTable = CleanIMEPanelView.makeTable()
  private let phraseTextField: UITextField = {
    let field = UITextField()
    field.placeholder = "输入常用短语"
    field.borderStyle = .roundedRect
    field.font = .systemFont(ofSize: 15)
    field.returnKeyType = .done
    field.translatesAutoresizingMaskIntoConstraints = false
    return field
  }()
  private let phraseAddButton = UIButton(type: .system)

  // 布局页
  private let layoutTable = CleanIMEPanelView.makeTable()
  private let layoutHintLabel: UILabel = {
    let label = UILabel()
    label.text = "布局即时切换；键盘高矮可拖顶部边缘手动拉伸"
    label.font = .systemFont(ofSize: 13)
    label.textColor = .secondaryLabel
    label.textAlignment = .center
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  // 皮肤页
  private let skinsTable = CleanIMEPanelView.makeTable()
  private let skinHintLabel: UILabel = {
    let label = UILabel()
    label.text = "选择后收起键盘重新唤起生效"
    label.font = .systemFont(ofSize: 13)
    label.textColor = .secondaryLabel
    label.textAlignment = .center
    label.translatesAutoresizingMaskIntoConstraints = false
    return label
  }()

  // 音效页
  private let soundsTable = CleanIMEPanelView.makeTable()
  private let soundSwitch = UISwitch()
  private let hapticSwitch = UISwitch()
  private let hapticSlider: UISlider = {
    let slider = UISlider()
    slider.minimumValue = 0
    slider.maximumValue = 4
    slider.translatesAutoresizingMaskIntoConstraints = false
    return slider
  }()
  private let volumeSlider: UISlider = {
    let slider = UISlider()
    slider.minimumValue = 0
    slider.maximumValue = 1
    slider.translatesAutoresizingMaskIntoConstraints = false
    return slider
  }()

  private static func makeTable() -> UITableView {
    let table = UITableView(frame: .zero, style: .plain)
    table.translatesAutoresizingMaskIntoConstraints = false
    table.backgroundColor = .systemBackground
    table.separatorColor = .separator
    table.rowHeight = UITableView.automaticDimension
    table.estimatedRowHeight = 44
    table.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
    return table
  }

  // MARK: 初始化

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .systemBackground
    buildHierarchy()
    buildConstraints()
    wireActions()
    reload()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func buildHierarchy() {
    addSubview(segmentedControl)

    // 剪贴板页：顶部开关 + 清空，下方列表
    let clipboardPage = UIView()
    let clipboardTitle = makeLabel("记录剪贴板")
    clipboardClearButton.setTitle("清空", for: .normal)
    clipboardClearButton.titleLabel?.font = .systemFont(ofSize: 15)
    [clipboardTitle, clipboardSwitch, clipboardClearButton, clipboardTable]
      .forEach { clipboardPage.addSubview($0) }
    clipboardTitle.translatesAutoresizingMaskIntoConstraints = false
    clipboardSwitch.translatesAutoresizingMaskIntoConstraints = false
    clipboardClearButton.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      clipboardTitle.leadingAnchor.constraint(equalTo: clipboardPage.leadingAnchor, constant: 16),
      clipboardTitle.centerYAnchor.constraint(equalTo: clipboardSwitch.centerYAnchor),
      clipboardSwitch.leadingAnchor.constraint(equalTo: clipboardTitle.trailingAnchor, constant: 8),
      clipboardSwitch.topAnchor.constraint(equalTo: clipboardPage.topAnchor, constant: 8),
      clipboardClearButton.trailingAnchor.constraint(equalTo: clipboardPage.trailingAnchor, constant: -16),
      clipboardClearButton.centerYAnchor.constraint(equalTo: clipboardSwitch.centerYAnchor),
      clipboardTable.topAnchor.constraint(equalTo: clipboardSwitch.bottomAnchor, constant: 8),
      clipboardTable.leadingAnchor.constraint(equalTo: clipboardPage.leadingAnchor),
      clipboardTable.trailingAnchor.constraint(equalTo: clipboardPage.trailingAnchor),
      clipboardTable.bottomAnchor.constraint(equalTo: clipboardPage.bottomAnchor),
    ])

    // 短语页：顶部内嵌输入框 + 添加按钮（自包含，不依赖 presenter 弹框），下方列表
    let phrasesPage = UIView()
    phraseAddButton.setTitle("添加", for: .normal)
    phraseAddButton.titleLabel?.font = .systemFont(ofSize: 15)
    [phraseTextField, phraseAddButton, phrasesTable]
      .forEach { phrasesPage.addSubview($0) }
    phraseAddButton.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      phraseTextField.leadingAnchor.constraint(equalTo: phrasesPage.leadingAnchor, constant: 16),
      phraseTextField.topAnchor.constraint(equalTo: phrasesPage.topAnchor, constant: 8),
      phraseTextField.heightAnchor.constraint(equalToConstant: 36),
      phraseAddButton.leadingAnchor.constraint(equalTo: phraseTextField.trailingAnchor, constant: 8),
      phraseAddButton.trailingAnchor.constraint(equalTo: phrasesPage.trailingAnchor, constant: -16),
      phraseAddButton.centerYAnchor.constraint(equalTo: phraseTextField.centerYAnchor),
      phrasesTable.topAnchor.constraint(equalTo: phraseTextField.bottomAnchor, constant: 8),
      phrasesTable.leadingAnchor.constraint(equalTo: phrasesPage.leadingAnchor),
      phrasesTable.trailingAnchor.constraint(equalTo: phrasesPage.trailingAnchor),
      phrasesTable.bottomAnchor.constraint(equalTo: phrasesPage.bottomAnchor),
    ])

    // 布局页：列表 + 底部提示
    let layoutPage = UIView()
    [layoutTable, layoutHintLabel].forEach { layoutPage.addSubview($0) }
    NSLayoutConstraint.activate([
      layoutTable.topAnchor.constraint(equalTo: layoutPage.topAnchor),
      layoutTable.leadingAnchor.constraint(equalTo: layoutPage.leadingAnchor),
      layoutTable.trailingAnchor.constraint(equalTo: layoutPage.trailingAnchor),
      layoutTable.bottomAnchor.constraint(equalTo: layoutHintLabel.topAnchor, constant: -4),
      layoutHintLabel.leadingAnchor.constraint(equalTo: layoutPage.leadingAnchor, constant: 16),
      layoutHintLabel.trailingAnchor.constraint(equalTo: layoutPage.trailingAnchor, constant: -16),
      layoutHintLabel.bottomAnchor.constraint(equalTo: layoutPage.bottomAnchor, constant: -8),
    ])

    // 皮肤页：列表 + 底部提示
    let skinsPage = UIView()
    [skinsTable, skinHintLabel].forEach { skinsPage.addSubview($0) }
    NSLayoutConstraint.activate([
      skinsTable.topAnchor.constraint(equalTo: skinsPage.topAnchor),
      skinsTable.leadingAnchor.constraint(equalTo: skinsPage.leadingAnchor),
      skinsTable.trailingAnchor.constraint(equalTo: skinsPage.trailingAnchor),
      skinsTable.bottomAnchor.constraint(equalTo: skinHintLabel.topAnchor, constant: -4),
      skinHintLabel.leadingAnchor.constraint(equalTo: skinsPage.leadingAnchor, constant: 16),
      skinHintLabel.trailingAnchor.constraint(equalTo: skinsPage.trailingAnchor, constant: -16),
      skinHintLabel.bottomAnchor.constraint(equalTo: skinsPage.bottomAnchor, constant: -8),
    ])

    // 音效页：顶部开关 + 音量滑杆，下方列表（系统默认 + 11 种）
    let soundsPage = UIView()
    let soundTitle = makeLabel("按键音效")
    let volumeTitle = makeLabel("音量")
    let hapticTitle = makeLabel("按键震动")
    let hapticIntensityTitle = makeLabel("震动强度")
    [soundTitle, soundSwitch, volumeTitle, volumeSlider,
     hapticTitle, hapticSwitch, hapticIntensityTitle, hapticSlider, soundsTable]
      .forEach { soundsPage.addSubview($0) }
    soundTitle.translatesAutoresizingMaskIntoConstraints = false
    soundSwitch.translatesAutoresizingMaskIntoConstraints = false
    volumeTitle.translatesAutoresizingMaskIntoConstraints = false
    hapticTitle.translatesAutoresizingMaskIntoConstraints = false
    hapticSwitch.translatesAutoresizingMaskIntoConstraints = false
    hapticIntensityTitle.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      soundTitle.leadingAnchor.constraint(equalTo: soundsPage.leadingAnchor, constant: 16),
      soundTitle.centerYAnchor.constraint(equalTo: soundSwitch.centerYAnchor),
      soundSwitch.leadingAnchor.constraint(equalTo: soundTitle.trailingAnchor, constant: 8),
      soundSwitch.topAnchor.constraint(equalTo: soundsPage.topAnchor, constant: 8),
      volumeTitle.leadingAnchor.constraint(equalTo: soundsPage.leadingAnchor, constant: 16),
      volumeTitle.centerYAnchor.constraint(equalTo: volumeSlider.centerYAnchor),
      volumeSlider.leadingAnchor.constraint(equalTo: volumeTitle.trailingAnchor, constant: 8),
      volumeSlider.trailingAnchor.constraint(equalTo: soundsPage.trailingAnchor, constant: -16),
      volumeSlider.topAnchor.constraint(equalTo: soundSwitch.bottomAnchor, constant: 8),
      hapticTitle.leadingAnchor.constraint(equalTo: soundsPage.leadingAnchor, constant: 16),
      hapticTitle.centerYAnchor.constraint(equalTo: hapticSwitch.centerYAnchor),
      hapticSwitch.leadingAnchor.constraint(equalTo: hapticTitle.trailingAnchor, constant: 8),
      hapticSwitch.topAnchor.constraint(equalTo: volumeSlider.bottomAnchor, constant: 8),
      hapticIntensityTitle.leadingAnchor.constraint(equalTo: soundsPage.leadingAnchor, constant: 16),
      hapticIntensityTitle.centerYAnchor.constraint(equalTo: hapticSlider.centerYAnchor),
      hapticSlider.leadingAnchor.constraint(equalTo: hapticIntensityTitle.trailingAnchor, constant: 8),
      hapticSlider.trailingAnchor.constraint(equalTo: soundsPage.trailingAnchor, constant: -16),
      hapticSlider.topAnchor.constraint(equalTo: hapticSwitch.bottomAnchor, constant: 8),
      soundsTable.topAnchor.constraint(equalTo: hapticSlider.bottomAnchor, constant: 8),
      soundsTable.leadingAnchor.constraint(equalTo: soundsPage.leadingAnchor),
      soundsTable.trailingAnchor.constraint(equalTo: soundsPage.trailingAnchor),
      soundsTable.bottomAnchor.constraint(equalTo: soundsPage.bottomAnchor),
    ])

    pageContainers = [clipboardPage, phrasesPage, layoutPage, skinsPage, soundsPage]
    for page in pageContainers {
      page.translatesAutoresizingMaskIntoConstraints = false
      addSubview(page)
    }
    showPage(.clipboard)
  }

  private func buildConstraints() {
    var constraints: [NSLayoutConstraint] = [
      segmentedControl.topAnchor.constraint(equalTo: topAnchor, constant: 8),
      segmentedControl.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
      segmentedControl.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
    ]
    for page in pageContainers {
      constraints += [
        page.topAnchor.constraint(equalTo: segmentedControl.bottomAnchor, constant: 8),
        page.leadingAnchor.constraint(equalTo: leadingAnchor),
        page.trailingAnchor.constraint(equalTo: trailingAnchor),
        page.bottomAnchor.constraint(equalTo: bottomAnchor),
      ]
    }
    NSLayoutConstraint.activate(constraints)
  }

  private func wireActions() {
    segmentedControl.addTarget(self, action: #selector(segmentChanged), for: .valueChanged)
    clipboardSwitch.addTarget(self, action: #selector(clipboardSwitchChanged), for: .valueChanged)
    clipboardClearButton.addTarget(self, action: #selector(clearClipboardTapped), for: .touchUpInside)
    phraseAddButton.addTarget(self, action: #selector(addPhraseTapped), for: .touchUpInside)
    phraseTextField.delegate = self
    soundSwitch.addTarget(self, action: #selector(soundSwitchChanged), for: .valueChanged)
    hapticSwitch.addTarget(self, action: #selector(hapticSwitchChanged), for: .valueChanged)
    hapticSlider.addTarget(self, action: #selector(hapticIntensityChanged), for: .valueChanged)
    volumeSlider.addTarget(self, action: #selector(volumeChanged), for: .valueChanged)
    for table in [clipboardTable, phrasesTable, layoutTable, skinsTable, soundsTable] {
      table.dataSource = self
      table.delegate = self
    }
  }

  private func makeLabel(_ text: String) -> UILabel {
    let label = UILabel()
    label.text = text
    label.font = .systemFont(ofSize: 15)
    label.textColor = .label
    return label
  }

  /// 打开指定页（0剪贴板 1短语 2布局 3皮肤 4音效震动），工具栏入口用。
  func openPage(_ index: Int) {
    guard let page = Page(rawValue: index) else { return }
    segmentedControl.selectedSegmentIndex = index
    showPage(page)
    reload()
  }

  private func showPage(_ page: Page) {
    for (index, container) in pageContainers.enumerated() {
      container.isHidden = index != page.rawValue
    }
  }

  // MARK: 刷新

  /// 面板显示时调用：同步开关/滑杆状态并刷新全部列表。
  func reload() {
    clipboardSwitch.isOn = CleanIMESettings.clipboardEnabled
    soundSwitch.isOn = CleanIMESettings.soundEnabled
    volumeSlider.value = CleanIMESettings.soundVolume
    hapticSwitch.isOn = CleanIMESettings.hapticEnabled
    hapticSlider.value = Float(CleanIMESettings.hapticIntensity)
    clipboardTable.reloadData()
    phrasesTable.reloadData()
    layoutTable.reloadData()
    skinsTable.reloadData()
    soundsTable.reloadData()
    updateEmptyStates()
  }

  private func updateEmptyStates() {
    clipboardTable.backgroundView = store.clipboardItems.isEmpty
      ? emptyLabel("暂无剪贴板记录\n复制文字后唤起键盘即可记录") : nil
    phrasesTable.backgroundView = store.phrases.isEmpty
      ? emptyLabel("暂无常用短语\n在上方输入后点「添加」") : nil
  }

  private func emptyLabel(_ text: String) -> UILabel {
    let label = UILabel()
    label.text = text
    label.numberOfLines = 0
    label.textAlignment = .center
    label.font = .systemFont(ofSize: 14)
    label.textColor = .secondaryLabel
    return label
  }

  // MARK: 动作

  @objc private func segmentChanged() {
    guard let page = Page(rawValue: segmentedControl.selectedSegmentIndex) else { return }
    phraseTextField.resignFirstResponder()
    showPage(page)
    reload()
  }

  @objc private func clipboardSwitchChanged() {
    CleanIMESettings.clipboardEnabled = clipboardSwitch.isOn
    if clipboardSwitch.isOn {
      ClipboardCapture.shared.captureNow()
      reload()
    }
  }

  @objc private func clearClipboardTapped() {
    store.clearClipboard()
    reload()
  }

  @objc private func addPhraseTapped() {
    let text = phraseTextField.text ?? ""
    if store.addPhrase(text: text) {
      phraseTextField.text = nil
    }
    reload()
  }

  @objc private func soundSwitchChanged() {
    CleanIMESettings.soundEnabled = soundSwitch.isOn
    CleanIMEAudioEngine.shared.reload()
    if soundSwitch.isOn {
      CleanIMEAudioEngine.shared.preview(packID: CleanIMESettings.soundPack)
    }
  }

  @objc private func hapticSwitchChanged() {
    CleanIMESettings.hapticEnabled = hapticSwitch.isOn
    CleanIMEHapticEngine.shared.preview()
  }

  @objc private func hapticIntensityChanged() {
    CleanIMESettings.hapticIntensity = Int(hapticSlider.value.rounded())
    CleanIMEHapticEngine.shared.preview()
  }

  @objc private func volumeChanged() {
    CleanIMESettings.soundVolume = volumeSlider.value
  }
}

// MARK: - UITextFieldDelegate

extension CleanIMEPanelView: UITextFieldDelegate {
  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    addPhraseTapped()
    textField.resignFirstResponder()
    return true
  }
}

// MARK: - UITableViewDataSource / Delegate

extension CleanIMEPanelView: UITableViewDataSource, UITableViewDelegate {
  func numberOfSections(in tableView: UITableView) -> Int {
    tableView == layoutTable ? 2 : 1
  }

  func tableView(
    _ tableView: UITableView, titleForHeaderInSection section: Int
  ) -> String? {
    guard tableView == layoutTable else { return nil }
    return section == 0 ? "键盘布局" : "键盘大小"
  }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    switch tableView {
    case clipboardTable: return store.clipboardItems.count
    case phrasesTable: return store.phrases.count
    case layoutTable:
      return section == 0 ? CleanIMELayoutApplier.layouts.count
        : CleanIMELayoutApplier.sizes.count
    case skinsTable: return cleanIMESkins.count
    case soundsTable: return cleanIMESoundPacks.count + 1
    default: return 0
    }
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
    cell.backgroundColor = .systemBackground
    cell.accessoryType = .none
    cell.textLabel?.textColor = .label
    cell.textLabel?.font = .systemFont(ofSize: 15)
    cell.textLabel?.numberOfLines = 2
    cell.detailTextLabel?.text = nil

    switch tableView {
    case clipboardTable:
      cell.textLabel?.text = store.clipboardItems[indexPath.row].text
    case phrasesTable:
      let phrase = store.phrases[indexPath.row]
      cell.textLabel?.text = (phrase.pinned ? "📌 " : "") + phrase.text
    case layoutTable:
      if indexPath.section == 0 {
        let layout = CleanIMELayoutApplier.layouts[indexPath.row]
        cell.textLabel?.text = layout.name
        cell.accessoryType = layout.id == CleanIMESettings.keyboardLayout ? .checkmark : .none
      } else {
        let size = CleanIMELayoutApplier.sizes[indexPath.row]
        cell.textLabel?.text = size.name
        cell.accessoryType = abs(size.scale - CleanIMESettings.keyboardSizeScale) < 0.01
          ? .checkmark : .none
      }
    case skinsTable:
      let skin = cleanIMESkins[indexPath.row]
      cell.textLabel?.text = skin.name
      cell.accessoryType = skin.id == CleanIMESettings.skinName ? .checkmark : .none
    case soundsTable:
      if indexPath.row == 0 {
        cell.textLabel?.text = "系统默认"
        cell.accessoryType = CleanIMESettings.soundPack == nil ? .checkmark : .none
      } else {
        let pack = cleanIMESoundPacks[indexPath.row - 1]
        cell.textLabel?.text = pack.name
        cell.accessoryType = pack.id == CleanIMESettings.soundPack ? .checkmark : .none
      }
    default:
      break
    }
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    switch tableView {
    case clipboardTable:
      onSelect?(store.clipboardItems[indexPath.row].text)
    case phrasesTable:
      onSelect?(store.phrases[indexPath.row].text)
    case layoutTable:
      if indexPath.section == 0 {
        let layout = CleanIMELayoutApplier.layouts[indexPath.row]
        if CleanIMELayoutApplier.apply(layoutID: layout.id) {
          layoutHintLabel.text = "已切换「\(layout.name)」，点工具栏齿轮关闭面板即可打字"
        } else {
          layoutHintLabel.text = "布局写入失败，请重试"
        }
      } else {
        let size = CleanIMELayoutApplier.sizes[indexPath.row]
        CleanIMESettings.keyboardSizeScale = size.scale
        NotificationCenter.default.post(name: .cleanIMEKeyboardResize, object: nil)
        layoutHintLabel.text = "键盘大小「\(size.name)」；也可拖键盘顶部边缘手动拉伸"
      }
      layoutTable.reloadData()
    case skinsTable:
      let skin = cleanIMESkins[indexPath.row]
      if CleanIMESkinApplier.apply(skinID: skin.id) {
        skinHintLabel.text = "已选择「\(skin.name)」，收起键盘重新唤起生效"
      } else {
        skinHintLabel.text = "皮肤写入失败，请重试"
      }
      skinsTable.reloadData()
    case soundsTable:
      if indexPath.row == 0 {
        CleanIMESettings.soundPack = nil
        CleanIMEAudioEngine.shared.reload()
        CleanIMEAudioEngine.shared.preview(packID: nil)
      } else {
        let pack = cleanIMESoundPacks[indexPath.row - 1]
        CleanIMESettings.soundPack = pack.id
        CleanIMEAudioEngine.shared.reload()
        CleanIMEAudioEngine.shared.preview(packID: pack.id)
      }
      soundsTable.reloadData()
    default:
      break
    }
  }

  func tableView(
    _ tableView: UITableView,
    trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
  ) -> UISwipeActionsConfiguration? {
    switch tableView {
    case clipboardTable:
      let item = store.clipboardItems[indexPath.row]
      let delete = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
        self?.store.deleteClipboard(id: item.id)
        self?.reload()
        done(true)
      }
      let saveAsPhrase = UIContextualAction(style: .normal, title: "存为短语") { [weak self] _, _, done in
        self?.store.addPhrase(text: item.text)
        self?.reload()
        done(true)
      }
      saveAsPhrase.backgroundColor = .systemBlue
      return UISwipeActionsConfiguration(actions: [delete, saveAsPhrase])
    case phrasesTable:
      let phrase = store.phrases[indexPath.row]
      let delete = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
        self?.store.deletePhrase(id: phrase.id)
        self?.reload()
        done(true)
      }
      let pin = UIContextualAction(
        style: .normal, title: phrase.pinned ? "取消置顶" : "置顶"
      ) { [weak self] _, _, done in
        self?.store.togglePinPhrase(id: phrase.id)
        self?.reload()
        done(true)
      }
      pin.backgroundColor = .systemOrange
      return UISwipeActionsConfiguration(actions: [delete, pin])
    default:
      return nil
    }
  }
}
