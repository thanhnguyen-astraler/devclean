import Darwin
import DevcleanCore
import Foundation

// MARK: - Styles (disabled automatically when stdout is not a terminal)

enum Style {
    static var enabled = true

    private static func code(_ value: String) -> String { enabled ? "\u{1B}[\(value)m" : "" }
    static var reset: String { code("0") }
    static var bold: String { code("1") }
    static var dim: String { code("2") }
    static var green: String { code("32") }
    static var yellow: String { code("33") }
    static var red: String { code("31") }
    static var cyan: String { code("36") }
    static var gray: String { code("90") }
    static var cursorBackground: String { code("48;5;236") }
    static var safeBadge: String { code("30;42") }
    static var cautionBadge: String { code("30;43") }

    static func color(for safety: Safety) -> String { safety == .safe ? green : yellow }
    static func badge(for safety: Safety) -> String {
        safety == .safe ? "\(safeBadge) AN TOÀN \(reset)" : "\(cautionBadge) CẨN THẬN \(reset)"
    }
}

// MARK: - Output

func writeOut(_ text: String) {
    var text = text
    text.withUTF8 { buffer in
        var offset = 0
        while offset < buffer.count {
            let n = Darwin.write(STDOUT_FILENO, buffer.baseAddress! + offset, buffer.count - offset)
            if n <= 0 { break }
            offset += n
        }
    }
}

func terminalSize() -> (rows: Int, cols: Int) {
    var size = winsize()
    if ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0, size.ws_row > 0, size.ws_col > 0 {
        return (Int(size.ws_row), Int(size.ws_col))
    }
    return (40, 110)
}

// MARK: - Width-aware text

private let ansiPattern = try! NSRegularExpression(pattern: "\u{1B}\\[[0-9;]*m")

func stripANSI(_ text: String) -> String {
    ansiPattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
}

private func charWidth(_ character: Character) -> Int {
    guard let scalar = character.unicodeScalars.first else { return 0 }
    return scalar.properties.isEmojiPresentation ? 2 : 1
}

/// Columns a string occupies on screen (ANSI codes ignored, emoji counted as 2).
func visibleWidth(_ text: String) -> Int {
    stripANSI(text).reduce(0) { $0 + charWidth($1) }
}

/// Truncates plain text to `width` columns (adding …), padding with spaces when `pad`.
func fit(_ text: String, _ width: Int, pad: Bool = false) -> String {
    guard width > 0 else { return "" }
    let total = visibleWidth(text)
    var result = text
    var used = total
    if total > width {
        result = ""
        used = 0
        for character in text {
            let w = charWidth(character)
            if used + w > width - 1 { break }
            result.append(character)
            used += w
        }
        result += "…"
        used += 1
    }
    return pad && used < width ? result + String(repeating: " ", count: width - used) : result
}

/// Pads a styled string with spaces up to `width` visible columns.
func padStyled(_ text: String, _ width: Int) -> String {
    let w = visibleWidth(text)
    return w >= width ? text : text + String(repeating: " ", count: width - w)
}

func rightAlign(_ text: String, _ width: Int) -> String {
    let w = visibleWidth(text)
    return w >= width ? text : String(repeating: " ", count: width - w) + text
}

// MARK: - Bars and boxes

/// Proportional bar with eighth-block resolution, always exactly `width` columns.
func sizeBar(_ value: Int64, max maxValue: Int64, width: Int) -> String {
    guard maxValue > 0, value > 0 else { return String(repeating: " ", count: width) }
    let cells = Double(width) * min(Double(value) / Double(maxValue), 1)
    var full = Int(cells)
    var partial = Int(((cells - Double(full)) * 8).rounded())
    if partial == 8 { full += 1; partial = 0 }
    if full == 0 && partial == 0 { partial = 1 }  // never invisible
    let partials = ["", "▏", "▎", "▍", "▌", "▋", "▊", "▉"]
    let bar = String(repeating: "█", count: min(full, width)) + (full < width ? partials[partial] : "")
    return bar + String(repeating: " ", count: max(width - visibleWidth(bar), 0))
}

/// Disk usage bar: green < 75 %, yellow < 90 %, red above.
func usageBar(used: Int64, total: Int64, width: Int) -> String {
    guard total > 0 else { return "" }
    let fraction = Double(used) / Double(total)
    let filled = Int((Double(width) * fraction).rounded())
    let color = fraction < 0.75 ? Style.green : fraction < 0.9 ? Style.yellow : Style.red
    return color + String(repeating: "█", count: filled) + Style.reset
        + Style.gray + String(repeating: "░", count: max(width - filled, 0)) + Style.reset
}

