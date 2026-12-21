import Darwin
import DevcleanCore
import Foundation

let helpText = """
devclean — quét và dọn cache dev trên máy Mac này

Cách dùng:
  devclean             quét ổ đĩa, chọn mục cần xoá, xoá, báo dung lượng lấy lại
  devclean --dry-run   chỉ quét và liệt kê, không xoá gì (alias: -n)
  devclean --help

Phím trong danh sách:
  ↑/↓ hoặc k/j   di chuyển           PgUp/PgDn   nhảy 10 dòng
  ←/→ hoặc h/l   thu gọn / mở nhóm   space       tick mục (trên tiêu đề: tick cả nhóm)
  s              tick tất cả mục an toàn          a   tick tất cả
  enter          xác nhận            q/Esc       thoát

Thêm thư mục riêng: mỗi dòng một đường dẫn trong ~/.config/devclean/paths
"""

// MARK: - Arguments

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("-h") || arguments.contains("--help") {
    print(helpText)
    exit(0)
}
let unknown = arguments.filter { !["--dry-run", "-n"].contains($0) }
if !unknown.isEmpty {
    print("Tham số không hợp lệ: \(unknown.joined(separator: " ")) — xem devclean --help")
    exit(2)
}
let dryRun = arguments.contains("--dry-run") || arguments.contains("-n")
let isTTY = isatty(STDOUT_FILENO) == 1
Style.enabled = isTTY

// MARK: - Scan

let config = ScanConfig.live()
let runner = ProcessRunner()
let scanner = CacheScanner(config: config, runner: runner)

func progressBar(_ done: Int, _ total: Int, width: Int) -> String {
    let filled = total > 0 ? Int(Double(width) * Double(done) / Double(total)) : 0
    return Style.cyan + String(repeating: "━", count: filled) + Style.reset
        + Style.gray + String(repeating: "━", count: max(width - filled, 0)) + Style.reset
}

let scanSpinner = Spinner()
if isTTY { scanSpinner.start("Đang quét ổ đĩa…") }
let scan = scanner.scan { done, total in
    scanSpinner.update("Đang đo dung lượng  \(progressBar(done, total, width: 24))  \(Style.dim)\(done)/\(total)\(Style.reset)")
}
if isTTY { scanSpinner.stop() }

let items = scan.items
let stats = volumeStats()
let volumeName = (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]))?.volumeName ?? "Ổ đĩa"

func total(_ list: [CleanItem]) -> Int64 { list.reduce(0) { $0 + $1.sizeBytes } }
func total(of indices: [Int]) -> Int64 { indices.reduce(0) { $0 + items[$1].sizeBytes } }
let groupTotals = Dictionary(grouping: items.indices, by: { items[$0].group }).mapValues { total(of: $0) }
let maxGroupTotal = groupTotals.values.max() ?? 0
let maxItemSize = items.map(\.sizeBytes).max() ?? 0

// MARK: - Layout

struct Layout {
    let width: Int
    let sizeWidth = 9
    let barWidth = 12
    var titleWidth: Int { max(16, min(38, width - 4 - 1 - sizeWidth - 2 - barWidth - 2 - 18)) }
    var noteWidth: Int { max(width - (4 + titleWidth + 1 + sizeWidth + 2 + barWidth + 2), 0) }

    init(columns: Int) { width = min(max(columns, 60), 104) }
}

func percent(_ used: Int64, _ totalBytes: Int64) -> String {
    totalBytes > 0 ? "\(Int((Double(used) / Double(totalBytes) * 100).rounded()))%" : "?"
}

func headerLines(_ layout: Layout) -> [String] {
    let selectable = items.filter { $0.disabledReason == nil }
    let safeTotal = total(selectable.filter { $0.group.safety == .safe })
    let cautionTotal = total(selectable.filter { $0.group.safety == .caution })
    let rest = max(stats.used - total(items), 0)
    let pct = percent(stats.used, stats.total)
    let barWidth = max(layout.width - 4 - visibleWidth(volumeName) - 2 - 6, 10)
    var lines = box(title: "devclean", lines: [
        "\(Style.bold)\(volumeName)\(Style.reset)  \(usageBar(used: stats.used, total: stats.total, width: barWidth))  \(Style.bold)\(pct)\(Style.reset)",
        "đã dùng \(formatBytes(stats.used)) / \(formatBytes(stats.total)) · trống \(Style.bold)\(formatBytes(stats.available))\(Style.reset)",
        "có thể dọn  \(Style.green)●\(Style.reset) an toàn \(Style.bold)\(formatBytes(safeTotal))\(Style.reset)"
            + "   \(Style.yellow)●\(Style.reset) cẩn thận \(Style.bold)\(formatBytes(cautionTotal))\(Style.reset)"
            + "   \(Style.dim)· chưa phân loại \(formatBytes(rest))\(Style.reset)",
    ], width: layout.width)
    for warning in scan.warnings {
        lines.append("\(Style.yellow)⚠ \(fit(warning, layout.width - 2))\(Style.reset)")
    }
    return lines
}

