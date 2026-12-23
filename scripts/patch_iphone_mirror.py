#!/usr/bin/env python3
"""Idempotent patch for refs/iphone-mirror-mcp to support iPhone Duo / foldable aspect ratios."""
import pathlib
import sys

root = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else pathlib.Path("refs/iphone-mirror-mcp")

coords_path = root / "Sources/IPhoneMirrorCore/Coordinates.swift"
coords = coords_path.read_text(encoding="utf-8")
old_coords = """public func looksLikePhone(_ size: CGSize) -> Bool {
  guard size.width > 0, size.height > 0 else { return false }
  let ratio = max(size.width, size.height) / min(size.width, size.height)
  return (1.6...2.6).contains(ratio)
}"""
new_coords = """public func looksLikePhone(_ size: CGSize) -> Bool {
  guard size.width >= 180, size.height >= 180 else { return false }
  let ratio = max(size.width, size.height) / min(size.width, size.height)
  return (1.0...2.7).contains(ratio)
}"""
if new_coords not in coords:
    assert old_coords in coords, "Expected looksLikePhone block not found in Coordinates.swift"
    coords_path.write_text(coords.replace(old_coords, new_coords, 1), encoding="utf-8")

ctrl_path = root / "Sources/IPhoneMirrorCore/Controller.swift"
ctrl = ctrl_path.read_text(encoding="utf-8")

if "private func isMirroring(_ size: CGSize, pid: pid_t) -> Bool" not in ctrl:
    helper = """  private func isMirroring(_ size: CGSize, pid: pid_t) -> Bool {
    guard looksLikePhone(size) else { return false }
    if let msg = Safety.windowMessage(pid: pid), !msg.isEmpty { return false }
    return true
  }

  private func windowText(_ image: CGImage) -> String {"""
    assert "  private func windowText(_ image: CGImage) -> String {" in ctrl
    ctrl = ctrl.replace("  private func windowText(_ image: CGImage) -> String {", helper, 1)

replacements = [
    (
        "    if requirePhone, !looksLikePhone(local.size) {\n      throw MirrorError.notMirroring(windowText(image))",
        "    if requirePhone, !isMirroring(local.size, pid: win.pid) {\n      throw MirrorError.notMirroring(Safety.windowMessage(pid: win.pid) ?? windowText(image))",
    ),
    (
        "      if looksLikePhone(CGSize(width: f.content.w, height: f.content.h)) {",
        "      if isMirroring(CGSize(width: f.content.w, height: f.content.h), pid: f.win.pid) {",
    ),
    (
        "        let text = windowText(f.image)",
        "        let text = Safety.windowMessage(pid: f.win.pid) ?? windowText(f.image)",
    ),
    (
        "        if looksLikePhone(CGSize(width: f.content.w, height: f.content.h)) {",
        "        if isMirroring(CGSize(width: f.content.w, height: f.content.h), pid: f.win.pid) {",
    ),
    (
        "        lastError = MirrorError.notMirroring(windowText(f.image))",
        "        lastError = MirrorError.notMirroring(Safety.windowMessage(pid: f.win.pid) ?? windowText(f.image))",
    ),
    (
        "    if let c = contentCache, c.size == win.frame.size, looksLikePhone(c.rect.size) {",
        "    if let c = contentCache, c.size == win.frame.size, isMirroring(c.rect.size, pid: win.pid) {",
    ),
]

for old, new in replacements:
    if new not in ctrl:
        assert old in ctrl, f"Expected snippet not found in Controller.swift: {old}"
        ctrl = ctrl.replace(old, new, 1)

ctrl_path.write_text(ctrl, encoding="utf-8")
print("Patched iphone-mirror-mcp for iPhone Duo / foldable aspect ratios.")

# Keep icon hints tied to the exact OCR frame, including during incoming messages.
hints = pathlib.Path(__file__).with_name("MirrorHints.swift")
ctrl_path.with_name(hints.name).write_bytes(hints.read_bytes())
if "MirrorHints.json" not in ctrl:
    for old, new in [
        ("accurate: Bool) async throws -> (ViewMapping, [TextBox]) {\n    let f = try await frame()",
         "accurate: Bool, hints: ((String) -> Void)? = nil) async throws -> (ViewMapping, [TextBox]) {\n    let f = try await frame()"),
        ("    return (v, boxes)\n  }\n\n  public func readScreen",
         "    if region == nil { hints?(MirrorHints.json(crop, view: v, boxes: boxes)) }\n    return (v, boxes)\n  }\n\n  public func readScreen"),
        ("    let (v, boxes) = try await ocr(region: region, accurate: accurate)",
         "    var hints = \"\"\n    let (v, boxes) = try await ocr(region: region, accurate: accurate) { hints = $0 }"),
        (r'return "{\"view\":[\(v.width),\(v.height)],\"fields\":', r'return "{\(hints)\"view\":[\(v.width),\(v.height)],\"fields\":'),
    ]:
        assert old in ctrl, old
        ctrl = ctrl.replace(old, new, 1)
    ctrl_path.write_text(ctrl, encoding="utf-8")

