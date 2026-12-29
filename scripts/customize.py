#!/usr/bin/env python3
"""把上游 Hamster（仓输入法）克隆定制为「清风输入法」。

用法（在 CI 中对上游克隆目录运行）：
    python3 scripts/customize.py [上游克隆目录]   # 默认当前目录

定制内容（幂等：重复运行结果不变）：
  1. entitlements：移除 iCloud / CloudKit / ubiquity / 推送（aps-environment），
     只保留 App Group（主 App 与键盘扩展必须一致，否则共享词库/设置失效）。
  2. 主 App Info.plist：移除 NSUbiquitousContainers 与 UIRequiresPersistentWiFi。
  3. 显示名改为「清风输入法」：各语言 InfoPlist.strings（主 App + 键盘扩展）
     以及 project.pbxproj 里的 INFOPLIST_KEY_CFBundleDisplayName。
  4. hamster.yaml：默认 26 键（keyboard.useKeyboardType: chinese，
     设置里仍可切换九宫格）、general.enableAppleCloud: false。
  5. 构建可复现性：把 InputSchemaBuild.sh 里 wanxiang-mini 的 latest 下载
     锁定到 0.2.0，并把 rime-base-shared-support 锁定到固定 commit。

不改 bundle id：自签工具（全能签/爱思等）签名时会处理包名与 App Group，
这里保持上游的 dev.fuxiao.app.Hamster / .HamsterKeyboard 前缀关系不变。

仅用 Python 标准库，无第三方依赖。
"""

from __future__ import annotations

import plistlib
import re
import sys
from pathlib import Path

APP_DISPLAY_NAME = "清风输入法"
DEFAULT_APP_GROUP = "group.dev.fuxiao.app.Hamster"
APP_GROUP_KEY = "com.apple.security.application-groups"

# wanxiang-mini 最新 release（2026-12-28 核查：0.2.0，资产 wanxiang-mini.zip）
WANXIANG_MINI_VERSION = "0.2.0"
# rime-base-shared-support HEAD（2026-12-28 核查）
SHARED_SUPPORT_COMMIT = "e1d048b9b27c47318011c55421baea4e155afabca04ca3dcfe7d2d1eebe9da0e"

ENTITLEMENT_FILES = [
    "Hamster/Hamster.entitlements",
    "Hamster/HamsterDebug.entitlements",
    "HamsterKeyboard/HamsterKeyboard.entitlements",
]

changes: list[str] = []


def note(msg: str) -> None:
    changes.append(msg)
    print(f"  - {msg}")


def load_plist(path: Path) -> dict:
    with path.open("rb") as f:
        data = plistlib.load(f)
    if not isinstance(data, dict):
        raise ValueError(f"{path} 不是 dict 型 plist")
    return data


def save_plist(path: Path, data: dict) -> None:
    with path.open("wb") as f:
        plistlib.dump(data, f, fmt=plistlib.FMT_XML, sort_keys=True)


def customize_entitlements(root: Path) -> None:
    """只保留 App Group；主 App 与扩展的组名取并集后写回，保证一致。"""
    groups: list[str] = []
    parsed: dict[Path, dict] = {}
    for rel in ENTITLEMENT_FILES:
        path = root / rel
        if not path.exists():
            print(f"  ! 跳过不存在的 {rel}")
            continue
        data = load_plist(path)
        parsed[path] = data
        for g in data.get(APP_GROUP_KEY, []) or []:
            if g not in groups:
                groups.append(g)
    if not groups:
        groups = [DEFAULT_APP_GROUP]
        print(f"  ! 未找到 App Group，写入默认值 {DEFAULT_APP_GROUP}")

    for path, data in parsed.items():
        new = {APP_GROUP_KEY: groups}
        if data != new:
            removed = sorted(set(data) - {APP_GROUP_KEY})
            save_plist(path, new)
            note(f"{path.relative_to(root)}: 移除 {removed or '[]'}，只留 App Group {groups}")
        else:
            print(f"  = {path.relative_to(root)}: 已是仅 App Group，无需修改")


def customize_info_plist(root: Path) -> None:
    path = root / "Hamster" / "Info.plist"
    data = load_plist(path)
    removed = [k for k in ("NSUbiquitousContainers", "UIRequiresPersistentWiFi") if k in data]
    for k in removed:
        del data[k]
    if removed:
        save_plist(path, data)
        note(f"Hamster/Info.plist: 移除 {removed}")
    else:
        print("  = Hamster/Info.plist: 无 iCloud/WiFi 键，无需修改")


def customize_display_name(root: Path) -> None:
    # 各语言 InfoPlist.strings（主 App 在 Resources/，键盘扩展在 HamsterKeyboard/）
    pattern = re.compile(r'("CFBundleDisplayName"\s*=\s*")[^"]*(";)')
    for base in ("Resources", "HamsterKeyboard"):
        for strings in sorted((root / base).glob("*.lproj/InfoPlist.strings")):
            text = strings.read_text(encoding="utf-8")
            if pattern.search(text):
                new = pattern.sub(rf"\g<1>{APP_DISPLAY_NAME}\g<2>", text)
            else:
                new = text.rstrip("\n") + f'\n"CFBundleDisplayName" = "{APP_DISPLAY_NAME}";\n'
            if new != text:
                strings.write_text(new, encoding="utf-8")
                note(f"{strings.relative_to(root)}: CFBundleDisplayName -> {APP_DISPLAY_NAME}")

    # project.pbxproj 里的 INFOPLIST_KEY_CFBundleDisplayName（生成 Info.plist 时的默认值，
    # 本地化 strings 缺失时回退到它；键盘扩展同理）
    pbx = root / "Hamster.xcodeproj" / "project.pbxproj"
    if pbx.exists():
        text = pbx.read_text(encoding="utf-8")
        new = re.sub(
            r"(INFOPLIST_KEY_CFBundleDisplayName\s*=\s*)(?:\"[^\"]*\"|[^;]*);",
            rf'\g<1>"{APP_DISPLAY_NAME}";',
            text,
        )
        if new != text:
            pbx.write_text(new, encoding="utf-8")
            note(f"Hamster.xcodeproj/project.pbxproj: INFOPLIST_KEY_CFBundleDisplayName -> {APP_DISPLAY_NAME}")


