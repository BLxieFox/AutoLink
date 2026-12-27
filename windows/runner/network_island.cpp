#include "network_island.h"

#include <windows.h>
#include <gdiplus.h>
#include <algorithm>
#include <chrono>
#include <cmath>
#include <ctime>
#include <optional>
#include <vector>

namespace {
using namespace Gdiplus;
using Clock = std::chrono::steady_clock;
constexpr wchar_t kClassName[] = L"AutoLink.NetworkIsland";
constexpr UINT_PTR kFrame = 1, kRefresh = 2, kDwell = 3;
enum class Mode { hidden, pinned, lost, compact, restored, preview, game, daily };

int64_t NowMs() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(
      std::chrono::system_clock::now().time_since_epoch()).count();
}

std::wstring TimeOfDay(int64_t ms) {
  const time_t seconds = static_cast<time_t>(ms / 1000);
  tm local{};
  localtime_s(&local, &seconds);
  wchar_t value[32]{};
  swprintf_s(value, L"%02d:%02d:%02d",
             local.tm_hour, local.tm_min, local.tm_sec);
  return value;
}

std::wstring Elapsed(int64_t sec) {
  const auto hours = sec / 3600;
  const int minutes = static_cast<int>((sec / 60) % 60);
  const int seconds = static_cast<int>(sec % 60);
  wchar_t value[32]{};
  swprintf_s(value, L"%02d:%02d", minutes, seconds);
  return (hours ? std::to_wstring(hours) + L":" : L"") + value;
}

uint64_t Ticks(FILETIME t) {
  return (static_cast<uint64_t>(t.dwHighDateTime) << 32) | t.dwLowDateTime;
}

struct Metric {
  std::wstring text;
  float width;
  DWORD color;
};

void RoundRect(GraphicsPath& path, float x, float y, float w, float h, float r) {
  if (r <= 0) {
    path.AddRectangle(RectF(x, y, w, h));
    return;
  }
  const float d = 2 * std::min({r, w / 2, h / 2});
  path.AddArc(x, y, d, d, 180.0f, 90.0f);
  path.AddArc(x + w - d, y, d, d, 270.0f, 90.0f);
  path.AddArc(x + w - d, y + h - d, d, d, 0.0f, 90.0f);
  path.AddArc(x, y + h - d, d, d, 90.0f, 90.0f);
  path.CloseFigure();
}

Color Tint(DWORD rgb, float opacity) {
  return Color((static_cast<DWORD>(255 * std::clamp(opacity, 0.f, 1.f)) << 24) | rgb);
}

void Label(Graphics& g, const std::wstring& text, RectF rect, float size,
           Color color, bool bold = false, bool centered = false) {
  const int weight = bold ? FontStyleBold : FontStyleRegular;
  Font nominal(L"Microsoft YaHei UI", size, weight, UnitPixel);
  SolidBrush brush(color);
  StringFormat fmt;
  fmt.SetAlignment(centered ? StringAlignmentCenter : StringAlignmentNear);
  fmt.SetLineAlignment(StringAlignmentCenter);
  fmt.SetTrimming(StringTrimmingEllipsisCharacter);
  fmt.SetFormatFlags(StringFormatFlagsNoWrap);
  RectF bounds;
  g.MeasureString(text.c_str(), -1, &nominal, PointF(0, 0), &bounds);
  const float fit = std::min({1.f, rect.Width / std::max(1.f, bounds.Width),
                              rect.Height / std::max(1.f, bounds.Height)});
  if (fit >= .99f) {
    g.DrawString(text.c_str(), -1, &nominal, rect, &fmt, &brush);
  } else {
    Font smaller(L"Microsoft YaHei UI", std::max(7.f, size * fit), weight, UnitPixel);
    g.DrawString(text.c_str(), -1, &smaller, rect, &fmt, &brush);
  }
}