func groupRow(_ group: ItemGroup, layout: Layout, state: SelectionState?) -> String {
    let members = items.indices.filter { items[$0].group == group }
    let color = Style.color(for: group.safety)
    let isCursor = state?.currentRow == .group(group)
    let mark = isCursor ? "\(Style.cyan)▌\(Style.reset)" : " "
    let arrow = state.map { $0.collapsed.contains(group) ? "▸" : "▾" } ?? "■"
    let title = fit("\(group.title) (\(members.count))", layout.titleWidth, pad: true)
    let groupTotal = groupTotals[group] ?? 0
    let size = rightAlign(formatBytes(groupTotal), layout.sizeWidth)
    let bar = sizeBar(groupTotal, max: maxGroupTotal, width: layout.barWidth)
    let picked = state.map { s in members.filter { s.selected.contains($0) }.count } ?? 0
    let pickedText = picked > 0 ? "\(Style.green)✔\(picked)\(Style.reset) " : ""
    let badge = Style.badge(for: group.safety)
    let hintWidth = layout.noteWidth - visibleWidth(badge) - 1 - visibleWidth(pickedText)
    return "\(mark) \(color)\(arrow)\(Style.reset) \(color)\(Style.bold)\(title)\(Style.reset) "
        + "\(Style.bold)\(size)\(Style.reset)  \(color)\(bar)\(Style.reset)  "
        + "\(badge) \(pickedText)\(Style.dim)\(fit(group.hint, hintWidth))\(Style.reset)"
}

func itemRow(_ index: Int, layout: Layout, state: SelectionState?) -> String {
    let item = items[index]
    let disabled = item.disabledReason != nil
    let selected = state?.selected.contains(index) ?? false
    let isCursor = state?.currentRow == .item(index)
    let mark = isCursor ? "\(Style.cyan)▌\(Style.reset)" : " "
    let checkbox: String
    if state == nil {
        checkbox = "\(Style.gray)•\(Style.reset)"
    } else if disabled {
        checkbox = "\(Style.red)⊘\(Style.reset)"
    } else if selected {
        checkbox = "\(Style.green)◉\(Style.reset)"
    } else {
        checkbox = "\(Style.gray)○\(Style.reset)"
    }
    let titleStyle = disabled ? Style.dim : selected ? Style.bold : ""
    let title = "\(titleStyle)\(fit(item.title, layout.titleWidth, pad: true))\(Style.reset)"
    let size = rightAlign(formatBytes(item.sizeBytes), layout.sizeWidth)
    let barColor = disabled ? Style.gray : Style.color(for: item.group.safety)
    let bar = sizeBar(item.sizeBytes, max: maxItemSize, width: layout.barWidth)
    let noteText = item.disabledReason.map { "🔒 " + $0 } ?? item.note ?? ""
    let noteColor = noteText.hasPrefix("⚠") ? Style.yellow : Style.dim
    return "\(mark) \(checkbox) \(title) \(disabled ? Style.dim : "")\(size)\(Style.reset)  "
        + "\(barColor)\(bar)\(Style.reset)  \(noteColor)\(fit(noteText, layout.noteWidth))\(Style.reset)"
}

/// Highlights the cursor line across the full width.
func highlight(_ line: String, width: Int) -> String {
    guard Style.enabled else { return line }
    let background = Style.cursorBackground
    return background + padStyled(line, width).replacingOccurrences(of: Style.reset, with: Style.reset + background) + Style.reset
}

// MARK: - Dry run / non-interactive

