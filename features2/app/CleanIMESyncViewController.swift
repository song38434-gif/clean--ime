//
//  CleanIMESyncViewController.swift
//  清风输入法第二版：主 App「同步（WebDAV）」设置页
//
//  合入落点：Packages/HamsteriOS/Sources/CleanIME/CleanIMESyncViewController.swift
//  与 CleanIMESync.swift 同目录、同模块（HamsteriOS），无参 init，
//  由 HamsterAppDependencyContainer.makeSyncSettingsViewController() 工厂创建
//  （路由补丁见 PATCHES.md）。
//
//  页面内容：同步开关（默认关）/ 地址·账号·应用密码（存 Keychain）/
//  测试连接 / 立即备份 / 从 WebDAV 恢复（inspect 后弹窗确认覆盖）/
//  导出到文件 / 从文件导入（UIDocumentPicker）/ 上次同步时间 / 说明文案。
//  全部 UI 更新在主线程；打包/解包/网络在后台 Task；错误统一 UIAlertController。
//
//  文案如实说明企业签无 App Group 的限制：同步的是主 App 沙盒数据，
//  键盘扩展沙盒与主 App 不互通，恢复后需重新唤起键盘，且无 App Group 时
//  键盘读不到主 App 沙盒里恢复的数据。不夸大、不假装已互通。
//

import UIKit
import UniformTypeIdentifiers

public final class CleanIMESyncViewController: UITableViewController {

  // MARK: 区块与行

  private enum Section: Int, CaseIterable {
    case enable        // 同步开关
    case account       // 地址/账号/应用密码
    case webdavActions // 测试连接/立即备份/从 WebDAV 恢复
    case fileActions   // 导出到文件/从文件导入
    case status        // 上次同步时间 + 说明
  }

  private enum AccountRow: Int, CaseIterable {
    case baseURL, username, password
  }

  private enum WebDAVActionRow: Int, CaseIterable {
    case testConnection, backup, restore
  }

  private enum FileActionRow: Int, CaseIterable {
    case exportFile, importFile
  }

  // MARK: 状态

  private var credentials: CleanIMEWebDAVCredentials =
    CleanIMEKeychainStore.load() ?? CleanIMEWebDAVCredentials()
  private var isBusy = false {
    didSet { updateBusyUI() }
  }
  /// 忙碌代次：恢复/导出流程中途会先解除忙碌再弹窗，用户确认后启动的
  /// 新一轮 runBusy 不应被上一轮的收尾误解除，靠代次区分。
  private var busyGeneration = 0
  /// 当前文档选择器用途。导出与导入共用 delegate 回调，
  /// 必须靠此标志区分，否则导出选定的目标文件会被误当导入包自恢复。
  private enum PickerPurpose { case exportFile, importFile }
  private var pickerPurpose: PickerPurpose?
  private lazy var activityIndicator: UIActivityIndicatorView = {
    let indicator = UIActivityIndicatorView(style: .medium)
    indicator.hidesWhenStopped = true
    return indicator
  }()

  // MARK: 生命周期

  public init() {
    super.init(style: .insetGrouped)
    title = "同步（WebDAV）"
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public override func viewDidLoad() {
    super.viewDidLoad()
    tableView.register(CleanIMESyncTextFieldCell.self, forCellReuseIdentifier: CleanIMESyncTextFieldCell.reuseID)
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "CleanIMESyncCell")
    tableView.keyboardDismissMode = .onDrag
    navigationItem.rightBarButtonItem = UIBarButtonItem(customView: activityIndicator)
  }