void ModeGlyph(Graphics& g, float x, float y, bool game, Color color, float scale) {
  const auto saved = g.Save();
  g.TranslateTransform(x, y);
  g.ScaleTransform(scale, scale);
  SolidBrush halo(Color(static_cast<BYTE>(color.GetA() / 6), color.GetR(), color.GetG(), color.GetB()));
  g.FillEllipse(&halo, -17.f, -17.f, 34.f, 34.f);
  Pen pen(color, 1.7f);
  pen.SetStartCap(LineCapRound);
  pen.SetEndCap(LineCapRound);
  if (game) {
    GraphicsPath pad;
    pad.AddBezier(-5.f,-6.f, -9.f,-6.f, -10.f,1.f, -10.f,5.f);
    pad.AddBezier(-10.f,5.f, -10.f,9.f, -7.f,9.f, -4.f,4.f);
    pad.AddLine(-4.f,4.f, 4.f,4.f);
    pad.AddBezier(4.f,4.f, 7.f,9.f, 10.f,9.f, 10.f,5.f);
    pad.AddBezier(10.f,5.f, 10.f,1.f, 9.f,-6.f, 5.f,-6.f);
    pad.CloseFigure();
    g.DrawPath(&pen, &pad);
    g.DrawLine(&pen,-6.5f,-1.f,-2.5f,-1.f);
    g.DrawLine(&pen,-4.5f,-3.f,-4.5f,1.f);
    SolidBrush buttons(color);
    g.FillEllipse(&buttons, 2.f,-1.f,2.4f,2.4f);
    g.FillEllipse(&buttons, 5.f,-3.5f,2.4f,2.4f);
  } else {
    GraphicsPath shield;
    shield.AddLine(0.f,-10.f,8.f,-6.f);
    shield.AddBezier(8.f,-6.f,8.f,3.f,7.f,6.f,0.f,10.f);
    shield.AddBezier(0.f,10.f,-7.f,6.f,-8.f,3.f,-8.f,-6.f);
    shield.CloseFigure();
    g.DrawPath(&pen, &shield);
    g.DrawLine(&pen,-4.f,0.f,-1.f,3.f);
    g.DrawLine(&pen,-1.f,3.f,4.f,-3.f);
  }
  g.Restore(saved);
}

void Signal(Graphics& g, float x, float y, bool online, float alpha, float scale,
            const IslandStyle& style) {
  const auto saved = g.Save();
  g.TranslateTransform(x, y);
  g.ScaleTransform(scale, scale);
  const DWORD accent = online ? style.accent : style.warning;
  SolidBrush halo(Tint(accent, .15f * alpha)), dot(Tint(accent, alpha));
  g.FillEllipse(&halo, -21.f, -21.f, 42.f, 42.f);
  Pen pen(Tint(accent, alpha), 2.3f);
  pen.SetStartCap(LineCapRound);
  pen.SetEndCap(LineCapRound);
  for (float r : {8.f, 14.f}) {
    g.DrawArc(&pen, -r, 6.f - r, r * 2, r * 2, 225.f, 90.f);
  }
  g.FillEllipse(&dot, -2.f, 4.f, 4.f, 4.f);
  if (!online) {
    Pen gap(Tint(style.background, alpha), 5.f);
    g.DrawLine(&gap, -10.f, -10.f, 10.f, 10.f);
    g.DrawLine(&pen, -10.f, -10.f, 10.f, 10.f);
  }
  g.Restore(saved);
}
}  // namespace

struct NetworkIsland::State {
  HWND window = nullptr;
  ULONG_PTR graphics = 0;
  IslandOptions config;
  std::optional<IslandStyle> preview_style;
  std::optional<Mode> pending_mode;
  Mode mode = Mode::hidden, previous = Mode::hidden;
  Clock::time_point started{};
  float width = 42, height = 12, opacity = 0;
  float from_width = 42, from_height = 12, from_opacity = 0;
  int64_t since = 0, duration = 0;
  uint64_t last_idle = 0, last_total = 0;
  std::wstring cpu = L"—", memory = L"—", down = L"—", up = L"—";
  std::vector<Metric> metrics;

  ~State() {
    if (window) DestroyWindow(window);
    if (graphics) GdiplusShutdown(graphics);
  }