def set_yaml_value(lines: list[str], section: str, key: str, value: str) -> list[str]:
    """在顶层 section 内设置 key: value，保留其余行与注释。幂等。"""
    section_re = re.compile(rf"^{re.escape(section)}:\s*(#.*)?$")
    key_re = re.compile(rf"^(\s+){re.escape(key)}:.*$")
    top_re = re.compile(r"^[A-Za-z_][\w-]*:")

    in_section = False
    section_idx = None
    for i, line in enumerate(lines):
        if section_re.match(line):
            in_section = True
            section_idx = i
            continue
        if in_section and top_re.match(line):
            in_section = False
        if in_section:
            m = key_re.match(line)
            if m:
                lines[i] = f"{m.group(1)}{key}: {value}"
                return lines
    if section_idx is not None:
        lines.insert(section_idx + 1, f"  {key}: {value}")
    else:
        if lines and lines[-1].strip():
            lines.append("")
        lines += [f"{section}:", f"  {key}: {value}"]
    return lines


def customize_hamster_yaml(root: Path) -> None:
    path = root / "Resources" / "SharedSupport" / "hamster.yaml"
    text = path.read_text(encoding="utf-8")
    lines = text.splitlines()
    lines = set_yaml_value(lines, "general", "enableAppleCloud", "false")
    lines = set_yaml_value(lines, "keyboard", "useKeyboardType", "chinese")
    # 借鉴微信输入法简洁布局：空格旁句号键 + 中英切换键 + 符号键
    lines = set_yaml_value(lines, "keyboard", "displaySpaceRightButton", "true")
    lines = set_yaml_value(lines, "keyboard", "displayChineseEnglishSwitchButton", "true")
    lines = set_yaml_value(lines, "keyboard", "displayClassifySymbolButton", "true")
    # 收起键盘按钮常驻工具栏 + 按键震动默认开（强度在键盘面板调）
    lines = set_yaml_value(lines, "toolbar", "displayKeyboardDismissButton", "true")
    lines = set_yaml_value(lines, "keyboard", "enableHapticFeedback", "true")
    new = "\n".join(lines) + "\n"
    # 自定义键盘空格键上的加载文案同步改名（仅显示）
    new = new.replace('loadingText: "仓输入法"', f'loadingText: "{APP_DISPLAY_NAME}"')
    if new != text:
        path.write_text(new, encoding="utf-8")
        note("hamster.yaml: enableAppleCloud=false, useKeyboardType=chinese（默认 26 键）")
    else:
        print("  = hamster.yaml: 已是默认 26 键且 iCloud 关闭，无需修改")


def pin_schema_inputs(root: Path) -> None:
    """锁定 InputSchemaBuild.sh 的浮动下载，保证构建可复现。"""
    path = root / "InputSchemaBuild.sh"
    if not path.exists():
        print("  ! 无 InputSchemaBuild.sh，跳过版本锁定")
        return
    text = path.read_text(encoding="utf-8")
    new = text.replace(
        "releases/latest/download/wanxiang-mini.zip",
        f"releases/download/{WANXIANG_MINI_VERSION}/wanxiang-mini.zip",
    )
    clone_line = "git clone --depth 1 https://github.com/imfuxiao/rime-base-shared-support.git"
    if clone_line in new and SHARED_SUPPORT_COMMIT not in new:
        new = new.replace(
            clone_line + ' "${shared_support_cache_dir}"',
            "git clone https://github.com/imfuxiao/rime-base-shared-support.git "
            '"${shared_support_cache_dir}" && '
            f'git -C "${{shared_support_cache_dir}}" checkout --quiet {SHARED_SUPPORT_COMMIT}',
        )
    if new != text:
        path.write_text(new, encoding="utf-8")
        note(
            f"InputSchemaBuild.sh: wanxiang-mini 锁定 {WANXIANG_MINI_VERSION}，"
            f"rime-base-shared-support 锁定 {SHARED_SUPPORT_COMMIT[:7]}"
        )
    else:
        print("  = InputSchemaBuild.sh: 下载版本已锁定，无需修改")


