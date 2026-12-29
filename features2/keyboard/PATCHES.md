# 清风输入法第二版【键盘侧】上游补丁规格

> 用途：供合入脚本（customize.py 或等价脚本）按 old → new 精确替换。
> 所有 old 片段均已在克隆 `~/workspace/projects/clean-ime/Hamster/` 中核对原文存在且唯一（2026-12-29）。
> 每处 new 均含幂等标记注释「清风输入法第二版」：合入前先查标记，已存在则跳过该补丁。
> 路径均相对于 Hamster 仓库根目录。

## 前置（非补丁，文件放置）

1. `CleanIMEPanel.swift`（本目录）→ `Packages/HamsterKeyboardKit/Sources/View/CleanIME/CleanIMEPanel.swift`
   （新建 `CleanIME/` 子目录；与 `AudioFeedback`/`AudioFeedbackEngine` 同模块 `HamsterKeyboardKit`，无需改 `Package.swift`，其 target `path: "Sources"` 自动收录。）
2. 音效 WAV（`features/sounds/` 6 种 × 3，或 `features2/sounds_data.py` 解码）→
   `Packages/HamsterKeyboardKit/Sources/Resources/CleanIMESounds/<pack>_<1-3>.wav`
   （`Package.swift` 已有 `resources: [.process("Resources")]`，`Bundle.module` 可达；代码内另有平铺/直路径兜底。）
3. 皮肤预设已由 customize.py 注入 `Resources/SharedSupport/hamster.yaml` 的 `colorSchemas`
   （clean_light/clean_dark/clean_green/clean_pink/clean_mono），本规格不重复。
4. 依赖既有 customize.py 降级：`FileManager.shareURL` 无 App Group 时回退扩展沙盒，
   故 `FileManager.appGroupSharedSupportDirectoryURL/hamster.yaml` 即扩展沙盒内配置，可安全读写。

---

## A. 工具栏剪贴板按钮

文件：`Packages/HamsterKeyboardKit/Sources/View/KeyboardToolbarView.swift`

### A1. 新增按钮属性（紧跟 commonFunctionBar）

old:
```swift
  // TODO: 常用功能栏
  lazy var commonFunctionBar: UIView = {
    let view = UIView(frame: .zero)
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()
```

new:
```swift
  // TODO: 常用功能栏
  lazy var commonFunctionBar: UIView = {
    let view = UIView(frame: .zero)
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()

  // 清风输入法第二版：剪贴板/短语/皮肤/音效面板按钮
  lazy var cleanIMEPanelButton: UIButton = {
    let button = UIButton(type: .custom)
    button.translatesAutoresizingMaskIntoConstraints = false
    button.setImage(UIImage(systemName: "doc.on.clipboard"), for: .normal)
    button.setPreferredSymbolConfiguration(.init(font: .systemFont(ofSize: 18), scale: .default), forImageIn: .normal)
    button.tintColor = style.toolbarButtonFrontColor
    button.backgroundColor = style.toolbarButtonBackgroundColor
    button.addTarget(self, action: #selector(cleanIMEPanelTouchDownAction), for: .touchDown)
    button.addTarget(self, action: #selector(cleanIMEPanelTouchUpAction), for: .touchUpInside)
    button.addTarget(self, action: #selector(touchCancel), for: .touchCancel)
    button.addTarget(self, action: #selector(touchCancel), for: .touchUpOutside)
    return button
  }()
```

### A2. 加入视图层级（无条件显示，不受 displayAppIconButton 影响）

old:
```swift
  override func constructViewHierarchy() {
    addSubview(commonFunctionBar)
    if keyboardContext.displayAppIconButton {
      commonFunctionBar.addSubview(iconButton)
    }
```

new:
```swift
  override func constructViewHierarchy() {
    addSubview(commonFunctionBar)
    // 清风输入法第二版：面板按钮常驻常用功能栏
    commonFunctionBar.addSubview(cleanIMEPanelButton)
    if keyboardContext.displayAppIconButton {
      commonFunctionBar.addSubview(iconButton)
    }
```

### A3. 约束（leading 固定偏移，iconButton 不显示时不留空位）

old:
```swift
    NSLayoutConstraint.activate(constraints)
  }

  override func setupAppearance() {
```

new:
```swift
    // 清风输入法第二版：面板按钮约束（iconButton 显示时在其右侧 44pt 处，否则贴左）
    constraints.append(contentsOf: [
      cleanIMEPanelButton.leadingAnchor.constraint(
        equalTo: commonFunctionBar.leadingAnchor,
        constant: keyboardContext.displayAppIconButton ? 44 : 0),
      cleanIMEPanelButton.widthAnchor.constraint(equalToConstant: 44),
      cleanIMEPanelButton.topAnchor.constraint(equalTo: commonFunctionBar.topAnchor),
      cleanIMEPanelButton.bottomAnchor.constraint(equalTo: commonFunctionBar.bottomAnchor),
    ])

    NSLayoutConstraint.activate(constraints)
  }

  override func setupAppearance() {
```