  bool Has(const char* field) const { return config.fields.count(field) != 0; }
  Mode Idle() const { return config.pinned ? Mode::pinned : Mode::hidden; }

  void Sample() {
    if (!config.pinned) return;
    FILETIME idle{}, kernel{}, user{};
    if (!Has("cpu")) last_total = 0;
    if (Has("cpu") && GetSystemTimes(&idle, &kernel, &user)) {
      const auto total = Ticks(kernel) + Ticks(user);
      if (last_total && total > last_total) {
        const auto percent = 100 - std::min<uint64_t>(100,
            (Ticks(idle) - last_idle) * 100 / (total - last_total));
        cpu = std::to_wstring(percent) + L"%";
      }
      last_total = total;
      last_idle = Ticks(idle);
    }
    MEMORYSTATUSEX usage{};
    usage.dwLength = sizeof(usage);
    if (Has("memory") && GlobalMemoryStatusEx(&usage)) {
      memory = std::to_wstring(usage.dwMemoryLoad) + L"%";
    }
  }

  void Metrics() {
    metrics.clear();
    if (Has("text")) {
      float w = 12;
      for (const auto ch : config.text) w += ch < 128 ? 8.5f : 14.f;
      metrics.push_back({config.text, std::clamp(w, 38.f, 202.f), 0});
    }
    if (Has("clock")) metrics.push_back({TimeOfDay(NowMs()), 74, 0});
    if (Has("cpu")) metrics.push_back({L"CPU " + cpu, 79, 0xFFCD77});
    if (Has("memory")) metrics.push_back({L"内存 " + memory, 78, 0xB9A5FF});
    if (Has("download")) metrics.push_back({L"↓ " + down, 122, 0x6DE8BB});
    if (Has("upload")) metrics.push_back({L"↑ " + up, 122, 0x85C5FF});
    if (metrics.empty()) metrics.push_back({L"AutoLink", 80, 0});
  }

  float PinnedWidth() const {
    float result = 24;
    for (const auto& item : metrics) result += item.width + 7;
    return result;
  }

  const IslandStyle& Style() const {
    return preview_style ? *preview_style : config.style;
  }

  SizeF SizeFor(Mode value) const {
    const auto& style = Style();
    SizeF size;
    switch (value) {
      case Mode::hidden: return {42, 12};
      case Mode::pinned: size = SizeF(PinnedWidth(), 37); break;
      case Mode::compact: size = SizeF(188, 38); break;
      case Mode::game:
      case Mode::daily: size = SizeF(236, 54); break;
      default: size = SizeF(322, 78); break;
    }
    return {size.Width * style.width / 100.f, size.Height * style.height / 100.f};
  }