def patch_no_app_group_fallback(root: Path) -> None:
    """企业签/自签时 App Group 常被签名工具剥离（描述文件未授予原团队的组），
    containerURL 返回 nil，上游多处强制解包会直接闪退（初次编译方案阶段）。
    降级策略：无共享容器时回退到各自沙盒；键盘扩展首次启动从主 App 包内
    内置 zip 自举解压方案到扩展沙盒，并自动选默认方案。"""
    # 1. FileManager.shareURL 强制解包 -> 沙盒回退 + 自举 helper
    path = root / "Packages/HamsterKit/Sources/Extensions/FileManager+.swift"
    text = path.read_text(encoding="utf-8")
    if "cleanIMEBootstrapLock" not in text:
        text = text.replace("import Foundation",
                            "import Foundation\n\nprivate let cleanIMEBootstrapLock = NSLock()",
                            1)
        path.write_text(text, encoding="utf-8")
        note("FileManager+.swift: 自举全局锁（防并发解压竞态）")
    old = """  static var shareURL: URL {
    FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: HamsterConstants.appGroupName)!
      .appendingPathComponent("InputSchema")
  }"""
    new = """  static var hasAppGroupContainer: Bool {
    FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: HamsterConstants.appGroupName) != nil
  }

  static var shareURL: URL {
    // 清风输入法：自签剥离 App Group 时回退沙盒，避免强制解包闪退
    if let container = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: HamsterConstants.appGroupName) {
      return container.appendingPathComponent("InputSchema")
    }
    return sandboxDirectory.appendingPathComponent("InputSchema")
  }

  /// 清风输入法：Rime 实际运行目录（唯一真源）。
  /// 真 App Group 存在且无完全访问时扩展读不到共享容器，必须用沙盒；
  /// 无 App Group（自签剥离）时 appGroup* 已回退沙盒 InputSchema，可直接用。
  /// 检查/解压/部署/Rime 启动必须全部使用这两个目录，禁止查 A 读 B。
  static func rimeRuntimeSharedSupportDir(hasFullAccess: Bool) -> URL {
    (hasAppGroupContainer && !hasFullAccess)
      ? sandboxSharedSupportDirectory : appGroupSharedSupportDirectoryURL
  }
  static func rimeRuntimeUserDataDir(hasFullAccess: Bool) -> URL {
    (hasAppGroupContainer && !hasFullAccess)
      ? sandboxUserDataDirectory : appGroupUserDataDirectoryURL
  }
  /// 中文引擎诊断状态（面板/日志可查看，不吞错误）
  static var cleanIMEDiagnostic: String {
    get { UserDefaults.standard.string(forKey: "cleanIME.diagnostic") ?? "未自举" }
    set { UserDefaults.standard.set(newValue, forKey: "cleanIME.diagnostic") }
  }

  /// 键盘扩展自举：解压方案到 Rime 实际运行目录。
  static func bootstrapKeyboardSandboxIfNeeded(hasFullAccess: Bool = true) {
    cleanIMEBootstrapLock.lock()
    defer { cleanIMEBootstrapLock.unlock() }
    let sharedDir = rimeRuntimeSharedSupportDir(hasFullAccess: hasFullAccess)
    let userDir = rimeRuntimeUserDataDir(hasFullAccess: hasFullAccess)
    let fm = FileManager.default
    let appBundle = Bundle.main.bundleURL
      .deletingLastPathComponent().deletingLastPathComponent()
    let sharedSrc = appBundle
      .appendingPathComponent(HamsterConstants.rimeSharedSupportPathName)
      .appendingPathComponent(HamsterConstants.inputSchemaZipFile)
    let userSrc = appBundle
      .appendingPathComponent(HamsterConstants.rimeSharedSupportPathName)
      .appendingPathComponent(HamsterConstants.userDataZipFile)
    do {
      if !fm.fileExists(atPath: sharedDir
          .appendingPathComponent("hamster.yaml").path)
          || !fm.fileExists(atPath: userDir
            .appendingPathComponent("build/cleanime-dict-v18c").path) {
        try fm.createDirectory(at: sharedDir,
                               withIntermediateDirectories: true, attributes: nil)
        try fm.unzipItem(at: sharedSrc, to: sharedDir,
                         pathEncoding: .utf8)
      }
      // 以编译产物 build/ 为准：旧版只解压原始方案无 build，键盘无候选词，
      // 覆盖安装时沙盒保留，必须重新解压带预编译 build 的方案包。
      // 标记由本代码在校验完整后最后写入（不靠 zip 内标记）：解压中途被杀
      // 不会留下假标记，下次启动自动重试；table.bin 截断也触发重解压。
      let dictMarker = userDir
        .appendingPathComponent("build/cleanime-dict-v18c")
      let tableBin = userDir
        .appendingPathComponent("build/wanxiang.table.bin")
      let tableSize = (try? fm.attributesOfItem(atPath: tableBin.path)[.size]
        as? NSNumber)?.int64Value ?? 0
      // 每次启动自检自愈：标记缺失/table 截断/方案文件缺失任一命中即重解压
      // T9 缺失只记录、不阻断 26 键中文（大哥要求三.1）
      if !fm.fileExists(atPath: userDir
          .appendingPathComponent("build/t9.schema.yaml").path) {
        Logger.statistics.error("cleanIME: t9 schema missing (non-blocking) at \\(userDir.path)")
      }
      let schemaReady = fm.fileExists(atPath: userDir
        .appendingPathComponent("build/wanxiang.schema.yaml").path)
        && fm.fileExists(atPath: userDir
          .appendingPathComponent("build/wanxiang.prism.bin").path)
      if !fm.fileExists(atPath: dictMarker.path) || tableSize < 50_000_000
          || !schemaReady {
        try fm.createDirectory(at: userDir,
                               withIntermediateDirectories: true, attributes: nil)
        let tmpDir = fm.temporaryDirectory
          .appendingPathComponent("cleanime-bootstrap", isDirectory: true)
        try? fm.removeItem(at: tmpDir)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true,
                               attributes: nil)
        try fm.unzipItem(at: userSrc, to: tmpDir, pathEncoding: .utf8)
        // 校验关键产物完整才替换，避免半成品覆盖可用词库
        let tmpTable = tmpDir.appendingPathComponent("build/wanxiang.table.bin")
        let tmpSize = (try? fm.attributesOfItem(atPath: tmpTable.path)[.size]
          as? NSNumber)?.int64Value ?? 0
        // 校验产物齐全（不只看 50MB 阈值）：schema/table/prism 必需，t9 不阻断
        let required = ["build/wanxiang.schema.yaml", "build/wanxiang.table.bin",
                        "build/wanxiang.prism.bin", "wanxiang.schema.yaml"]
        let missing = required.filter {
          !fm.fileExists(atPath: tmpDir.appendingPathComponent($0).path) }
        guard tmpSize > 1_000_000, missing.isEmpty else {
          throw NSError(domain: "CleanIMEBootstrap", code: 1, userInfo: [
            NSLocalizedDescriptionKey:
              "prebuilt package incomplete missing=\\(missing) tableSize=\\(tmpSize) src=\\(userSrc.path) dst=\\(userDir.path)"])
        }
        // 原子切换+失败回滚：旧 build 先改名备份，新包全部就位才删备份；
        // 中途失败恢复旧词库，绝不把可用词库弄坏
        let buildDst = userDir
          .appendingPathComponent("build")
        let buildBak = userDir
          .appendingPathComponent("build.bak")
        try? fm.removeItem(at: buildBak)
        let hadOldBuild = fm.fileExists(atPath: buildDst.path)
        if hadOldBuild { try fm.moveItem(at: buildDst, to: buildBak) }
        do {
          // 替换方案包全部文件（全新安装需要 lua/opencc/各方案齐全），
          // 但保留用户数据：default.yaml（方案选择）、custom_phrase.txt（短语）、
          // 用户词频库（不在包内，不受影响）
          for name in try fm.contentsOfDirectory(atPath: tmpDir.path) {
            let dst = userDir.appendingPathComponent(name)
            if (name == "custom_phrase.txt" || name.hasSuffix(".userdb")),
               fm.fileExists(atPath: dst.path) { continue }
            try? fm.removeItem(at: dst)
            try fm.moveItem(at: tmpDir.appendingPathComponent(name), to: dst)
          }
        } catch {
          // 回滚旧词库后抛出，下次启动重试
          try? fm.removeItem(at: buildDst)
          if hadOldBuild { try? fm.moveItem(at: buildBak, to: buildDst) }
          throw error
        }
        try? fm.removeItem(at: buildBak)
        try? fm.removeItem(at: tmpDir)
        // 清除旧 Rime 状态文件，避免旧 schema_list/选项残留导致无候选
        for stale in ["user.yaml", "installation.yaml"] {
          try? fm.removeItem(at: userDir
            .appendingPathComponent(stale))
        }
        // 标记最后写入
        fm.createFile(atPath: dictMarker.path, contents: Data())
      }
      // 清风输入法第二版：已装用户沙盒 hamster.yaml 一次性迁移
      // （空格旁句号/中英切换/符号键），保留用户布局与皮肤选择
      let yamlURL = sharedDir
        .appendingPathComponent("hamster.yaml")
      if var yaml = try? String(contentsOf: yamlURL, encoding: .utf8),
         !yaml.contains("# cleanIME-v3") {
        for key in ["displaySpaceRightButton",
                    "displayChineseEnglishSwitchButton",
                    "displayClassifySymbolButton",
                    "displayKeyboardDismissButton",
                    "enableHapticFeedback"] {
          if let regex = try? NSRegularExpression(
            pattern: "(?m)^(\\\\s*\\(key):).*$") {
            yaml = regex.stringByReplacingMatches(
              in: yaml,
              range: NSRange(yaml.startIndex..., in: yaml),
              withTemplate: "$1 true")
          }
        }
        yaml += "\\n# cleanIME-v3\\n"
        try? yaml.write(to: yamlURL, atomically: true, encoding: .utf8)
      }
      cleanIMEDiagnostic = "OK shared=\\(sharedDir.path) user=\\(userDir.path) fullAccess=\\(hasFullAccess) appGroup=\\(hasAppGroupContainer)"
      Logger.statistics.info("cleanIME bootstrap \\(cleanIMEDiagnostic)")
    } catch {
      cleanIMEDiagnostic = "FAIL shared=\\(sharedDir.path) user=\\(userDir.path) fullAccess=\\(hasFullAccess) error=\\(error.localizedDescription)"
      Logger.statistics.error("cleanIME bootstrap \\(cleanIMEDiagnostic)")
    }
  }"""
    if old in text:
        path.write_text(text.replace(old, new), encoding="utf-8")
        note("FileManager+.swift: shareURL 无 App Group 回退沙盒 + 键盘自举解压")
    elif "bootstrapKeyboardSandboxIfNeeded" in text:
        print("  = FileManager+.swift: 已有无 App Group 回退，无需修改")
    else:
        print("  ! FileManager+.swift: 未找到 shareURL 原文，跳过（上游可能已变更）")

    # 2. PersistentController 强制解包 -> 沙盒回退
    path = root / "Packages/HamsterKit/Sources/Persistent/PersistentController.swift"
    if path.exists():
        text = path.read_text(encoding="utf-8")
        old = """    let storeURL = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: HamsterConstants.appGroupName)!
      .appendingPathComponent("\\(name).sqlite")"""
        new = """    // 清风输入法：无 App Group 时回退沙盒，避免强制解包闪退
    let storeURL = (FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: HamsterConstants.appGroupName)
      ?? FileManager.sandboxDirectory)
      .appendingPathComponent("\\(name).sqlite")"""
        if old in text:
            path.write_text(text.replace(old, new), encoding="utf-8")
            note("PersistentController.swift: 无 App Group 回退沙盒")
        elif "无 App Group 时回退沙盒" in text:
            print("  = PersistentController.swift: 已有回退，无需修改")

    # 3. UserDefaults.hamster 强制解包 -> standard 回退
    path = root / "Packages/HamsterKit/Sources/Extensions/UserDefaults+.swift"
    text = path.read_text(encoding="utf-8")
    old = "  static let hamster = UserDefaults(suiteName: HamsterConstants.appGroupName)!"
    new = ("  // 清风输入法：无 App Group 时回退 standard，避免强制解包闪退\n"
           "  static let hamster = UserDefaults(suiteName: HamsterConstants.appGroupName) ?? .standard")
    if old in text:
        path.write_text(text.replace(old, new), encoding="utf-8")
        note("UserDefaults+.swift: 无 App Group 回退 standard")
    elif "?? .standard" in text:
        print("  = UserDefaults+.swift: 已有回退，无需修改")

    # 4. 键盘启动自举 + 无共享配置时自动选默认方案
    path = root / "Packages/HamsterKeyboardKit/Sources/RimeContext/RimeContext.swift"
    text = path.read_text(encoding="utf-8")
    old = """  func start(hasFullAccess: Bool) async {
    Rime.shared.setNotificationDelegate(self)"""
    new = """  func start(hasFullAccess: Bool) async {
    // 清风输入法：无 App Group 时先从主 App 包内自举方案到扩展沙盒
    FileManager.bootstrapKeyboardSandboxIfNeeded(hasFullAccess: hasFullAccess)
    Rime.shared.setNotificationDelegate(self)"""
    if old in text:
        text = text.replace(old, new)
        note("RimeContext.swift: 键盘启动自举方案")
    old2 = """      guard let currentSchema = selectSchemas.first else {
        Logger.statistics.error("rime select schemas is empty.")
        return
      }"""
    new2 = """      guard let currentSchema = selectSchemas.first else {
        // 清风输入法：无共享配置（自签剥离 App Group）时自动选默认方案
        let available = Rime.shared.getAvailableRimeSchemas().sorted()
        if let fallback = available.first(where: { $0.schemaId == HamsterConstants.defaultRimeSchemaId }) ?? available.first {
          self.schemas = available
          self.selectSchemas = [fallback]
          self.currentSchema = fallback
          let handle = Rime.shared.setSchema(fallback.schemaId)
          Logger.statistics.info("fallback schema: \\(fallback.schemaName), handle = \\(handle)")
        } else {
          Logger.statistics.error("rime select schemas is empty.")
        }
        return
      }"""
    if old2 in text:
        text = text.replace(old2, new2)
        note("RimeContext.swift: 无共享配置自动选默认方案")
    # 5. 扩展启动兜底部署：build 缺失（预编译包未生效等）时 maintenance 部署一次，
    #    否则 librime 无编译词库，键盘打字无候选词
    old3 = """    Rime.shared.start(Rime.createTraits(
      sharedSupportDir: FileManager.appGroupSharedSupportDirectoryURL.path,
      userDataDir: hasFullAccess ? FileManager.appGroupUserDataDirectoryURL.path : FileManager.sandboxUserDataDirectory.path
    ))"""
    new3 = """    // 清风输入法：检查/自举/Rime 启动统一实际运行目录（查 A 读 B 是无候选根源）
    let qingfengSharedDir = FileManager.rimeRuntimeSharedSupportDir(hasFullAccess: hasFullAccess)
    let qingfengUserDir = FileManager.rimeRuntimeUserDataDir(hasFullAccess: hasFullAccess)
    let qingfengBuildReady = FileManager.default.fileExists(
      atPath: qingfengUserDir
        .appendingPathComponent("build/wanxiang.schema.yaml").path)
      && FileManager.default.fileExists(
        atPath: qingfengUserDir
          .appendingPathComponent("build/wanxiang.table.bin").path)
    Logger.statistics.info("cleanIME rime start shared=\\(qingfengSharedDir.path) user=\\(qingfengUserDir.path) buildReady=\\(qingfengBuildReady) diag=\\(FileManager.cleanIMEDiagnostic)")
    Rime.shared.start(Rime.createTraits(
      sharedSupportDir: qingfengSharedDir.path,
      userDataDir: qingfengUserDir.path
    ), maintenance: !qingfengBuildReady, fullCheck: false)"""
    if old3 in text:
        text = text.replace(old3, new3)
        note("RimeContext.swift: build 缺失时扩展启动兜底部署")
    elif "qingfengBuildReady" in text:
        print("  = RimeContext.swift: 已有兜底部署，无需修改")
    # 6. 中文模式防 ascii_mode 残留：启动选方案后若当前方案为中文方案，
    #    强制关 ascii_mode（旧状态文件残留会让拼音直出英文、无候选）
    old4 = """    // 设置初始输入方案
    setupRimeInputSchema()

    // 中英状态同步
    await setAsciiMode(Rime.shared.isAsciiMode())"""
    new4 = """    // 设置初始输入方案
    setupRimeInputSchema()

    // 清风输入法：中文方案启动强制中文模式，防 ascii_mode 残留直出英文
    if let schemaId = currentSchema?.schemaId,
       ["wanxiang", "t9"].contains(schemaId) {
      Rime.shared.asciiMode(false)
    }
    // 中英状态同步
    await setAsciiMode(Rime.shared.isAsciiMode())
    Logger.statistics.info("cleanIME schema=\\(currentSchema?.schemaId ?? "nil") ascii=\\(Rime.shared.isAsciiMode())")"""
    if old4 in text:
        text = text.replace(old4, new4)
        note("RimeContext.swift: 中文方案启动强制关 ascii_mode")
    path.write_text(text, encoding="utf-8")