# A process serves one patrol. Keep Esc latched across model inference and idle waits.
safety_path = ctrl_path.with_name("Safety.swift")
safety = safety_path.read_text(encoding="utf-8")
if "func checkEscape()" not in safety:
    declaration = "  private var holdUntil: Date?"
    assert declaration in safety and "    guard let until = holdUntil" in safety
    safety = safety.replace(declaration, '''  private var escaped = false

  func checkEscape() throws {
    lock.lock()
    defer { lock.unlock() }
    if escaped { throw MirrorError.aborted("Esc pressed") }
  }

''' + declaration, 1)
    safety = safety.replace("    guard let until = holdUntil",
                            "    if isEsc { escaped = true }\n    guard let until = holdUntil", 1)
    safety_path.write_text(safety, encoding="utf-8")

if "UserActivityMonitor.shared.checkEscape()" not in ctrl:
    for anchor, line in [
        ("  public func launch() async throws -> String {", "    UserActivityMonitor.shared.start()"),
        ("  public func readScreen(region: Rect?, accurate: Bool) async throws -> String {",
         "    try UserActivityMonitor.shared.checkEscape()"),
        ("    for attempt in 0..<3 {", "      try UserActivityMonitor.shared.checkEscape()"),
        ("    while monitor.idleSeconds() < need {", "      try monitor.checkEscape()"),
    ]:
        assert ctrl.count(anchor) == 1, anchor
        ctrl = ctrl.replace(anchor, anchor + "\n" + line, 1)
    ctrl = ctrl.replace("where attempt < 2 && Input.posted.value",
                        'where !why.contains("Esc") && attempt < 2 && Input.posted.value')
    ctrl_path.write_text(ctrl, encoding="utf-8")

# Recheck the frame after waiting for Mac input to stop, before sending a tap.
if "tap target changed" not in ctrl:
    before = "    return try await act(geo, o) { g in try await Input.tap(p, holdMs: 60, guard: g) }"
    assert ctrl.count(before) == 1
    ctrl = ctrl.replace(before, '''    let initial = await quickThumb()
    return try await act(geo, o) { g in
      guard let initial, let current = await self.quickThumb(), initial.differingCells(current) <= 8 else {
        throw MirrorError.aborted("tap target changed")
      }
      try g.check()
      try await Input.tap(p, holdMs: 60, guard: g)
    }''', 1)
    ctrl_path.write_text(ctrl, encoding="utf-8")

# Animated messages must not invalidate a stable rail back or WeChat tab button.
stable_rail_new = """      let stableRailButton = normalized && abs(x - 0.897) < 0.01
        && ((0.24...0.42).contains(y) || (0.68...0.72).contains(y))
        && MirrorHints.stableButton(initial, current, x: x, y: y)"""
stable_rail_old = """      let stableRailButton = normalized && abs(x - 0.897) < 0.01 && (0.28...0.39).contains(y)
        && MirrorHints.stableButton(initial, current, x: x, y: y)"""
if stable_rail_old in ctrl:
    ctrl = ctrl.replace(stable_rail_old, stable_rail_new, 1)
    ctrl_path.write_text(ctrl, encoding="utf-8")
elif "stableRailButton" not in ctrl:
    old_guard = "      guard let initial, let current = await self.quickThumb(), initial.differingCells(current) <= 8 else {"
    assert old_guard in ctrl
    ctrl = ctrl.replace(old_guard, '''      guard let initial, let current = await self.quickThumb() else {
        throw MirrorError.aborted("tap target changed")
      }
''' + stable_rail_new + '''
      guard stableRailButton || initial.differingCells(current) <= 8 else {''', 1)
    ctrl_path.write_text(ctrl, encoding="utf-8")

# Island Menu requests a header retry on uncertain titles in side-rail, full-width, or split views.
title_cond_new = """    if accurate, region != nil, sy < 2, sw / Double(v.width) >= 0.38, sh / Double(v.height) <= 0.17 {"""
title_cond_old = """    if accurate, region != nil, sx < 1, sy < 1, abs(sw / Double(v.width) - 0.82) < 0.01,
       abs(sh / Double(v.height) - 0.11) < 0.005 {"""
if title_cond_old in ctrl:
    ctrl = ctrl.replace(title_cond_old, title_cond_new, 1)
    ctrl_path.write_text(ctrl, encoding="utf-8")