### A4. setupAppearance 同步 tint

old:
```swift
  override func setupAppearance() {
    self.style = appearance.candidateBarStyle
    if keyboardContext.displayAppIconButton {
      iconButton.tintColor = style.toolbarButtonFrontColor
    }
```

new:
```swift
  override func setupAppearance() {
    self.style = appearance.candidateBarStyle
    // 清风输入法第二版：面板按钮跟随工具栏配色
    cleanIMEPanelButton.tintColor = style.toolbarButtonFrontColor
    cleanIMEPanelButton.backgroundColor = style.toolbarButtonBackgroundColor
    if keyboardContext.displayAppIconButton {
      iconButton.tintColor = style.toolbarButtonFrontColor
    }
```

### A5. 点击动作（post 通知）+ touchCancel 复位背景

old:
```swift
  @objc func touchCancel() {
    dismissKeyboardButton.backgroundColor = style.toolbarButtonBackgroundColor
    iconButton.backgroundColor = style.toolbarButtonBackgroundColor
  }
```

new:
```swift
  // 清风输入法第二版：面板按钮动作，通知 KeyboardRootView 切换面板显隐
  @objc func cleanIMEPanelTouchDownAction() {
    cleanIMEPanelButton.backgroundColor = style.toolbarButtonPressedBackgroundColor
  }

  @objc func cleanIMEPanelTouchUpAction() {
    cleanIMEPanelButton.backgroundColor = style.toolbarButtonBackgroundColor
    NotificationCenter.default.post(name: .cleanIMEPanelToggle, object: nil)
  }

  @objc func touchCancel() {
    dismissKeyboardButton.backgroundColor = style.toolbarButtonBackgroundColor
    iconButton.backgroundColor = style.toolbarButtonBackgroundColor
    // 清风输入法第二版
    cleanIMEPanelButton.backgroundColor = style.toolbarButtonBackgroundColor
  }
```

---

## B. 根视图持有面板

文件：`Packages/HamsterKeyboardKit/Sources/View/KeyboardRootView.swift`
（已核对：`import Combine` 已有；`rimeContext` 为 `private var`，同类内可访问；
`userInputKeyPublished` 为 `AnyPublisher<String, Never>`，`combine()` 已有多个 sink 存入 `subscriptions`。）

### B1. 新增面板属性（紧跟 toolbarView）

old:
```swift
  /// 工具栏
  private lazy var toolbarView: UIView = {
    let view = KeyboardToolbarView(appearance: appearance, actionHandler: actionHandler, keyboardContext: keyboardContext, rimeContext: rimeContext)
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()
```

new:
```swift
  /// 工具栏
  private lazy var toolbarView: UIView = {
    let view = KeyboardToolbarView(appearance: appearance, actionHandler: actionHandler, keyboardContext: keyboardContext, rimeContext: rimeContext)
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
  }()

  // 清风输入法第二版：剪贴板/短语/皮肤/音效面板（初始隐藏，覆盖键盘区）
  private lazy var cleanIMEPanelView: CleanIMEPanelView = {
    let view = CleanIMEPanelView()
    view.translatesAutoresizingMaskIntoConstraints = false
    view.isHidden = true
    view.onSelect = { [weak self] text in
      self?.cleanIMEPanelView.isHidden = true
      NotificationCenter.default.post(
        name: .cleanIMEInsertText, object: nil, userInfo: ["text": text])
    }
    return view
  }()
```

### B2. 加入视图层级（置顶）

old:
```swift
  override func constructViewHierarchy() {
    if keyboardContext.enableToolbar {
      addSubview(toolbarView)
      addSubview(primaryKeyboardView)
    } else {
      addSubview(primaryKeyboardView)
    }
  }
```

new:
```swift
  override func constructViewHierarchy() {
    if keyboardContext.enableToolbar {
      addSubview(toolbarView)
      addSubview(primaryKeyboardView)
    } else {
      addSubview(primaryKeyboardView)
    }
    // 清风输入法第二版：面板置于最上层（显示时还会 bringSubviewToFront 兜底）
    addSubview(cleanIMEPanelView)
  }
```

### B3. 面板约束（工具栏下方至根视图底部；无工具栏时贴顶）

old:
```swift
  /// 激活约束
  override func activateViewConstraints() {
    if keyboardContext.enableToolbar {
```

new:
```swift
  /// 激活约束
  override func activateViewConstraints() {
    // 清风输入法第二版：面板约束（覆盖键盘区，保留工具栏可见以便再次点按关闭）
    NSLayoutConstraint.activate([
      cleanIMEPanelView.topAnchor.constraint(
        equalTo: keyboardContext.enableToolbar ? toolbarView.bottomAnchor : topAnchor),
      cleanIMEPanelView.bottomAnchor.constraint(equalTo: bottomAnchor),
      cleanIMEPanelView.leadingAnchor.constraint(equalTo: leadingAnchor),
      cleanIMEPanelView.trailingAnchor.constraint(equalTo: trailingAnchor),
    ])

    if keyboardContext.enableToolbar {
```