  void Content(Graphics& g, Mode value, float alpha, float slide) const {
    if (value == Mode::hidden || alpha <= 0) return;
    const auto saved = g.Save();
    const auto size = SizeFor(value);
    const auto& style = Style();
    const float sx = style.width / 100.f, sy = style.height / 100.f;
    const float icon = std::min(sx, sy);
    const auto white = Tint(style.foreground, alpha);
    const auto secondary = Tint(style.foreground, alpha * .74f);
    g.TranslateTransform((width - size.Width) / 2, (height - size.Height) / 2 + slide);
    // Scale the layout, not the glyphs. Preserve text proportions even with
    // very different width and height settings.
    auto label = [&](const std::wstring& text, float x, float y, float w, float h,
                     float pt, Color color, bool bold = false, bool center = false) {
      Label(g, text, RectF(x*sx, y*sy, w*sx, h*sy), pt*style.font/13.f,
            color, bold || style.bold, center);
    };
    if (value == Mode::pinned) {
      float x = 15.5f;
      for (const auto& item : metrics) {
        if (x > 16) {
          Pen rule(Tint(style.foreground, alpha * .18f), 1.f);
          g.DrawLine(&rule, (x-3.5f)*sx, 12*sy, (x-3.5f)*sx, 25*sy);
        }
        const auto ink = style.colorful && item.color ? Tint(item.color, alpha) : white;
        label(item.text, x, 0, item.width, 37, 13, ink, false, true);
        x += item.width + 7;
      }
    } else if (value == Mode::game || value == Mode::daily) {
      const bool game = value == Mode::game;
      const auto color = Tint(style.accent, alpha);
      ModeGlyph(g, 29*sx, 27*sy, game, color, icon);
      label(L"已切换至", 56, 0, 69, 54, 13, secondary);
      label(game ? L"游戏模式" : L"日常模式", 123, 0, 96, 54, 16, white, true, true);
    } else {
      const bool ok = value == Mode::restored;
      const auto elapsed = Elapsed(ok ? duration : std::max<int64_t>(0, (NowMs() - since) / 1000));
      const auto color = Tint(ok ? style.accent : style.warning, alpha);
      if (value == Mode::compact) {
        Signal(g, 22*sx, 19*sy, false, alpha, .65f*icon, style);
        label(L"已断网", 43, 0, 54, 38, 13, white, true);
        label(elapsed, 94, 0, 84, 38, 14, color, true, true);
      } else {
        Signal(g, 40*sx, 39*sy, ok, alpha, (.85f + .15f*alpha)*icon, style);
        label(ok ? L"网络已恢复" : value == Mode::preview ? L"断网预警 · 预览" : L"网络已断开",
              73, 12, 141, 29, 16, white, true);
        label(L"断网于 " + TimeOfDay(since), 73, 40, 135, 23, 12.5f, secondary);
        label(elapsed, 205, 10, 106, 36, elapsed.size() > 5 ? 17.f : 22.f, color, true, true);
        label(ok ? L"断网时长" : L"已持续", 205, 42, 106, 21, 11.5f, secondary, false, true);
      }
    }
    g.Restore(saved);
  }

  bool Draw(float mix) {
    MONITORINFO monitor{};
    monitor.cbSize = sizeof(monitor);
    if (!GetMonitorInfoW(MonitorFromPoint(POINT{}, MONITOR_DEFAULTTOPRIMARY), &monitor)) return false;
    const auto& style = Style();
    const RECT area = monitor.rcWork;
    const int available = area.right - area.left;
    const float dpi = static_cast<float>(GetDpiForWindow(window)) / 96.f;
    const int vertical = area.bottom - area.top;
    const float scale = std::min({dpi, static_cast<float>(available - 8) / (width + 16),
                                   static_cast<float>(vertical - 8) / (height + 16)});
    const int w = static_cast<int>(std::ceil((width + 16) * scale));
    const int h = static_cast<int>(std::ceil((height + 16) * scale));
    if (w <= 0 || h <= 0) return false;
    BITMAPINFO info{};
    info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth = w;
    info.bmiHeader.biHeight = -h;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    HDC dc = CreateCompatibleDC(nullptr);
    if (!dc) return false;
    void* pixels = nullptr;
    HBITMAP bitmap = CreateDIBSection(dc, &info, DIB_RGB_COLORS, &pixels, nullptr, 0);
    if (!bitmap) {
      DeleteDC(dc);
      return false;
    }
    {
      Bitmap buffer(w, h, 4 * w, PixelFormat32bppPARGB, static_cast<BYTE*>(pixels));
      Graphics g(&buffer);
      g.Clear(Color(0, 0, 0, 0));
      g.SetSmoothingMode(SmoothingModeAntiAlias);
      g.SetTextRenderingHint(TextRenderingHintAntiAliasGridFit);
      g.ScaleTransform(scale, scale);
      g.TranslateTransform(8.f, 6.f);
      const float radius = std::min(static_cast<float>(style.radius), height / 2);
      const float background = style.opacity / 100.f;
      for (int i = 1; style.shadow && i <= 5; ++i) {
        const float b = static_cast<float>(i);
        GraphicsPath edge;
        RoundRect(edge, -b, 2 - b, width + 2 * b, height + 2 * b, radius + b);
        SolidBrush shadow(Tint(0, .04f * background));
        g.FillPath(&shadow, &edge);
      }
      GraphicsPath pill;
      RoundRect(pill, 0, 0, width, height, radius);
      SolidBrush fill(Tint(style.background, background));
      g.FillPath(&fill, &pill);
      Pen rim(Tint(style.foreground, .16f * background), .85f);
      g.DrawPath(&rim, &pill);
      g.SetClip(&pill);
      Content(g, previous, std::max(0.f, 1 - mix * 2.5f), -mix * 8);
      Content(g, mode, std::clamp((mix - .24f) * 1.6f, 0.f, 1.f), (1 - mix) * 8);
    }
    auto old = SelectObject(dc, bitmap);
    const int margin = std::max(0, std::min({static_cast<int>(6 * scale),
        (available - w) / 2, (vertical - h) / 2}));
    const int left = margin + MulDiv(available - w - 2 * margin, style.x, 100);
    const int top = margin + MulDiv(vertical - h - 2 * margin, style.y, 100);
    const int lift = static_cast<int>((style.y - 50) * .28f * (1 - opacity) * scale);
    POINT origin{}, destination{area.left + left, area.top + std::clamp(top + lift, 0, vertical - h)};
    SIZE size{w, h};
    BLENDFUNCTION blend{AC_SRC_OVER, 0, static_cast<BYTE>(255 * opacity), AC_SRC_ALPHA};
    const bool success = UpdateLayeredWindow(window, nullptr, &destination, &size,
        dc, &origin, 0, &blend, ULW_ALPHA) != FALSE;
    SelectObject(dc, old);
    DeleteObject(bitmap);
    DeleteDC(dc);
    return success;
  }

