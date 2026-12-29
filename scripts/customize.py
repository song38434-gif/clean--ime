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

  /// 无 App Group 时键盘扩展自举：从主 App 包内内置 zip 解压方案到扩展沙盒。
  /// 仅键盘扩展调用（Bundle.main 为 appex，主 App 包在其上两级）。
  static func bootstrapKeyboardSandboxIfNeeded() {
    guard !hasAppGroupContainer else { return }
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
      if !fm.fileExists(atPath: appGroupSharedSupportDirectoryURL
        .appendingPathComponent("hamster.yaml").path) {
        try fm.createDirectory(at: appGroupSharedSupportDirectoryURL,
                               withIntermediateDirectories: true, attributes: nil)
        try fm.unzipItem(at: sharedSrc, to: appGroupSharedSupportDirectoryURL,
                         pathEncoding: .utf8)
      }
      if !fm.fileExists(atPath: appGroupUserDataDirectoryURL
        .appendingPathComponent("wanxiang.schema.yaml").path) {
        try fm.createDirectory(at: appGroupUserDataDirectoryURL,
                               withIntermediateDirectories: true, attributes: nil)
        try fm.unzipItem(at: userSrc, to: appGroupUserDataDirectoryURL,
                         pathEncoding: .utf8)
      }
    } catch {
      Logger.statistics.error("bootstrap keyboard sandbox error: \\(error.localizedDescription)")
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
    FileManager.bootstrapKeyboardSandboxIfNeeded()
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
    path.write_text(text, encoding="utf-8")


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
    print(f"完成（{len(changes)} 处修改）。bundle id 未改动，交自签工具处理。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