  public override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    tableView.reloadData() // 刷新上次同步时间/开关状态
  }

  // MARK: UITableViewDataSource

  public override func numberOfSections(in tableView: UITableView) -> Int {
    Section.allCases.count
  }

  public override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    switch Section(rawValue: section) {
    case .enable: return 1
    case .account: return AccountRow.allCases.count
    case .webdavActions: return WebDAVActionRow.allCases.count
    case .fileActions: return FileActionRow.allCases.count
    case .status: return 1
    case nil: return 0
    }
  }

  public override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    switch Section(rawValue: section) {
    case .enable: return "WebDAV 同步"
    case .account: return "WebDAV 账号"
    case .webdavActions: return "云端同步"
    case .fileActions: return "本地文件（兜底）"
    case .status: return "状态"
    case nil: return nil
    }
  }

  public override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
    switch Section(rawValue: section) {
    case .enable:
      return "默认关闭。关闭时不会发起任何同步网络请求；本地导出/导入不受开关影响。"
    case .account:
      return "坚果云请填写第三方应用密码，不是登录密码：在坚果云网页版「账户信息 → 安全选项 → 第三方应用管理」里添加应用后生成。账号与应用密码只保存在本机钥匙串，不会进入同步包。"
    case .webdavActions:
      return "备份内容：常用短语、键盘设置（hamster.yaml 与功能开关）、用户词库。剪贴板历史永不同步。备份/恢复前请先收起键盘，避免词库正在写入。"
    case .fileActions:
      return "与 WebDAV 使用同一种同步包格式，可存到「文件」App 或发给另一台设备手动导入。"
    case .status:
      return """
      说明：当前签名方式没有 App Group，主 App 与键盘扩展的数据互不相通。本页同步的是主 App 沙盒里的数据（短语、设置、词库）；恢复完成后请重新唤起键盘——但在没有 App Group 的情况下，键盘读不到主 App 沙盒中恢复的数据，键盘侧已学到的词频也不会被同步带走。若日后换用带 App Group 的签名，同一同步包可直接恢复并互通。
      """
    case nil:
      return nil
    }
  }

  public override func tableView(
    _ tableView: UITableView, cellForRowAt indexPath: IndexPath
  ) -> UITableViewCell {
    switch Section(rawValue: indexPath.section) {
    case .enable:
      let cell = tableView.dequeueReusableCell(withIdentifier: "CleanIMESyncCell", for: indexPath)
      var content = cell.defaultContentConfiguration()
      content.text = "启用 WebDAV 同步"
      cell.contentConfiguration = content
      cell.selectionStyle = .none
      let toggle = UISwitch()
      toggle.isOn = CleanIMESyncSettingsStore.isEnabled
      toggle.addTarget(self, action: #selector(syncToggleChanged(_:)), for: .valueChanged)
      cell.accessoryView = toggle
      return cell

    case .account:
      let cell = tableView.dequeueReusableCell(
        withIdentifier: CleanIMESyncTextFieldCell.reuseID, for: indexPath
      ) as! CleanIMESyncTextFieldCell
      cell.selectionStyle = .none
      cell.textField.delegate = self
      cell.textField.tag = indexPath.row
      switch AccountRow(rawValue: indexPath.row) {
      case .baseURL:
        cell.configure(
          title: "地址", text: credentials.baseURLString,
          placeholder: CleanIMEWebDAVCredentials.defaultBaseURLString,
          isSecure: false, keyboardType: .URL)
      case .username:
        cell.configure(
          title: "账号", text: credentials.username,
          placeholder: "坚果云账号（邮箱）", isSecure: false, keyboardType: .emailAddress)
      case .password:
        cell.configure(
          title: "应用密码", text: credentials.password,
          placeholder: "第三方应用密码", isSecure: true, keyboardType: .default)
      case nil:
        break
      }
      return cell

    case .webdavActions:
      let cell = tableView.dequeueReusableCell(withIdentifier: "CleanIMESyncCell", for: indexPath)
      var content = cell.defaultContentConfiguration()
      switch WebDAVActionRow(rawValue: indexPath.row) {
      case .testConnection: content.text = "测试连接"
      case .backup: content.text = "立即备份"
      case .restore: content.text = "从 WebDAV 恢复"
      case nil: break
      }
      cell.contentConfiguration = content
      cell.accessoryView = nil
      cell.selectionStyle = isBusy ? .none : .default
      content.textProperties.color = isBusy ? .secondaryLabel : .label
      cell.contentConfiguration = content
      return cell

    case .fileActions:
      let cell = tableView.dequeueReusableCell(withIdentifier: "CleanIMESyncCell", for: indexPath)
      var content = cell.defaultContentConfiguration()
      switch FileActionRow(rawValue: indexPath.row) {
      case .exportFile: content.text = "导出到文件"
      case .importFile: content.text = "从文件导入"
      case nil: break
      }
      cell.contentConfiguration = content
      cell.accessoryView = nil
      cell.selectionStyle = isBusy ? .none : .default
      content.textProperties.color = isBusy ? .secondaryLabel : .label
      cell.contentConfiguration = content
      return cell

    case .status:
      let cell = tableView.dequeueReusableCell(withIdentifier: "CleanIMESyncCell", for: indexPath)
      var content = cell.defaultContentConfiguration()
      content.text = "上次同步"
      if let date = CleanIMESyncSettingsStore.lastSyncDate {
        content.secondaryText = Self.dateFormatter.string(from: date)
      } else {
        content.secondaryText = "从未同步"
      }
      cell.contentConfiguration = content
      cell.accessoryView = nil
      cell.selectionStyle = .none
      return cell

    case nil:
      return UITableViewCell()
    }
  }

  public override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard !isBusy else { return }
    view.endEditing(true)
    switch Section(rawValue: indexPath.section) {
    case .webdavActions:
      switch WebDAVActionRow(rawValue: indexPath.row) {
      case .testConnection: testConnection()
      case .backup: backupToWebDAV()
      case .restore: restoreFromWebDAV()
      case nil: break
      }
    case .fileActions:
      switch FileActionRow(rawValue: indexPath.row) {
      case .exportFile: exportToFile()
      case .importFile: importFromFile()
      case nil: break
      }
    default:
      break
    }
  }

  // MARK: 开关与凭据

  @objc private func syncToggleChanged(_ sender: UISwitch) {
    CleanIMESyncSettingsStore.isEnabled = sender.isOn
  }

  /// 从表单收集并保存凭据到 Keychain。返回是否可用于联网操作。
  @discardableResult
  private func saveCredentialsFromForm() -> Bool {
    // 表单值已通过 textFieldDidEndEditing 同步进 credentials；
    // 这里兜底再读一遍可见 cell，避免未结束编辑就点了操作行。
    for row in AccountRow.allCases {
      let indexPath = IndexPath(row: row.rawValue, section: Section.account.rawValue)
      if let cell = tableView.cellForRow(at: indexPath) as? CleanIMESyncTextFieldCell {
        applyFieldText(cell.textField.text ?? "", for: row)
      }
    }
    credentials.baseURLString = credentials.baseURLString
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if credentials.baseURLString.isEmpty {
      credentials.baseURLString = CleanIMEWebDAVCredentials.defaultBaseURLString
    }
    credentials.username = credentials.username
      .trimmingCharacters(in: .whitespacesAndNewlines)
    do {
      try CleanIMEKeychainStore.save(credentials)
      return true
    } catch {
      showAlert(title: "保存失败", message: error.localizedDescription)
      return false
    }
  }

  private func applyFieldText(_ text: String, for row: AccountRow) {
    switch row {
    case .baseURL: credentials.baseURLString = text
    case .username: credentials.username = text
    case .password: credentials.password = text
    }
  }

  /// WebDAV 操作前置检查：开关已开 + 凭据完整。否则弹窗引导并返回 nil。
  private func readyWebDAVClient() -> CleanIMEWebDAVClient? {
    guard CleanIMESyncSettingsStore.isEnabled else {
      showAlert(title: "同步未开启", message: "请先打开上方「启用 WebDAV 同步」开关。")
      return nil
    }
    guard saveCredentialsFromForm() else { return nil }
    guard credentials.isComplete else {
      showAlert(
        title: "账号不完整",
        message: "请填写 https:// 开头的 WebDAV 地址、账号与应用密码（坚果云需用第三方应用密码）。")
      return nil
    }
    return CleanIMEWebDAVClient(credentials: credentials)
  }

  // MARK: WebDAV 操作

  private func testConnection() {
    guard let client = readyWebDAVClient() else { return }
    runBusy {
      try await client.testConnection()
      await self.showAlertOnMain(title: "连接成功", message: "WebDAV 地址与账号可用。")
    }
  }

  private func backupToWebDAV() {
    guard let client = readyWebDAVClient() else { return }
    runBusy {
      let data = try await Task.detached(priority: .userInitiated) {
        try CleanIMESyncPackage.makePackageData()
      }.value
      try await client.uploadBackup(data: data)
      await MainActor.run {
        CleanIMESyncSettingsStore.lastSyncDate = Date()
        self.tableView.reloadData()
      }
      await self.showAlertOnMain(title: "备份完成", message: "短语、设置与用户词库已上传到 WebDAV。")
    }
  }

  private func restoreFromWebDAV() {
    guard let client = readyWebDAVClient() else { return }
    runBusy {
      let data = try await client.downloadLatestBackup()
      let manifest = try await Task.detached(priority: .userInitiated) {
        try CleanIMESyncPackage.inspect(packageData: data)
      }.value
      await MainActor.run {
        self.isBusy = false
        self.confirmRestore(manifest: manifest) { [weak self] in
          self?.applyPackage(data: data, source: "WebDAV")
        }
      }
    }
  }

  // MARK: 本地文件导出/导入

  private func exportToFile() {
    saveCredentialsFromForm() // 顺手保存表单，避免导出后返回发现账号没存
    runBusy {
      let data = try await Task.detached(priority: .userInitiated) {
        try CleanIMESyncPackage.makePackageData()
      }.value
      let fileName = "CleanIME-backup-\(Self.fileNameFormatter.string(from: Date())).zip"
      let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
      try data.write(to: fileURL, options: .atomic)
      await MainActor.run {
        self.isBusy = false
        self.pickerPurpose = .exportFile
        let picker = UIDocumentPickerViewController(forExporting: [fileURL], asCopy: true)
        picker.delegate = self
        self.present(picker, animated: true)
      }
    }
  }

  private func importFromFile() {
    pickerPurpose = .importFile
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.zip], asCopy: true)
    picker.delegate = self
    picker.allowsMultipleSelection = false
    present(picker, animated: true)
  }

  // MARK: 恢复确认与应用

  private func confirmRestore(manifest: CleanIMESyncManifest, onConfirm: @escaping () -> Void) {
    let dateText = Self.dateFormatter.string(from: manifest.createdAt)
    let deviceText = manifest.deviceName.isEmpty ? "未知设备" : manifest.deviceName
    let alert = UIAlertController(
      title: "确认覆盖恢复？",
      message: """
      同步包来自「\(deviceText)」，生成于 \(dateText)。
      恢复将整体覆盖本机主 App 沙盒内的常用短语、键盘设置与用户词库，剪贴板历史不受影响。此操作不可撤销。
      """,
      preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
    alert.addAction(UIAlertAction(title: "覆盖恢复", style: .destructive) { _ in
      onConfirm()
    })
    present(alert, animated: true)
  }

  private func applyPackage(data: Data, source: String) {
    runBusy {
      try await Task.detached(priority: .userInitiated) {
        try CleanIMESyncPackage.apply(packageData: data)
      }.value
      await MainActor.run {
        CleanIMESyncSettingsStore.lastSyncDate = Date()
        self.tableView.reloadData()
      }
      await self.showAlertOnMain(
        title: "恢复完成",
        message: "已从\(source)恢复短语、设置与用户词库到主 App。请重新唤起键盘。注意：当前签名没有 App Group，键盘与主 App 数据不互通，键盘可能读不到本次恢复的数据。")
    }
  }

  // MARK: 通用忙碌/弹窗

  /// 统一忙碌态 + 错误弹窗。work 在后台执行，UI 更新经 MainActor。
  /// 注意：restore/export 流程会在中途自行置 isBusy=false 再弹窗/选文件，
  /// 此时 runBusy 的收尾重复置 false 无副作用。
  private func runBusy(_ work: @escaping () async throws -> Void) {
    guard !isBusy else { return }
    isBusy = true
    busyGeneration += 1
    let generation = busyGeneration
    Task {
      do {
        try await work()
      } catch {
        await showAlertOnMain(title: "操作失败", message: error.localizedDescription)
      }
      await MainActor.run {
        if self.busyGeneration == generation { self.isBusy = false }
      }
    }
  }

  private func updateBusyUI() {
    if isBusy {
      activityIndicator.startAnimating()
    } else {
      activityIndicator.stopAnimating()
    }
    tableView.reloadData()
  }

  private func showAlert(title: String, message: String) {
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "好", style: .default))
    present(alert, animated: true)
  }

  private func showAlertOnMain(title: String, message: String) async {
    await MainActor.run { self.showAlert(title: title, message: message) }
  }

  private static let dateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    return formatter
  }()

  private static let fileNameFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    formatter.locale = Locale(identifier: "en_US_POSIX")
    return formatter
  }()
}