SKIN_PRESETS_YAML = """
    # 清风输入法皮肤预设（主 App 配色设置页一键切换；色值为 BGR 顺序）
    - schemaName: clean_light
      name: 清风・浅色清爽
      author: CleanIME
      back_color: 0xDBD5D1
      button_back_color: 0xFFFFFF
      button_pressed_back_color: 0xF6F4F3
      button_front_color: 0x271811
      button_pressed_front_color: 0x271811
      button_swipe_front_color: 0xEB6325
      corner_radius: 5
      border_color: 0xF6F4F3
      text_color: 0x271811
      hilited_candidate_back_color: 0xF6F4F3
      hilited_candidate_text_color: 0xEB6325
      hilited_comment_text_color: 0xEB6325
      hilited_candidate_label_color: 0xEB6325
      candidate_text_color: 0x271811
      comment_text_color: 0x271811
      label_color: 0x271811
    - schemaName: clean_dark
      name: 清风・深色夜晚
      author: CleanIME
      back_color: 0x1E1C1C
      button_back_color: 0x3C3A3A
      button_pressed_back_color: 0x2E2C2C
      button_front_color: 0xFBFAF9
      button_pressed_front_color: 0xFBFAF9
      button_swipe_front_color: 0xFF840A
      corner_radius: 5
      border_color: 0x2E2C2C
      text_color: 0xFBFAF9
      hilited_candidate_back_color: 0x2E2C2C
      hilited_candidate_text_color: 0xFF840A
      hilited_comment_text_color: 0xFF840A
      hilited_candidate_label_color: 0xFF840A
      candidate_text_color: 0xFBFAF9
      comment_text_color: 0xFBFAF9
      label_color: 0xFBFAF9
    - schemaName: clean_green
      name: 清风・护眼绿
      author: CleanIME
      back_color: 0xD8E8DC
      button_back_color: 0xF1F8F4
      button_pressed_back_color: 0xE4F2EA
      button_front_color: 0x1F3524
      button_pressed_front_color: 0x1F3524
      button_swipe_front_color: 0x6C954C
      corner_radius: 5
      border_color: 0xE4F2EA
      text_color: 0x1F3524
      hilited_candidate_back_color: 0xE4F2EA
      hilited_candidate_text_color: 0x6C954C
      hilited_comment_text_color: 0x6C954C
      hilited_candidate_label_color: 0x6C954C
      candidate_text_color: 0x1F3524
      comment_text_color: 0x1F3524
      label_color: 0x1F3524
    - schemaName: clean_pink
      name: 清风・少女粉
      author: CleanIME
      back_color: 0xECE4FB
      button_back_color: 0xFAF7FF
      button_pressed_back_color: 0xF4EEFD
      button_front_color: 0x33235B
      button_pressed_front_color: 0x33235B
      button_swipe_front_color: 0x9948EC
      corner_radius: 5
      border_color: 0xF4EEFD
      text_color: 0x33235B
      hilited_candidate_back_color: 0xF4EEFD
      hilited_candidate_text_color: 0x9948EC
      hilited_comment_text_color: 0x9948EC
      hilited_candidate_label_color: 0x9948EC
      candidate_text_color: 0x33235B
      comment_text_color: 0x33235B
      label_color: 0x33235B
    - schemaName: clean_mono
      name: 清风・极简黑白
      author: CleanIME
      back_color: 0xE5E5E5
      button_back_color: 0xFFFFFF
      button_pressed_back_color: 0xFFFFFF
      button_front_color: 0x000000
      button_pressed_front_color: 0x000000
      button_swipe_front_color: 0x000000
      corner_radius: 5
      border_color: 0xE5E5E5
      text_color: 0x000000
      hilited_candidate_back_color: 0xFFFFFF
      hilited_candidate_text_color: 0x000000
      hilited_comment_text_color: 0x000000
      hilited_candidate_label_color: 0x000000
      candidate_text_color: 0x000000
      comment_text_color: 0x000000
      label_color: 0x000000
"""