  static LRESULT CALLBACK Proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_NCCREATE) {
      SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(
          reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams));
    }
    auto* state = reinterpret_cast<State*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (msg == WM_NCHITTEST) return HTTRANSPARENT;
    if (msg == WM_MOUSEACTIVATE) return MA_NOACTIVATE;
    if (state && state->window) {
      if (msg == WM_TIMER) {
        if (wp == kFrame) state->Frame();
        if (wp == kRefresh) {
          state->Sample();
          state->Metrics();
          state->Frame();
        }
        if (wp == kDwell) {
          if (state->mode == Mode::lost) {
            state->Show(Mode::compact);
          } else {
            const auto next = state->pending_mode.value_or(state->Idle());
            state->pending_mode.reset();
            state->Show(next);
          }
        }
        return 0;
      }
      if (msg == WM_DISPLAYCHANGE || msg == WM_DPICHANGED) {
        PostMessageW(hwnd, WM_TIMER, kRefresh, 0);
        return 0;
      }
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
  }

  bool Open() {
    if (window) return true;
    GdiplusStartupInput input;
    if (!graphics && GdiplusStartup(&graphics, &input, nullptr) != Ok) return false;
    WNDCLASSW cls{};
    cls.lpfnWndProc = Proc;
    cls.hInstance = GetModuleHandleW(nullptr);
    cls.lpszClassName = kClassName;
    if (!RegisterClassW(&cls) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) return false;
    window = CreateWindowExW(WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TRANSPARENT |
        WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW, kClassName, L"", WS_POPUP,
        0, 0, 1, 1, nullptr, nullptr, cls.hInstance, this);
    return window != nullptr;
  }

  bool Frame() {
    const float seconds = std::chrono::duration<float>(Clock::now() - started).count();
    const bool done = seconds >= .55f;
    // A damped spring starts with zero velocity and gently overshoots once.
    // Interpolate from the current bounds, including interrupted transitions.
    const float spring = done ? 1.f : 1 - std::exp(-13.f * seconds) *
        (std::cos(17.f * seconds) + (13.f / 17.f) * std::sin(17.f * seconds));
    const auto target = SizeFor(mode);
    width = std::max(24.f, from_width + (target.Width - from_width) * spring);
    height = std::max(8.f, from_height + (target.Height - from_height) * spring);
    const float visible = mode == Mode::hidden ? 0.f : 1.f;
    const float mix = std::min(1.f, seconds / .26f);
    opacity = from_opacity + (visible - from_opacity) * mix;
    if (done) {
      KillTimer(window, kFrame);
      previous = mode;
      if (mode == Mode::hidden) {
        DestroyWindow(window);
        window = nullptr;
        return true;
      }
    }
    return Draw(mix);
  }

  bool Show(Mode next, std::optional<IslandStyle> preview = std::nullopt) {
    preview_style = preview;
    if (!window && next == Mode::hidden) return true;
    if (!Open()) return false;
    KillTimer(window, kDwell);
    KillTimer(window, kRefresh);
    previous = mode;
    mode = next;
    from_width = width;
    from_height = height;
    from_opacity = opacity;
    BOOL animate = TRUE;
    SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &animate, 0);
    started = Clock::now();
    const bool moving = previous != mode || width != SizeFor(mode).Width || height != SizeFor(mode).Height;
    if (!config.animations || !animate || !moving || !SetTimer(window, kFrame, USER_TIMER_MINIMUM, nullptr)) {
      started -= std::chrono::seconds(1);
    }
    if (!Frame()) return false;
    if (next != Mode::hidden) ShowWindow(window, SW_SHOWNOACTIVATE);
    if (next == Mode::lost || next == Mode::compact || next == Mode::preview ||
        (next == Mode::pinned && (Has("clock") || Has("cpu") || Has("memory")))) {
      SetTimer(window, kRefresh, 1000, nullptr);
    }
    if (preview || next == Mode::preview || next == Mode::restored || next == Mode::lost ||
        next == Mode::game || next == Mode::daily) {
      SetTimer(window, kDwell, next == Mode::lost ? 4600 : Style().seconds * 1000, nullptr);
    }
    return true;
  }
};