// MARK: - UITextFieldDelegate

extension CleanIMESyncViewController: UITextFieldDelegate {
  public func textFieldDidEndEditing(_ textField: UITextField) {
    guard let row = AccountRow(rawValue: textField.tag) else { return }
    applyFieldText(textField.text ?? "", for: row)
    // 编辑结束即存 Keychain，避免用户填完直接退出页面丢失。
    // 保存失败不在此处弹窗打扰，下一次操作前 saveCredentialsFromForm 会再报。
    try? CleanIMEKeychainStore.save(credentials)
  }

  public func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    textField.resignFirstResponder()
    return true
  }
}

// MARK: - UIDocumentPickerDelegate

extension CleanIMESyncViewController: UIDocumentPickerDelegate {
  public func documentPicker(
    _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
  ) {
    // 导出选择器也会走这里（用户选定了导出位置），无需处理；
    // 只有导入（打开内容）才有待恢复的 zip。用 presenting 模式区分：
    // 导出 picker 的 urls 指向用户选定的目标文件，内容即我们刚写的包，
    // 若误当导入会自恢复一次——靠下方「文件是否在临时目录外且可读」无法
    // 可靠区分，故用标志位记录当前 picker 用途。
    let purpose = pickerPurpose
    pickerPurpose = nil
    guard purpose == .importFile, let url = urls.first else { return }
    runBusy {
      let data = try Data(contentsOf: url)
      let manifest = try await Task.detached(priority: .userInitiated) {
        try CleanIMESyncPackage.inspect(packageData: data)
      }.value
      await MainActor.run {
        self.isBusy = false
        self.confirmRestore(manifest: manifest) { [weak self] in
          self?.applyPackage(data: data, source: "文件")
        }
      }
    }
  }

