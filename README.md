# devclean

Tool dọn ổ đĩa chạy trong terminal cho máy Mac làm iOS: quét lại ổ, liệt kê những cụm có thể xoá kèm số GB, cho bạn tick chọn rồi xoá và báo dung lượng thực sự lấy lại được. Lấy cảm hứng từ [Mole](https://github.com/tw93/mole), nhưng nhỏ gọn và chỉ tập trung vào rác của Xcode, Simulator và các agent build.

```
╭─ devclean ───────────────────────────────────────────────────────────────────────╮
│ Macintosh HD  █████████████████████████████████████████████░░░░░░░░░░░░░░░  70%  │
│ đã dùng 346.8 GB / 494.4 GB · trống 147.6 GB                                     │
│ có thể dọn  ● an toàn 27.8 GB   ● cẩn thận 90.5 GB   · chưa phân loại 198.2 GB   │
╰──────────────────────────────────────────────────────────────────────────────────╯
  ▾ AGENT-DD (2)                       15.5 GB  ████▍          AN TOÀN  ✔1 DerivedData…
  ⊘ my-app                              7.8 GB  ████▏         🔒 agent đang build
▌ ◉ my-app-feature                      7.7 GB  ████▏
  ▾ CACHE CÔNG CỤ & APP (6)            11.8 GB  ███▍           AN TOÀN  tự tải / tạo lại
  ○ Cache fast-ios-device-test          7.5 GB  ████
  ○ Cache SwiftPM                       3.0 GB  █▋
  ▸ SIMULATOR (10)                     42.2 GB  ████████████   CẨN THẬN  erase: mất app…
────────────────────────────────────────────────────────────────────────────────────
✔ 1 mục · 7.7 GB   →   trống sau khi dọn ≈ 155.3 GB
↑↓ chọn  ␣ tick  ←→ thu/mở  s an toàn  a tất cả  ⏎ dọn  q thoát
```

## Yêu cầu

- macOS 14 trở lên
- Xcode (đã có Swift 6 và `xcrun simctl`)

## Cài đặt

```bash
git clone https://github.com/thanhnguyen-astraler/devclean.git
cd devclean
swift build -c release
mkdir -p ~/.local/bin && cp .build/release/devclean ~/.local/bin/
```

Nếu `~/.local/bin` chưa nằm trong `PATH`, thêm dòng này vào `~/.zshrc` rồi mở terminal mới:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

Kiểm tra: `devclean --help`.

**Cập nhật:** `git pull && swift build -c release && cp .build/release/devclean ~/.local/bin/`
**Gỡ:** `rm ~/.local/bin/devclean` (và `~/.config/devclean` nếu có).

## Sử dụng

```bash
devclean            # quét → chọn → xác nhận → xoá → báo dung lượng lấy lại
devclean --dry-run  # chỉ quét và liệt kê, không xoá gì (viết tắt: -n)
devclean --help
```

### Các bước

1. Chạy `devclean`. Tool quét ổ đĩa (thường 10–20 giây, có thanh tiến độ) rồi hiện khung dung lượng ổ đĩa và danh sách theo nhóm; mỗi mục có số GB và thanh độ lớn.
2. Chọn mục cần xoá:

   | Phím | Tác dụng |
   |---|---|
   | `↑` `↓` / `k` `j` | Di chuyển |
   | `←` `→` / `h` `l` | Thu gọn / mở nhóm (nhóm Simulator thu gọn sẵn) |
   | `PgUp` `PgDn` | Nhảy 10 dòng |
   | `space` | Tick / bỏ tick mục; đứng trên **tiêu đề nhóm** thì tick cả nhóm |
   | `s` | Tick / bỏ tick **tất cả mục an toàn** (cách nhanh nhất) |
   | `a` | Tick / bỏ tick tất cả |
   | `enter` | Xác nhận |
   | `q` / `Esc` | Thoát, không xoá gì |

   Chân trang luôn hiện số mục đã chọn và **dung lượng trống dự kiến sau khi dọn**.

3. Tool hiện khung **Xác nhận** liệt kê mục đã chọn và hỏi `Xoá vĩnh viễn? [y/N]`. Gõ `y` để xoá, gõ gì khác là huỷ.
4. Tool xoá từng mục (spinner + thanh tiến độ tổng, `✓` / `✗` kèm thời gian), chờ macOS giải phóng dung lượng (tối đa 2 phút), rồi in khung **Kết quả**: số mục đã dọn, `Trống: trước → sau (+GB)` và thanh dung lượng mới.

**Dọn nhanh hằng ngày:** `devclean` → `s` → `enter` → `y`.

### Đọc danh sách

- **Màu xanh — an toàn:** chỉ là cache, xoá xong lần sau tự tạo lại (build đầu chậm hơn, package tải lại).
- **Màu vàng — cẩn thận:** mất trạng thái hoặc phải chờ tạo lại. Phím `s` không tick các mục này.
- `◉` đã tick · `○` chưa tick · `⊘` / `🔒` **khoá:** đang được agent build dùng (hoạt động trong 1 giờ qua) — không chọn được.
- `⚠ vừa build N phút trước`: cache bạn vừa dùng — vẫn tick tay được, nhưng `s` bỏ qua.
- **Phần còn lại (chưa phân loại):** dung lượng đã dùng trừ các mục trong danh sách. Nếu số này tăng vọt, có thứ mới đang phình — xem bằng `/usr/bin/du -xhd1 ~ /private/tmp`.
- Số GB lúc quét là **ước tính** (APFS clone có thể bị đếm trùng); số thật là dòng `Trống: trước → sau` cuối cùng.

## Những gì được quét

| Nhóm | Mức | Gồm | Xoá bằng |
|---|---|---|---|
| DerivedData trong scratchpad của Claude | an toàn | Thư mục DerivedData mà các phiên Claude Code tạo trong `/private/tmp/claude-<uid>/s/<phiên>/scratchpad`. Ảnh chụp, evidence, `.xcresult`, log **không** bị xoá | `rm -rf` |
| agent-dd | an toàn | `~/Library/Developer/agent-dd/*` | `rm -rf` |
| Cache build Xcode | an toàn | `~/Library/Developer/Xcode/DerivedData/*`, `XcodeBuildMCP/workspaces/*`, và mọi thư mục DerivedData khác nằm ngay dưới `~/Library/Developer` (ví dụ do tool test tạo bằng `-derivedDataPath`) | `rm -rf` |
| Cache công cụ & ứng dụng | an toàn | SwiftPM, CocoaPods specs (`~/.cocoapods/repos`), npm (`~/.npm/_cacache`), fast-ios-device-test, Chrome, Homebrew, bản cập nhật Orca/Slack còn sót, Thùng rác | `rm -rf` |
| Tuỳ chỉnh | an toàn | Đường dẫn bạn tự thêm (xem bên dưới) | `rm -rf` |
| Simulator | cẩn thận | Từng máy ảo — erase làm mất app và dữ liệu test, máy ảo vẫn còn | `xcrun simctl erase` (tự tắt trước nếu đang bật) |
| Runtime iOS Simulator | cẩn thận | Từng runtime, kèm số máy ảo đang dùng nó | `xcrun simctl runtime delete` |
| iOS DeviceSupport | cẩn thận | Symbol của từng máy thật / bản iOS — Xcode tạo lại (vài phút) khi cắm lại máy | `rm -rf` |

Các mục nhỏ hơn 1 MB (và simulator dưới 100 MB) được ẩn.

## Thêm thư mục riêng

Tạo file `~/.config/devclean/paths`, mỗi dòng một đường dẫn:

```text
# dòng bắt đầu bằng # là ghi chú
~/Library/Caches/com.example.someapp
~/Projects/old-build-output
```

Các thư mục này hiện trong nhóm **Tuỳ chỉnh**.

## An toàn

- Không mục nào được tick sẵn; luôn hỏi `y/N` trước khi xoá. Xoá là **vĩnh viễn**, không qua Thùng rác.
- Chỉ xoá bên trong các thư mục gốc đã khai báo (`~/Library/Developer`, `~/Library/Caches`, `~/.cocoapods`, `~/.npm`, `~/.Trash`, scratchpad của Claude, thư mục cha của đường dẫn tuỳ chỉnh). Không đi theo symlink; xoá một symlink chỉ xoá link.
- Không bao giờ đụng `~/.npm/_npx` (các MCP server chạy từ đó).
- Simulator và runtime chỉ được xử lý qua `xcrun simctl`. Không bao giờ dùng `sudo`.
- Một mục lỗi (ví dụ Chrome đang ghi lại cache) không chặn các mục còn lại.

## Câu hỏi thường gặp

**Đọc Thùng rác báo lỗi quyền?** Cấp *Full Disk Access* cho app terminal trong System Settings → Privacy & Security; không cấp thì tool chỉ bỏ qua Thùng rác.

**Xoá runtime xong dung lượng chưa tăng ngay?** `simctl runtime delete` chạy nền; dung lượng trống còn tăng thêm vài phút.

**Chạy trong script / CI được không?** Chế độ chọn cần terminal thật. Không có terminal, tool chỉ in danh sách và thoát với mã 1; dùng `--dry-run` để lấy báo cáo.

## Phát triển

```bash
swift test                  # 24 unit test: quét, PathGuard, simctl, xoá, phím chọn & thu/mở nhóm
swift build -c release
```

- `Sources/DevcleanCore` — logic có test: `CacheScanner` (quét), `PathGuard` (chặn xoá ngoài vùng cho phép), `Cleaner` (xoá, simctl), `SelectionState` (phím chọn).
- `Sources/devclean` — terminal raw-mode và luồng chính.