NetworkIsland::NetworkIsland() : state_(std::make_unique<State>()) {}
NetworkIsland::~NetworkIsland() = default;

bool NetworkIsland::Configure(const IslandOptions& options) {
  auto& s = *state_;
  const auto old_since = s.config.since;
  s.config = options;
  if (!options.mode_alerts) s.pending_mode.reset();
  s.Sample();
  s.Metrics();
  if (options.alerts && options.since > 0) {
    s.since = options.since;
    if (old_since == s.since && (s.mode == Mode::lost || s.mode == Mode::compact)) {
      // Adjust the current alert without restarting the elapsed timer.
      return s.Show(s.mode);
    }
    return s.Show(Mode::lost);
  }
  if (options.alerts && options.duration >= 0 && old_since > 0) {
    s.duration = options.duration;
    return s.Show(Mode::restored);
  }
  const auto next = s.pending_mode.value_or(s.Idle());
  s.pending_mode.reset();
  return s.Show(next);
}

bool NetworkIsland::NotifyMode(bool game) {
  auto& s = *state_;
  if (!s.config.mode_alerts) return true;
  const auto next = game ? Mode::game : Mode::daily;
  // An outage owns the island until recovery has finished. Keep only the last switch.
  if (s.config.since > 0 || s.mode == Mode::restored) {
    s.pending_mode = next;
    return true;
  }
  return s.Show(next);
}

bool NetworkIsland::PreviewStyle(const IslandStyle& style, const std::string& sample) {
  auto& s = *state_;
  if (s.config.since > 0 || s.mode == Mode::restored) return false;
  if (sample == "pinned") return s.Show(Mode::pinned, style);
  if (sample == "game") return s.Show(Mode::game, style);
  s.since = NowMs();
  return s.Show(Mode::preview, style);
}

bool NetworkIsland::Preview() {
  if (state_->config.since || state_->mode == Mode::restored) return false;
  state_->since = NowMs();
  return state_->Show(Mode::preview);
}

void NetworkIsland::Traffic(const std::wstring& down, const std::wstring& up) {
  auto& s = *state_;
  if (!s.config.pinned || (s.down == down && s.up == up)) return;
  s.down = down;
  s.up = up;
  s.Metrics();
  if (s.mode == Mode::pinned) s.Frame();
}