  public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    pickerPurpose = nil
  }
}

// MARK: - 表单 cell

private final class CleanIMESyncTextFieldCell: UITableViewCell {
  static let reuseID = "CleanIMESyncTextFieldCell"

  let titleLabel = UILabel()
  let textField = UITextField()

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    titleLabel.font = .preferredFont(forTextStyle: .body)
    titleLabel.setContentHuggingPriority(.required, for: .horizontal)
    textField.font = .preferredFont(forTextStyle: .body)
    textField.textAlignment = .right
    textField.autocorrectionType = .no
    textField.autocapitalizationType = .none
    textField.returnKeyType = .done
    textField.clearButtonMode = .whileEditing

    let stack = UIStackView(arrangedSubviews: [titleLabel, textField])
    stack.axis = .horizontal
    stack.spacing = 12
    stack.alignment = .center
    stack.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      stack.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor),
      stack.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor),
      titleLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 72),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func configure(
    title: String, text: String, placeholder: String,
    isSecure: Bool, keyboardType: UIKeyboardType
  ) {
    titleLabel.text = title
    // 正在编辑时不要覆盖用户输入（reloadData 可能在忙碌态切换时触发）。
    if !textField.isFirstResponder {
      textField.text = text
    }
    textField.placeholder = placeholder
    textField.isSecureTextEntry = isSecure
    textField.keyboardType = keyboardType
    textField.textContentType = isSecure ? .password : nil
  }
}