/// Rounded box around `lines`, `width` columns wide, with `title` in the top border.
func box(title: String, lines: [String], width: Int, color: String = Style.cyan) -> [String] {
    let inner = width - 4
    let titlePart = "─ \(Style.bold)\(title)\(Style.reset)\(color) "
    let top = color + "╭" + titlePart + String(repeating: "─", count: max(width - 2 - visibleWidth(titlePart), 0)) + "╮" + Style.reset
    let body = lines.map { line in
        color + "│" + Style.reset + " " + padStyled(line, inner) + " " + color + "│" + Style.reset
    }
    let bottom = color + "╰" + String(repeating: "─", count: width - 2) + "╯" + Style.reset
    return [top] + body + [bottom]
}

// MARK: - Spinner (own thread, so it keeps moving while rm / simctl block)

final class Spinner: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""
    private var running = false
    private var startedAt = Date()
    private let finished = DispatchSemaphore(value: 0)
    private let frames = Array("⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏")
    private let showElapsed: Bool

    init(showElapsed: Bool = false) { self.showElapsed = showElapsed }

    func start(_ text: String) {
        lock.lock(); self.text = text; running = true; startedAt = Date(); lock.unlock()
        writeOut("\u{1B}[?25l")
        Thread.detachNewThread { [self] in
            var frame = 0
            while true {
                lock.lock()
                let active = running
                let line = text
                let elapsed = Int(Date().timeIntervalSince(startedAt))
                lock.unlock()
                guard active else { break }
                let suffix = showElapsed ? " \(Style.dim)\(elapsed)s\(Style.reset)" : ""
                writeOut("\r\u{1B}[2K\(Style.cyan)\(frames[frame % frames.count])\(Style.reset) \(line)\(suffix)")
                frame += 1
                Thread.sleep(forTimeInterval: 0.08)
            }
            finished.signal()
        }
    }

    func update(_ text: String) {
        lock.lock(); self.text = text; lock.unlock()
    }

    /// Stops, clears the line, and returns seconds since `start`.
    @discardableResult
    func stop() -> Int {
        lock.lock(); running = false; let elapsed = Int(Date().timeIntervalSince(startedAt)); lock.unlock()
        finished.wait()
        writeOut("\r\u{1B}[2K\u{1B}[?25h")
        return elapsed
    }
}

// MARK: - Raw keyboard input

/// Raw mode + alternate screen for the picker; `restore()` must run on every exit path.
final class RawTerminal {
    private var original = termios()
    private var active = false

    func enter() {
        tcgetattr(STDIN_FILENO, &original)
        var raw = original
        raw.c_lflag &= ~tcflag_t(ECHO | ICANON | ISIG | IEXTEN)
        raw.c_iflag &= ~tcflag_t(IXON | ICRNL)
        withUnsafeMutablePointer(to: &raw.c_cc) {
            $0.withMemoryRebound(to: cc_t.self, capacity: Int(NCCS)) { cc in
                cc[Int(VMIN)] = 1
                cc[Int(VTIME)] = 0
            }
        }
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
        writeOut("\u{1B}[?1049h\u{1B}[?25l")
        active = true
    }

    func restore() {
        guard active else { return }
        writeOut("\u{1B}[?25h\u{1B}[?1049l")
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &original)
        active = false
    }

    private func readByte(timeoutMs: Int32? = nil) -> UInt8? {
        if let timeoutMs {
            var fds = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            if poll(&fds, 1, timeoutMs) <= 0 { return nil }
        }
        var byte: UInt8 = 0
        return Darwin.read(STDIN_FILENO, &byte, 1) == 1 ? byte : nil
    }

    func readKey() -> Key {
        guard let byte = readByte() else { return .quit }
        switch byte {
        case 27:  // ESC alone = quit; ESC [ A/B/C/D/5~/6~ = arrows / page keys
            guard let second = readByte(timeoutMs: 40) else { return .quit }
            guard second == UInt8(ascii: "["), let third = readByte(timeoutMs: 40) else { return .other }
            switch third {
            case UInt8(ascii: "A"): return .up
            case UInt8(ascii: "B"): return .down
            case UInt8(ascii: "C"): return .right
            case UInt8(ascii: "D"): return .left
            case UInt8(ascii: "5"): _ = readByte(timeoutMs: 40); return .pageUp
            case UInt8(ascii: "6"): _ = readByte(timeoutMs: 40); return .pageDown
            default: return .other
            }
        case UInt8(ascii: "k"): return .up
        case UInt8(ascii: "j"): return .down
        case UInt8(ascii: "h"): return .left
        case UInt8(ascii: "l"): return .right
        case UInt8(ascii: " "): return .space
        case UInt8(ascii: "a"): return .toggleAll
        case UInt8(ascii: "s"): return .toggleSafe
        case 13, 10: return .enter
        case UInt8(ascii: "q"), 3: return .quit
        default: return .other
        }
    }
}