if dryRun || !isTTY {
    let layout = Layout(columns: isTTY ? terminalSize().cols : 104)
    headerLines(layout).forEach { print($0) }
    print("")
    if items.isEmpty { print("Không tìm thấy mục nào để dọn.") }
    for group in ItemGroup.allCases where groupTotals[group] != nil {
        print(groupRow(group, layout: layout, state: nil))
        for index in items.indices where items[index].group == group {
            print(itemRow(index, layout: layout, state: nil))
        }
    }
    print("")
    if !dryRun {
        print("Cần chạy trong terminal để chọn và xoá (hoặc dùng --dry-run).")
        exit(1)
    }
    print("\(Style.dim)Chạy \(Style.reset)\(Style.bold)devclean\(Style.reset)\(Style.dim) (không có --dry-run) để chọn và dọn.\(Style.reset)")
    exit(0)
}

if items.isEmpty {
    headerLines(Layout(columns: terminalSize().cols)).forEach { print($0) }
    print("Không tìm thấy mục nào để dọn. 🎉")
    exit(0)
}

// MARK: - Picker

func keyHint(_ key: String, _ label: String) -> String {
    "\(Style.cyan)\(Style.bold)\(key)\(Style.reset) \(Style.dim)\(label)\(Style.reset)"
}

func runPicker() -> Set<Int>? {
    let collapsedByDefault = Set(ItemGroup.allCases.filter { group in
        group == .simulator || items.filter { $0.group == group }.count > 12
    })
    var state = SelectionState(
        itemGroups: items.map(\.group),
        disabled: Set(items.indices.filter { items[$0].disabledReason != nil }),
        safe: Set(items.indices.filter { items[$0].group.safety == .safe && !items[$0].excludedFromBulk }),
        collapsed: collapsedByDefault)

    let terminal = RawTerminal()
    terminal.enter()
    defer { terminal.restore() }
    var top = 0

    while true {
        let (rows, cols) = terminalSize()
        let layout = Layout(columns: cols)
        let header = headerLines(layout)
        let viewHeight = max(rows - header.count - 1 - 3, 3)

        let lines: [String] = state.rows.enumerated().map { position, row in
            let text: String
            switch row {
            case .group(let group): text = groupRow(group, layout: layout, state: state)
            case .item(let index): text = itemRow(index, layout: layout, state: state)
            }
            return position == state.cursor ? highlight(text, width: layout.width) : text
        }
        // Keep the cursor visible, showing the group header above a first item when possible.
        if state.cursor - 1 < top { top = max(state.cursor - 1, 0) }
        if state.cursor >= top + viewHeight { top = state.cursor - viewHeight + 1 }
        top = max(min(top, lines.count - viewHeight), 0)
        let visible = Array(lines[top..<min(top + viewHeight, lines.count)])

        let chosen = state.selected.sorted()
        let chosenTotal = total(of: chosen)
        let status = chosen.isEmpty
            ? "\(Style.dim)Chưa chọn mục nào — space để tick, s để chọn nhanh mục an toàn\(Style.reset)"
            : "\(Style.green)✔\(Style.reset) \(Style.bold)\(chosen.count) mục · \(formatBytes(chosenTotal))\(Style.reset)"
                + "   →   trống sau khi dọn ≈ \(Style.green)\(Style.bold)\(formatBytes(stats.available + chosenTotal))\(Style.reset)"
        let scroll = lines.count > viewHeight ? "\(Style.dim)\(top + 1)–\(top + visible.count)/\(lines.count)\(Style.reset)" : ""
        let statusLine = padStyled(status, layout.width - visibleWidth(scroll)) + scroll
        let onHeader: Bool = { if case .group = state.currentRow { return true }; return false }()
        let hints = [keyHint("↑↓", "chọn"), keyHint("␣", onHeader ? "tick cả nhóm" : "tick"), keyHint("←→", "thu/mở"),
                     keyHint("s", "an toàn"), keyHint("a", "tất cả"), keyHint("⏎", "dọn"), keyHint("q", "thoát")]
            .joined(separator: "  ")

        var screen = header + [""] + visible
        screen += Array(repeating: "", count: viewHeight - visible.count)
        screen += ["\(Style.gray)\(String(repeating: "─", count: layout.width))\(Style.reset)", statusLine, hints]
        writeOut("\u{1B}[H" + screen.map { $0 + "\u{1B}[K" }.joined(separator: "\n") + "\u{1B}[J")

        switch state.handle(terminal.readKey()) {
        case .keepGoing: continue
        case .cancelled: return nil
        case .confirmed(let selection): return selection
        }
    }
}

guard let selection = runPicker() else {
    print("Đã huỷ, không xoá gì.")
    exit(0)
}

// MARK: - Confirm