def patch_skin_presets(root: Path) -> None:
    """6 套皮肤预设注入 hamster.yaml colorSchemas（跟随系统=关闭配色方案，
    其余 5 套在此；主 App 现有配色设置页即可一键切换）。"""
    path = root / "Resources" / "SharedSupport" / "hamster.yaml"
    text = path.read_text(encoding="utf-8")
    if "clean_light" in text:
        print("  = hamster.yaml: 已有清风皮肤预设，无需修改")
        return
    anchor = "\n# RIME 引擎相关配置"
    if anchor not in text:
        print("  ! hamster.yaml: 未找到 colorSchemas 结束锚点，跳过皮肤预设")
        return
    path.write_text(text.replace(anchor, SKIN_PRESETS_YAML + anchor), encoding="utf-8")
    note("hamster.yaml: 注入 5 套清风皮肤预设（+跟随系统共 6 套）")


def patch_keyboard_config_fallback(root: Path) -> None:
    """无 App Group 时键盘读不到主 App 写的 build/hamster.plist，配置全默认；
    初始化先自举，plist 缺失时回退读共享目录 hamster.yaml。"""
    path = (root / "Packages/HamsterKeyboardKit/Sources/KeyboardKit/Keyboard"
            / "KeyboardContext.swift")
    text = path.read_text(encoding="utf-8")
    old = """    do {"""
    # 只替换 init(controller:) 里的第一个 do {（配置加载处）
    idx = text.find("convenience init(")
    pos = text.find(old, idx) if idx >= 0 else -1
    if pos >= 0 and "bootstrapKeyboardSandboxIfNeeded" not in text:
        text = (text[:pos]
                + "    // 清风输入法：无 App Group 时先自举方案/配置到扩展沙盒\n"
                + "    FileManager.bootstrapKeyboardSandboxIfNeeded()\n"
                + text[pos:])
        note("KeyboardContext.swift: 初始化先自举")
    old2 = """    } catch {
      Logger.statistics.error("load build/hamster.yaml error: \\(error.localizedDescription)")
    }"""
    new2 = """    } catch {
      // 清风输入法：plist 缺失（无 App Group 降级）回退读 hamster.yaml
      self.hamsterConfiguration = try? HamsterConfigurationRepositories.shared
        .loadFromYAML(FileManager.sharedDir
          .appendingPathComponent("hamster.yaml"))
      Logger.statistics.error("load build/hamster.yaml error: \\(error.localizedDescription)")
    }"""
    if old2 in text:
        text = text.replace(old2, new2)
        note("KeyboardContext.swift: 配置 plist 缺失回退 hamster.yaml")
    elif "回退读 hamster.yaml" in text:
        print("  = KeyboardContext.swift: 已有配置回退，无需修改")
    path.write_text(text, encoding="utf-8")