elif "MirrorHints.titleLayers" not in ctrl:
    anchor = "    let boxes = try OCR.recognize(crop, accurate: accurate, languages: config.ocrLanguages).map { b in"
    assert ctrl.count(anchor) == 1
    ctrl = ctrl.replace(anchor, '''    var recognized = try OCR.recognize(crop, accurate: accurate, languages: config.ocrLanguages)
''' + title_cond_new + '''
      for layer in MirrorHints.titleLayers(crop) {
        recognized += (try? OCR.recognize(layer, accurate: true, languages: config.ocrLanguages)) ?? []
      }
    }
    let boxes = recognized.map { b in''', 1)
    ctrl_path.write_text(ctrl, encoding="utf-8")

# Revalidate the exact three controls on animated full-width Duo chats.
if "func fullWidthChatVisible" not in ctrl:
    anchor = "  private func quickThumb() async -> Thumb? {"
    assert ctrl.count(anchor) == 1
    ctrl = ctrl.replace(anchor, '''  private func fullWidthChatVisible() async -> Bool {
    guard let f = try? await frame(),
          let crop = Capture.crop(f.image, content: f.contentPx, region: .unit) else { return false }
    return MirrorHints.fullWidthChat(crop)
  }

''' + anchor, 1)
    anchor = "      guard stableRailButton || initial.differingCells(current) <= 8 else {"
    assert ctrl.count(anchor) == 1
    ctrl = ctrl.replace(anchor, '''      let corner = normalized && abs(x - 0.089) < 0.001 && abs(y - 0.061) < 0.001
      let chatBack = corner ? await self.fullWidthChatVisible() : false
      guard corner ? chatBack : (stableRailButton || initial.differingCells(current) <= 8) else {''', 1)
    ctrl_path.write_text(ctrl, encoding="utf-8")

if "MirrorHints.phoneBounds" not in ctrl:
    anchor = "      let px = Capture.contentBounds(image)"
    assert ctrl.count(anchor) == 1
    ctrl = ctrl.replace(anchor, "      let px = MirrorHints.phoneBounds(Capture.contentBounds(image), win.frame.size, s)", 1)
    ctrl_path.write_text(ctrl, encoding="utf-8")

# Never run OCR on phone frames into error strings/logs when mirroring state is uncertain.
old_wtext = """  private func windowText(_ image: CGImage) -> String {
    let lines = (try? OCR.recognize(image, accurate: false, languages: config.ocrLanguages)) ?? []
    return String(lines.map(\\.text).joined(separator: " ").prefix(160))
  }"""
new_wtext = """  private func windowText(_ image: CGImage) -> String { "" }"""
if new_wtext not in ctrl:
    assert old_wtext in ctrl, "Expected windowText block not found in Controller.swift"
    ctrl = ctrl.replace(old_wtext, new_wtext, 1)
    ctrl_path.write_text(ctrl, encoding="utf-8")

# Match localized Chinese iPhone Mirroring menu items in addition to English defaults.
old_menu = """    let (title, key): (String, CGKeyCode) = switch action {
    case .home: (config.menuHome, 18)
    case .appSwitcher: (config.menuAppSwitcher, 19)
    case .spotlight: (config.menuSpotlight, 20)
    }"""
new_menu = """    let (titles, key): ([String], CGKeyCode) = switch action {
    case .home: ([config.menuHome, "主屏幕"], 18)
    case .appSwitcher: ([config.menuAppSwitcher, "App切换器", "App 切换器"], 19)
    case .spotlight: ([config.menuSpotlight, "聚焦", "聚焦搜索"], 20)
    }
    let title = titles[0]"""
if "主屏幕" not in ctrl:
    assert old_menu in ctrl, "Expected menu switch block not found in Controller.swift"
    ctrl = ctrl.replace(old_menu, new_menu, 1)
    old_press = "        if !Input.pressMenuItem(pid: geo.win.pid, title: title) {"
    new_press = "        if !titles.contains(where: { Input.pressMenuItem(pid: geo.win.pid, title: $0) }) {"
    assert old_press in ctrl, "Expected pressMenuItem call not found in Controller.swift"
    ctrl = ctrl.replace(old_press, new_press, 1)
    ctrl_path.write_text(ctrl, encoding="utf-8")

# Restrict helper log file permissions to owner-only (0600).
log_path = ctrl_path.with_name("Log.swift")
log_src = log_path.read_text(encoding="utf-8")
if "0o600" not in log_src:
    anchor = "      if !fm.fileExists(atPath: path) { fm.createFile(atPath: path, contents: nil) }"
    assert anchor in log_src, "Expected Log.swift createFile line not found"
    log_src = log_src.replace(
        anchor,
        anchor + "\n      try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)",
        1,
    )
    log_path.write_text(log_src, encoding="utf-8")