let chosen = selection.sorted().map { items[$0] }
let layout = Layout(columns: terminalSize().cols)
let hasCaution = chosen.contains { $0.group.safety == .caution }
var confirmLines = ["Sẽ dọn \(Style.bold)\(chosen.count) mục · ~\(formatBytes(total(chosen)))\(Style.reset)", ""]
let maxListed = 14
for item in chosen.prefix(maxListed) {
    let flag = item.group.safety == .caution ? "\(Style.yellow)⚠\(Style.reset)" : "\(Style.green)●\(Style.reset)"
    let size = rightAlign(formatBytes(item.sizeBytes), 9)
    confirmLines.append("\(flag) \(fit(item.title, layout.width - 18, pad: true)) \(size)")
}
if chosen.count > maxListed {
    confirmLines.append("\(Style.dim)… và \(chosen.count - maxListed) mục khác\(Style.reset)")
}
if hasCaution {
    confirmLines += ["", "\(Style.yellow)⚠ simulator bị erase mất app & dữ liệu test; runtime / DeviceSupport phải tải hoặc tạo lại.\(Style.reset)"]
}
box(title: "Xác nhận", lines: confirmLines, width: layout.width, color: hasCaution ? Style.yellow : Style.cyan)
    .forEach { print($0) }
writeOut("\(Style.bold)Xoá vĩnh viễn?\(Style.reset) \(Style.dim)[y/N]\(Style.reset) ")
guard let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased(), answer == "y" || answer == "yes" else {
    print("Đã huỷ, không xoá gì.")
    exit(0)
}

// MARK: - Execute

print("")
let freeBefore = volumeStats().available
let cleaner = Cleaner(pathGuard: PathGuard(roots: scanner.allowedRoots()), runner: runner)
var failures = 0
for (number, item) in chosen.enumerated() {
    let spinner = Spinner(showElapsed: true)
    spinner.start("\(progressBar(number, chosen.count, width: 16)) \(Style.dim)\(number + 1)/\(chosen.count)\(Style.reset)  "
        + "\(fit(item.title, 40)) \(Style.dim)\(formatBytes(item.sizeBytes))\(Style.reset)")
    let box = ResultBox()
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        box.result = cleaner.execute(item)
        done.signal()
    }
    done.wait()
    let seconds = spinner.stop()
    switch box.result {
    case .success, .none:
        print("  \(Style.green)✓\(Style.reset) \(fit(item.title, 48, pad: true)) \(rightAlign(formatBytes(item.sizeBytes), 9))  \(Style.dim)\(seconds)s\(Style.reset)")
    case .failure(let error):
        failures += 1
        print("  \(Style.red)✗\(Style.reset) \(fit(item.title, 48, pad: true)) \(Style.red)\(error.message)\(Style.reset)")
    }
}

final class ResultBox: @unchecked Sendable {
    var result: Result<Void, CleanError>?
}

let waitSpinner = Spinner(showElapsed: true)
waitSpinner.start("Chờ macOS giải phóng dung lượng \(Style.dim)(tối đa 2 phút)\(Style.reset)")
let freeAfter = waitUntilStable(sample: { volumeStats().available },
                                sleep: { Thread.sleep(forTimeInterval: $0) })
waitSpinner.stop()

let after = volumeStats()
let gained = freeAfter - freeBefore
let sign = gained >= 0 ? "+" : "-"
let summaryBarWidth = max(layout.width - 4 - visibleWidth(volumeName) - 2 - 6, 10)
var summary = [
    "\(Style.green)✓\(Style.reset) Đã dọn \(Style.bold)\(chosen.count - failures)\(Style.reset) mục"
        + (failures > 0 ? "   \(Style.red)✗ \(failures) lỗi — xem dòng ✗ ở trên\(Style.reset)" : ""),
    "Trống: \(formatBytes(freeBefore)) → \(Style.bold)\(formatBytes(freeAfter))\(Style.reset)  "
        + "\(Style.green)\(Style.bold)(\(sign)\(formatBytes(abs(gained))))\(Style.reset)",
    "\(Style.bold)\(volumeName)\(Style.reset)  \(usageBar(used: after.used, total: after.total, width: summaryBarWidth))  \(Style.bold)\(percent(after.used, after.total))\(Style.reset)",
]
if chosen.contains(where: { $0.group == .runtime }) {
    summary.append("\(Style.dim)Runtime xoá chạy nền; dung lượng trống có thể còn tăng thêm vài phút.\(Style.reset)")
}
print("")
box(title: "Kết quả", lines: summary, width: layout.width, color: failures == 0 ? Style.green : Style.yellow)
    .forEach { print($0) }