def patch_prebuild_schemas(root: Path) -> None:
    """CI 预编译输入方案词库并打回 wanxiang-mini.zip。

    背景：无 App Group 时键盘扩展靠自举解压原始方案，但原始方案无 build/
    编译产物、扩展启动不部署，librime 无词库可用 -> 打字无候选词；
    在扩展内编译 50MB+ 词库又有内存上限风险。故在 CI（macOS）用
    rime_deployer 预先部署全部方案，把 build/ 塞回方案包，扩展解压即用。
    """
    path = root / "InputSchemaBuild.sh"
    if not path.exists():
        print("  ! 无 InputSchemaBuild.sh，跳过预编译补丁")
        return
    text = path.read_text(encoding="utf-8")
    marker = "# 清风输入法：预编译输入方案词库"
    if marker in text:
        print("  = InputSchemaBuild.sh: 已有预编译步骤，无需修改")
        return
    addition = '''
''' + marker + '''（无 App Group 时键盘扩展解压即用，避免无候选词）
# 用 librime 官方 macOS 包的 rime_deployer（与 .deps 的 1.18.0 一致；
# brew 在部分镜像无瓶子会源码编译，非常慢）
rime_dist_dir=".deps/rime-dist"
if [ ! -x "${rime_dist_dir}/dist/bin/rime_deployer" ]; then
  mkdir -p "${rime_dist_dir}"
  curl -fL --retry 3 -o .deps/rime-mac.tar.bz2 \\
    "https://github.com/rime/librime/releases/download/1.18.0/rime-1.18.0-macOS-universal.tar.bz2"
  tar --bzip2 -xf .deps/rime-mac.tar.bz2 -C "${rime_dist_dir}"
fi
rime_deployer="${rime_dist_dir}/dist/bin/rime_deployer"
# 官方包的 rime_deployer 无 LC_RPATH，依赖 @rpath/librime.1.dylib，
# 必须显式指定动态库搜索路径，否则 dyld 加载失败（Run #15 exit 2）
export DYLD_LIBRARY_PATH="${PWD}/${rime_dist_dir}/dist/lib${DYLD_LIBRARY_PATH:+:${DYLD_LIBRARY_PATH}}"
set -x
"${rime_deployer}" --version || echo "::error::rime_deployer --version failed rc=$?"
prebuild_dir="$(mktemp -d)"
mkdir -p "${prebuild_dir}/shared" "${prebuild_dir}/user"
unzip -q "${CI_PRIMARY_REPOSITORY_PATH}/Resources/SharedSupport/SharedSupport.zip" -d "${prebuild_dir}/shared"
unzip -q "${CI_PRIMARY_REPOSITORY_PATH}/Resources/SharedSupport/wanxiang-mini.zip" -d "${prebuild_dir}/user"
ls "${prebuild_dir}/user" | head -30
# 清风输入法：词库升级到万象完整版 v18.4.3（base 标准版词库，CC BY 4.0）
curl -fL --retry 3 -o .deps/wanxiang-base.zip \
  "https://github.com/amzxyz/rime-wanxiang/releases/download/v18.4.3/rime-wanxiang-base.zip"
mkdir -p "${prebuild_dir}/base"
unzip -q .deps/wanxiang-base.zip -d "${prebuild_dir}/base"
cp "${prebuild_dir}/base/dicts/"*.dict.yaml "${prebuild_dir}/user/dicts/"
cp "${prebuild_dir}/base/wanxiang.dict.yaml" "${prebuild_dir}/user/wanxiang.dict.yaml"
# 注意：不要打开 contextual_suggestions——包内无 wanxiang-lts-zh-hans.gram
# 语法模型，octagram 加载失败会导致方案整体加载失败、键盘无候选词（Run#25 实测）
ls -lh "${prebuild_dir}/user/dicts/jichu.dict.yaml"
# 清风输入法 v18c：删除全部方案 grammar 段——包内无 .gram 语法模型，
# octagram 加载失败可致方案整体加载失败；contextual_suggestions 关闭不够
python3 - "${prebuild_dir}/user" <<'PYEOF'
import pathlib, re, sys
for f in pathlib.Path(sys.argv[1]).glob("*.schema.yaml"):
    s = f.read_text(encoding="utf-8")
    s2 = re.sub(r"(?m)^grammar:\\n(?:[ \\t]+.*\\n)+", "", s)
    if s2 != s:
        f.write_text(s2, encoding="utf-8")
        print("stripped grammar:", f.name)
PYEOF
grep -l "^grammar:" "${prebuild_dir}/user"/*.schema.yaml && { echo "::error::grammar still present"; exit 2; } || true
if ! "${rime_deployer}" --build "${prebuild_dir}/user" "${prebuild_dir}/shared" > "${prebuild_dir}/deploy.log" 2>&1; then
  echo "::error::rime_deployer --build failed"
  tail -30 "${prebuild_dir}/deploy.log" | while IFS= read -r line; do echo "::error::${line}"; done
  exit 2
fi
tail -20 "${prebuild_dir}/deploy.log"
ls -la "${prebuild_dir}/user/build" || echo "::error::no build dir after deploy"
test -f "${prebuild_dir}/user/build/wanxiang.schema.yaml" || { echo "::error::missing build/wanxiang.schema.yaml"; ls "${prebuild_dir}/user/build" 2>&1 | head -30; exit 2; }
test -f "${prebuild_dir}/user/build/t9.schema.yaml" || { echo "::error::missing build/t9.schema.yaml"; exit 2; }
ls -lh "${prebuild_dir}/user/build"
# 词库升级标记：已装用户沙盒靠此判断重新解压新词库包
touch "${prebuild_dir}/user/build/cleanime-dict-v18c"
# 清风输入法 v18c：方案包瘦身重建——只留运行时必需文件（build 预编译产物/
# 方案/opencc/lua），去掉 60MB+ 源词库 dicts/，扩展内解压更快更不易被杀
rm -f "${CI_PRIMARY_REPOSITORY_PATH}/Resources/SharedSupport/wanxiang-mini.zip"
(cd "${prebuild_dir}/user" && zip -qry \\
  "${CI_PRIMARY_REPOSITORY_PATH}/Resources/SharedSupport/wanxiang-mini.zip" \
  build opencc lua default.yaml custom_phrase.txt LICENSE \
  wanxiang.schema.yaml t9.schema.yaml wanxiang_algebra.yaml wanxiang_symbols.yaml \
  wanxiang_english.schema.yaml wanxiang_mixedcode.schema.yaml wanxiang_reverse.schema.yaml)
ls -lh "${CI_PRIMARY_REPOSITORY_PATH}/Resources/SharedSupport/wanxiang-mini.zip"
unzip -l "${CI_PRIMARY_REPOSITORY_PATH}/Resources/SharedSupport/wanxiang-mini.zip" | grep -q 'build/wanxiang.schema.yaml'
# 清风输入法：实际候选冒烟测试（nihao/zhongguo/woaini 必须出候选）
cat > "${prebuild_dir}/smoke.c" <<'CEOF'
#include <stdio.h>
#include <string.h>
#include "rime_api.h"
int main(int argc,char**argv){
 RimeApi* api=rime_get_api();
 RIME_STRUCT(RimeTraits,traits);
 traits.shared_data_dir=argv[1]; traits.user_data_dir=argv[2];
 traits.app_name="rime.cleanime.smoke";
 api->setup(&traits); api->initialize(NULL);
 if(api->start_maintenance(1)) api->join_maintenance_thread();
 RimeSessionId s=api->create_session();
 if(!s){printf("SMOKE FAIL no session\n");return 1;}
 api->select_schema(s,"wanxiang");
 api->set_option(s,"ascii_mode",0);
 const char* cases[][2]={{"nihao","你好"},{"zhongguo","中国"},{"woaini","我爱你"}};
 int fail=0;
 for(int i=0;i<3;i++){
   api->clear_composition(s);
   api->simulate_key_sequence(s,cases[i][0]);
   RIME_STRUCT(RimeContext,ctx);
   int found=0;
   if(api->get_context(s,&ctx)){
     for(int j=0;j<ctx.menu.num_candidates;j++)
       if(ctx.menu.candidates[j].text && strstr(ctx.menu.candidates[j].text,cases[i][1])) found=1;
     printf("SMOKE %s candidates=%d expect=%s found=%d\n",cases[i][0],ctx.menu.num_candidates,cases[i][1],found);
     api->free_context(&ctx);
   }
   if(!found) fail=1;
 }
 api->destroy_session(s); api->finalize();
 printf(fail?"SMOKE FAIL\n":"SMOKE PASS\n");
 return fail;
}
CEOF
cc -I"${rime_dist_dir}/dist/include" "${prebuild_dir}/smoke.c" -L"${rime_dist_dir}/dist/lib" -lrime -Wl,-rpath,"${PWD}/${rime_dist_dir}/dist/lib" -o "${prebuild_dir}/smoke" || { echo "::error::smoke compile failed"; ls "${rime_dist_dir}/dist/include" 2>&1 | head; exit 2; }
"${prebuild_dir}/smoke" "${prebuild_dir}/shared" "${prebuild_dir}/user" | tee "${prebuild_dir}/smoke.log"
grep -q "SMOKE PASS" "${prebuild_dir}/smoke.log" || { echo "::error::candidate smoke test failed"; exit 2; }
rm -rf "${prebuild_dir}"
echo "Prebuilt rime schemas packed into wanxiang-mini.zip."
'''
    path.write_text(text.rstrip("\n") + "\n" + addition, encoding="utf-8")
    note("InputSchemaBuild.sh: CI 预编译方案词库 build/ 打回 wanxiang-mini.zip")