> 注：候选栏展开时工具栏高度撑满根视图，面板高度被压为 0；
> 此时用户正在组字，B4 的自动隐藏已生效，不冲突。

### B4. combine() 追加订阅：切换显隐 + 组字时自动隐藏

old:
```swift
  func combine() {
    // 在开启工具栏的状态下，根据候选状态调节候选栏区域大小
```

new:
```swift
  func combine() {
    // 清风输入法第二版：工具栏按钮切换面板显隐，显示时刷新
    NotificationCenter.default.publisher(for: .cleanIMEPanelToggle)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        guard let self = self else { return }
        cleanIMEPanelView.isHidden.toggle()
        if !cleanIMEPanelView.isHidden {
          bringSubviewToFront(cleanIMEPanelView)
          cleanIMEPanelView.reload()
        }
      }
      .store(in: &subscriptions)

    // 清风输入法第二版：开始组字（userInputKey 非空）时自动隐藏面板
    rimeContext.userInputKeyPublished
      .receive(on: DispatchQueue.main)
      .sink { [weak self] inputKey in
        guard let self = self, !inputKey.isEmpty else { return }
        cleanIMEPanelView.isHidden = true
      }
      .store(in: &subscriptions)

    // 在开启工具栏的状态下，根据候选状态调节候选栏区域大小
```

---

## C. 控制器生命周期接线

文件：`Packages/HamsterKeyboardKit/Sources/Controller/KeyboardInputViewController.swift`
（已核对：`hasFullAccess` 为 `UIInputViewController` 系统属性，`KeyboardContext.sync(with:)`
中以 `controller.hasFullAccess` 读取；`rimeContext` 为 `public lazy var`，
`reset()` 在 `public extension RimeContext` 中、标 `@MainActor`，现有代码多处在主线程直接调用；
`cancellables` 已存在；当前无 `viewWillDisappear` 重写，需新增。）

### C1. viewWillAppear：装音效引擎 + 启动采集 + 注册上屏监听

old:
```swift
  override open func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    setupRIME()
    viewWillSetupKeyboard()
    viewWillSyncWithContext()
```

new:
```swift
  override open func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    setupRIME()
    viewWillSetupKeyboard()
    viewWillSyncWithContext()

    // 清风输入法第二版：按键音效引擎 + 剪贴板采集 + 面板上屏监听
    CleanIMEAudioEngine.install()
    ClipboardCapture.shared.start(hasFullAccess: hasFullAccess)
    cleanIMESetupInsertObserverIfNeeded()
```

### C2. 新增 viewWillDisappear（停采集）+ 上屏监听方法

old:
```swift
  override open func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
//    viewWillHandleDictationResult()
  }
```

new:
```swift
  override open func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
//    viewWillHandleDictationResult()
  }

  // 清风输入法第二版：键盘收起时停止剪贴板监听
  override open func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    ClipboardCapture.shared.stop()
  }

  // 清风输入法第二版：面板点选上屏（只注册一次，viewWillAppear 会多次调用）
  private func cleanIMESetupInsertObserverIfNeeded() {
    guard !cleanIMEInsertObserverInstalled else { return }
    cleanIMEInsertObserverInstalled = true
    NotificationCenter.default.publisher(for: .cleanIMEInsertText)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] notification in
        guard let self = self,
              let text = notification.userInfo?["text"] as? String,
              !text.isEmpty else { return }
        // 先清组字与内嵌标记，再上屏，避免拼音残留
        rimeContext.reset()
        textDocumentProxy.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
        textDocumentProxy.insertText(text)
      }
      .store(in: &cancellables)
  }
```

### C3. 监听注册标记属性

old:
```swift
  var cancellables = Set<AnyCancellable>()
```

new:
```swift
  var cancellables = Set<AnyCancellable>()

  // 清风输入法第二版：面板上屏监听是否已注册
  private var cleanIMEInsertObserverInstalled = false
```

---

## 合入顺序与幂等

1. 先放文件（前置 1、2），再按 A → B → C 顺序替换；每处替换前检查目标文件是否已含
   对应标记注释「清风输入法第二版」+ 该补丁的特征符号（如 `cleanIMEPanelButton`、
   `cleanIMEPanelView`、`cleanIMESetupInsertObserverIfNeeded`），已含则跳过。
2. 任一 old 未命中即报错停下（上游变更），不要静默跳过——与 customize.py 现有
   「未找到原文，跳过」策略不同：本组补丁是功能必需，静默跳过会造成功能缺失却无提示。
3. 已知既有行为（非本补丁引入）：`viewWillSetupKeyboard()` 每次 `viewWillAppear`
   都新建 `KeyboardRootView` 并叠加到 `view` 上，旧根视图及其 Combine 订阅仍存活；
   面板切换通知会同时翻转旧根视图的面板（在下层，不可见），上屏通知由控制器单点处理，
   不会重复上屏。若后续修复根视图复用，本规格无需改动。
