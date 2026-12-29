# 清风输入法第二版【主 App 同步侧】设置页路由补丁规格

适用基线：本地克隆 `Hamster/`（只读核对，未修改）。每处补丁给出文件路径、
old 原文片段（已在克隆中验证唯一出现 1 次）、new 片段。
幂等规则：应用前先在目标文件中搜索幂等标记「清风输入法第二版」，
该处已存在标记则跳过该补丁，不要重复插入。

前置：先把同目录 `CleanIMESync.swift`、`CleanIMESyncViewController.swift`
合入 `Packages/HamsteriOS/Sources/CleanIME/`（SPM target path 为 Sources，
子目录自动纳入，无需改 Package.swift；ZIPFoundation/HamsterKit 均已是
HamsteriOS 依赖，已核对 Package.swift）。

与 INTEGRATION.md §3 的差异（以克隆实际为准）：
- INTEGRATION.md 只提到容器工厂；实际上 `MainViewController.swift` 顶部还有
  `SubViewControllerFactory` 协议，新增工厂方法必须同时改协议声明（补丁 2a），
  否则容器实现与协议对不上、编译失败。
- 主页是 UISplitViewController 双栏路由（`presentViewController` 内部处理
  collapsed push / secondary 替换），不是模态 present；新页面仿 backup 即可，
  无需自己处理导航。
- 本补丁只加 `sync` 一个 case/入口；INTEGRATION.md 中的 `clipboard`
  属剪贴板侧任务，不在此处。

---

## 补丁 1：SettingsSubView 加 case sync

文件：`Packages/HamsteriOS/Sources/Model/SettingsSubView.swift`

old：
```swift
  /// 备份页面
  case backup
```

new：
```swift
  /// 备份页面
  case backup

  /// 清风输入法第二版：同步（WebDAV）页面
  case sync
```

## 补丁 2：MainViewController 路由（四小处，同一文件）

文件：`Packages/HamsteriOS/Sources/UILayer/Main/MainViewController.swift`

### 2a 工厂协议声明

old：
```swift
  func makeBackupViewController() -> BackupViewController
```

new：
```swift
  func makeBackupViewController() -> BackupViewController
  // 清风输入法第二版：同步（WebDAV）页面工厂
  func makeSyncSettingsViewController() -> CleanIMESyncViewController
```

### 2b lazy 页面实例

old：
```swift
  private lazy var backupViewController: BackupViewController
    = subViewControllerFactory.makeBackupViewController()
```

new：
```swift
  private lazy var backupViewController: BackupViewController
    = subViewControllerFactory.makeBackupViewController()

  // 清风输入法第二版：同步（WebDAV）页面
  private lazy var syncSettingsViewController: CleanIMESyncViewController
    = subViewControllerFactory.makeSyncSettingsViewController()
```

### 2c navigationResponse 加 case

old：
```swift
    case .backup:
      presentBackupViewController()
```

new：
```swift
    case .backup:
      presentBackupViewController()
    case .sync: // 清风输入法第二版
      presentSyncSettingsViewController()
```

### 2d present 方法

old：
```swift
  func presentBackupViewController() {
    presentViewController(backupViewController)
  }
```

new：
```swift
  func presentBackupViewController() {
    presentViewController(backupViewController)
  }

  // 清风输入法第二版：同步（WebDAV）页面
  func presentSyncSettingsViewController() {
    presentViewController(syncSettingsViewController)
  }
```

## 补丁 3：容器工厂 makeSyncSettingsViewController

文件：`Packages/HamsteriOS/Sources/HamsterAppDependencyContainer.swift`
（`extension HamsterAppDependencyContainer: SubViewControllerFactory` 内）

old：
```swift
  func makeBackupViewController() -> BackupViewController {
    let backupViewController = BackupViewController(backupViewModel: backupViewModel)
    return backupViewController
  }
```

new：
```swift
  func makeBackupViewController() -> BackupViewController {
    let backupViewController = BackupViewController(backupViewModel: backupViewModel)
    return backupViewController
  }

  // 清风输入法第二版：同步（WebDAV）页面，无依赖注入（自带 Keychain/文件逻辑）
  func makeSyncSettingsViewController() -> CleanIMESyncViewController {
    CleanIMESyncViewController()
  }
```

## 补丁 4：设置列表加入口行「同步（WebDAV）」

文件：`Packages/HamsteriOS/Sources/ViewModel/Settings/SettingsViewModel.swift`
（`sections` 的「同步与备份」组内，紧跟「软件备份」行之后）

old：
```swift
        .init(
          icon: UIImage(systemName: "externaldrive.badge.timemachine")!,
          text: "软件备份",
          accessoryType: .disclosureIndicator,
          navigationAction: { [unowned self] in
            self.mainViewModel.subViewSubject.send(.backup)
          }
        ),
```

new：
```swift
        .init(
          icon: UIImage(systemName: "externaldrive.badge.timemachine")!,
          text: "软件备份",
          accessoryType: .disclosureIndicator,
          navigationAction: { [unowned self] in
            self.mainViewModel.subViewSubject.send(.backup)
          }
        ),
        // 清风输入法第二版：同步（WebDAV）入口
        .init(
          icon: UIImage(systemName: "arrow.triangle.2.circlepath")!,
          text: "同步（WebDAV）",
          accessoryType: .disclosureIndicator,
          navigationLinkLabel: { CleanIMESyncSettingsStore.isEnabled ? "启用" : "禁用" },
          navigationAction: { [unowned self] in
            self.mainViewModel.subViewSubject.send(.sync)
          }
        ),
```

注：`navigationLinkLabel` 闭包签名与同文件 iCloud/配色行一致
（无参返回 String）；`CleanIMESyncSettingsStore` 与本文件同属 HamsteriOS
模块，无需 import。

---

## 合入后自检清单（真机/CI）

1. 编译：HamsteriOS target 无新增依赖；若报 `CleanIMESyncViewController`
   未找到，检查两文件是否确实落在 `Sources/CleanIME/` 下。
2. 设置页「同步与备份」组出现「同步（WebDAV）」行，右侧显示禁用/启用；
   点入页面，开关默认关。
3. 开关关时点测试连接/立即备份/恢复：弹窗提示先开开关，不发请求。
4. 填坚果云地址+账号+第三方应用密码：测试连接成功；密码填错报 401 可读错误；
   远端无包时恢复报「远端尚无同步数据」。
5. 立即备份后坚果云 `CleanIME/backup-latest.zip` 与一份时间戳历史包存在；
   解包核对只有 manifest/phrases/settings/userdb，无剪贴板历史、无凭据。
6. 恢复：先弹 manifest 确认框（设备名+时间），确认后覆盖，
   完成弹窗含「重新唤起键盘」与无 App Group 不互通说明。
7. 导出到文件能存入「文件」App；从文件导入同一包能走完确认+恢复。
8. 杀进程重进同步页：账号/密码仍在（Keychain），开关与上次同步时间保留。