def patch_features2(root: Path) -> None:
    """第二版：皮肤面板/键盘音效/剪贴板短语/WebDAV同步。

    键盘侧功能自包含在扩展沙盒（企业签无 App Group 时主 App 与扩展不互通）；
    同步在主 App。文件与补丁数据在仓库 features2/（与 scripts/ 同级）。
    """
    import base64
    import importlib.util
    import json

    features2 = Path(__file__).resolve().parent.parent / "features2"
    if not features2.is_dir():
        print("  ! 无 features2/ 目录，跳过第二版")
        return

    copies = [
        ("keyboard/CleanIMEPanel.swift",
         "Packages/HamsterKeyboardKit/Sources/View/CleanIME/CleanIMEPanel.swift"),
        ("app/CleanIMESync.swift",
         "Packages/HamsteriOS/Sources/CleanIME/CleanIMESync.swift"),
        ("app/CleanIMESyncViewController.swift",
         "Packages/HamsteriOS/Sources/CleanIME/CleanIMESyncViewController.swift"),
    ]
    for src_rel, dst_rel in copies:
        src = features2 / src_rel
        dst = root / dst_rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        data = src.read_bytes()
        if not dst.exists() or dst.read_bytes() != data:
            dst.write_bytes(data)
            note(f"第二版文件 {dst_rel}")

    # 键盘音效 WAV（base64 存仓库，解码进 HamsterKeyboardKit 资源）
    spec = importlib.util.spec_from_file_location(
        "sounds_data", features2 / "sounds_data.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    sounds_dir = (root / "Packages/HamsterKeyboardKit/Sources/Resources"
                  / "CleanIMESounds")
    sounds_dir.mkdir(parents=True, exist_ok=True)
    written = 0
    for name, b64 in module.SOUNDS.items():
        data = base64.b64decode(b64)
        dst = sounds_dir / name
        if not dst.exists() or dst.read_bytes() != data:
            dst.write_bytes(data)
            written += 1
    if written:
        note(f"键盘音效 {written} 个 WAV -> CleanIMESounds/")
    else:
        print("  = 键盘音效 WAV 已就位，无需修改")

    # 图案皮肤背景图（base64 存仓库，程序生成无版权问题）
    spec = importlib.util.spec_from_file_location(
        "skins_data", features2 / "skins_data.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    skins_dir = (root / "Packages/HamsterKeyboardKit/Sources/Resources"
                 / "CleanIMESkins")
    skins_dir.mkdir(parents=True, exist_ok=True)
    written = 0
    for name, b64 in module.SKINS.items():
        data = base64.b64decode(b64)
        dst = skins_dir / name
        if not dst.exists() or dst.read_bytes() != data:
            dst.write_bytes(data)
            written += 1
    if written:
        note(f"图案皮肤 {written} 张背景图 -> CleanIMESkins/")

    # 上游接合补丁（old/new 精确替换；new 已存在则跳过，保证幂等）
    patches = json.loads((features2 / "patches.json").read_text(encoding="utf-8"))
    applied = 0
    for patch in patches:
        path = root / patch["file"]
        text = path.read_text(encoding="utf-8")
        if patch["new"] in text:
            continue
        # 幂等：补丁已被后续补丁改动时 new 不再精确命中，
        # 凭 new 中首行清风标记判断已应用，避免重复定义（CI 会跑两次定制）
        new_lines = patch["new"].splitlines()
        marker_idx = next(
            (i for i, ln in enumerate(new_lines) if "清风输入法" in ln), None)
        if marker_idx is not None:
            marker = new_lines[marker_idx].strip()
            following = [ln.strip() for ln in new_lines[marker_idx + 1:]
                         if ln.strip()]
            # 标记 + 紧随其后的代码行都在，才算已应用
            # （同文件多处补丁共用同一标记行时不能误跳）
            if marker in text and (not following or following[0] in text):
                continue
        if text.count(patch["old"]) == 0:
            # 已应用且被后续补丁改动过（重复运行），跳过保证幂等
            continue
        if text.count(patch["old"]) != 1:
            raise SystemExit(
                f"第二版补丁 old 未唯一命中: {patch['file']} "
                f"(count={text.count(patch['old'])})，上游可能已变更，停下排查")
        path.write_text(text.replace(patch["old"], patch["new"]), encoding="utf-8")
        applied += 1
    if applied:
        note(f"第二版接合补丁 {applied} 处")
    else:
        print("  = 第二版接合补丁已全部应用，无需修改")


def main(argv: list[str]) -> int:
    root = Path(argv[1]).resolve() if len(argv) > 1 else Path.cwd()
    markers = [
        root / "Hamster" / "Info.plist",
        root / "HamsterKeyboard" / "Info.plist",
        root / "Resources" / "SharedSupport" / "hamster.yaml",
    ]
    missing = [str(p) for p in markers if not p.exists()]
    if missing:
        print(f"错误：{root} 不像 Hamster 克隆目录，缺少：{missing}", file=sys.stderr)
        return 2

    print(f"定制上游克隆：{root}")
    customize_entitlements(root)
    customize_info_plist(root)
    customize_display_name(root)
    customize_hamster_yaml(root)
    pin_schema_inputs(root)
    patch_no_app_group_fallback(root)
    patch_skin_presets(root)
    patch_keyboard_config_fallback(root)
    patch_features2(root)
    patch_prebuild_schemas(root)
    # 诊断：CI 上 swiftc -parse 检查改动文件语法，报错以 annotation 暴露
    import shutil
    import subprocess
    if shutil.which("swiftc"):
        for rel in [
            "Packages/HamsterKeyboardKit/Sources/View/CleanIME/CleanIMEPanel.swift",
            "Packages/HamsterKeyboardKit/Sources/View/KeyboardRootView.swift",
            "Packages/HamsterKeyboardKit/Sources/View/KeyboardToolbarView.swift",
            "Packages/HamsterKeyboardKit/Sources/Controller/KeyboardInputViewController.swift",
            "Packages/HamsterKeyboardKit/Sources/RimeContext/RimeContext.swift",
        ]:
            result = subprocess.run(
                ["swiftc", "-parse", str(root / rel)],
                capture_output=True, text=True)
            if result.returncode != 0:
                for line in (result.stderr or result.stdout).splitlines()[:20]:
                    print(f"::error::{rel}: {line}")
    print(f"完成（{len(changes)} 处修改）。bundle id 未改动，交自签工具处理。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
