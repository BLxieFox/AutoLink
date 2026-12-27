#include "network_island.h"

#include <windows.h>
#include <gdiplus.h>
#include <sapi.h>
#pragma warning(push)
// This SDK's sphelper.h calls GetVersionExW in an unrelated inline helper.
#pragma warning(disable : 4996)
#include <sphelper.h>
#pragma warning(pop)

#include <algorithm>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <deque>
#include <mutex>
#include <thread>
#include <vector>

namespace {
using namespace Gdiplus;
using Clock = std::chrono::steady_clock;
constexpr wchar_t kClassName[] = L"AutoLink.NetworkIsland";
constexpr UINT_PTR kFrame = 1, kRefresh = 2, kDwell = 3;
enum class Mode { hidden, pinned, lost, compact, restored, preview };

int64_t NowMs() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(
      std::chrono::system_clock::now().time_since_epoch()).count();
}

std::wstring TimeOfDay(int64_t ms, bool spoken = false) {
  const time_t seconds = static_cast<time_t>(ms / 1000);
  tm local{};
  localtime_s(&local, &seconds);
  wchar_t value[32]{};
  swprintf_s(value, spoken ? L"%d点%d分%d秒" : L"%02d:%02d:%02d",
             local.tm_hour, local.tm_min, local.tm_sec);
  return value;
}

std::wstring Elapsed(int64_t sec, bool spoken = false) {
  const auto hours = sec / 3600;
  const int minutes = static_cast<int>((sec / 60) % 60);
  const int seconds = static_cast<int>(sec % 60);
  if (spoken) {
    std::wstring result;
    if (hours) result += std::to_wstring(hours) + L"小时";
    if (minutes) result += std::to_wstring(minutes) + L"分";
    return result + std::to_wstring(seconds) + L"秒";
  }
  wchar_t value[32]{};
  swprintf_s(value, L"%02d:%02d", minutes, seconds);
  return (hours ? std::to_wstring(hours) + L":" : L"") + value;
}

// The speech engine can take a while to load. Keep it off the platform thread
// and release it as soon as the last queued announcement has finished.
class Announcer {
 public:
  ~Announcer() {
    if (!worker_.joinable()) return;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      stop_ = true;
    }
    wake_.notify_one();
    worker_.join();
  }
  void Say(std::wstring text) {
    if (!worker_.joinable()) worker_ = std::thread([this] { Run(); });
    {
      std::lock_guard<std::mutex> lock(mutex_);
      if (queue_.size() >= 2) queue_.clear();
      queue_.push_back(std::move(text));
    }
    wake_.notify_one();
  }
  void Cancel() {
    std::lock_guard<std::mutex> lock(mutex_);
    queue_.clear();
    ++generation_;
  }

 private:
  void Run() {
    if (FAILED(CoInitializeEx(nullptr, COINIT_MULTITHREADED))) return;
    std::unique_lock<std::mutex> lock(mutex_);
    while (true) {
      wake_.wait(lock, [this] { return stop_ || !queue_.empty(); });
      if (stop_) break;
      auto text = std::move(queue_.front());
      queue_.pop_front();
      const auto generation = generation_;
      lock.unlock();
      ISpVoice* voice = nullptr;
      if (SUCCEEDED(CoCreateInstance(CLSID_SpVoice, nullptr, CLSCTX_INPROC_SERVER,
                                     IID_PPV_ARGS(&voice)))) {
        ISpObjectToken* token = nullptr;
        if (SUCCEEDED(SpFindBestToken(SPCAT_VOICES, L"Language=804", nullptr, &token))) {
          voice->SetVoice(token);
          token->Release();
        }
        lock.lock();
        const bool play = !stop_ && generation == generation_;
        lock.unlock();
        if (play && SUCCEEDED(voice->Speak(text.c_str(), SPF_ASYNC | SPF_IS_NOT_XML, nullptr))) {
          while (voice->WaitUntilDone(50) == S_FALSE) {
            std::lock_guard<std::mutex> guard(mutex_);
            if (stop_ || generation != generation_) {
              voice->Speak(nullptr, SPF_ASYNC | SPF_PURGEBEFORESPEAK, nullptr);
              break;
            }
          }
        }
        voice->Release();
      }
      lock.lock();
    }
    CoUninitialize();
  }
  std::thread worker_;
  std::mutex mutex_;
  std::condition_variable wake_;
  bool stop_ = false;
  unsigned generation_ = 0;
  std::deque<std::wstring> queue_;
};

uint64_t Ticks(FILETIME t) {
  return (static_cast<uint64_t>(t.dwHighDateTime) << 32) | t.dwLowDateTime;
}

struct Metric {
  std::wstring text;
  float width;
  DWORD color;
};

void RoundRect(GraphicsPath& path, float x, float y, float w, float h, float r) {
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
  Font font(L"Microsoft YaHei UI", size, bold ? FontStyleBold : FontStyleRegular, UnitPixel);
  SolidBrush brush(color);
  StringFormat fmt;
  fmt.SetAlignment(centered ? StringAlignmentCenter : StringAlignmentNear);
  fmt.SetLineAlignment(StringAlignmentCenter);
  fmt.SetTrimming(StringTrimmingEllipsisCharacter);
  fmt.SetFormatFlags(StringFormatFlagsNoWrap);
  g.DrawString(text.c_str(), -1, &font, rect, &fmt, &brush);
}

void Signal(Graphics& g, float x, float y, bool online, float alpha, float scale) {
  const auto saved = g.Save();
  g.TranslateTransform(x, y);
  g.ScaleTransform(scale, scale);
  const DWORD accent = online ? 0x5DE4A3 : 0xFF775E;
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
    Pen gap(Tint(0x241519, alpha), 5.f);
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
  Announcer announcer;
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
      metrics.push_back({config.text, std::clamp(w, 38.f, 202.f), 0xFAFAFA});
    }
    if (Has("clock")) metrics.push_back({TimeOfDay(NowMs()), 74, 0xFAFAFA});
    if (Has("cpu")) metrics.push_back({L"CPU " + cpu, 79, 0xFFCD77});
    if (Has("memory")) metrics.push_back({L"内存 " + memory, 78, 0xB9A5FF});
    if (Has("download")) metrics.push_back({L"↓ " + down, 122, 0x6DE8BB});
    if (Has("upload")) metrics.push_back({L"↑ " + up, 122, 0x85C5FF});
    if (metrics.empty()) metrics.push_back({L"AutoLink", 80, 0xFFFFFF});
  }

  float PinnedWidth() const {
    float result = 24;
    for (const auto& item : metrics) result += item.width + 7;
    return result;
  }

  SizeF SizeFor(Mode value) const {
    switch (value) {
      case Mode::hidden: return {42, 12};
      case Mode::pinned: return {PinnedWidth(), 37};
      case Mode::compact: return {188, 38};
      default: return {322, 78};
    }
  }

  void Content(Graphics& g, Mode value, float alpha, float slide) const {
    if (value == Mode::hidden || alpha <= 0) return;
    const auto saved = g.Save();
    const auto size = SizeFor(value);
    g.TranslateTransform((width - size.Width) / 2, (height - size.Height) / 2 + slide);
    const auto white = Tint(0xF6F7FA, alpha);
    if (value == Mode::pinned) {
      float x = 15.5f;
      for (const auto& item : metrics) {
        if (x > 16) {
          Pen rule(Tint(0xFFFFFF, alpha * .18f), 1.f);
          g.DrawLine(&rule, x - 3.5f, 12.f, x - 3.5f, 25.f);
        }
        Label(g, item.text, RectF(x, 0, item.width, 37), 13, Tint(item.color, alpha), false, true);
        x += item.width + 7;
      }
    } else {
      const bool ok = value == Mode::restored;
      const auto elapsed = Elapsed(ok ? duration : std::max<int64_t>(0, (NowMs() - since) / 1000));
      const auto color = Tint(ok ? 0x5DE4A3 : 0xFF8069, alpha);
      if (value == Mode::compact) {
        Signal(g, 22, 19, false, alpha, .65f);
        Label(g, L"已断网", RectF(43, 0, 54, 38), 13, white, true);
        Label(g, elapsed, RectF(94, 0, 84, 38), 14, color, true, true);
      } else {
        Signal(g, 40, 39, ok, alpha, .85f + .15f * alpha);
        Label(g, ok ? L"网络已恢复" : value == Mode::preview ? L"断网预警 · 预览" : L"网络已断开",
              RectF(73, 12, 141, 29), 16, white, true);
        Label(g, L"断网于 " + TimeOfDay(since), RectF(73, 40, 150, 23), 12.5f, Tint(0xB6BAC6, alpha));
        Label(g, elapsed, RectF(205, 10, 106, 36), elapsed.size() > 5 ? 17.f : 22.f, color, true, true);
        Label(g, ok ? L"断网时长" : L"已持续", RectF(205, 42, 106, 21), 11.5f,
              Tint(0xB6BAC6, alpha), false, true);
      }
    }
    g.Restore(saved);
  }

  bool Draw(float mix) {
    MONITORINFO monitor{};
    monitor.cbSize = sizeof(monitor);
    if (!GetMonitorInfoW(MonitorFromPoint(POINT{}, MONITOR_DEFAULTTOPRIMARY), &monitor)) return false;
    const RECT area = monitor.rcMonitor;
    const int available = area.right - area.left;
    const float dpi = static_cast<float>(GetDpiForWindow(window)) / 96.f;
    const float scale = std::min(dpi, static_cast<float>(available - 8) / (width + 16));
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
      const float radius = std::min(32.f, height / 2);
      for (int i = 1; i <= 5; ++i) {
        const float b = static_cast<float>(i);
        GraphicsPath edge;
        RoundRect(edge, -b, 2 - b, width + 2 * b, height + 2 * b, radius + b);
        SolidBrush shadow(Color(10, 0, 0, 0));
        g.FillPath(&shadow, &edge);
      }
      GraphicsPath pill;
      RoundRect(pill, 0, 0, width, height, radius);
      SolidBrush fill(Color(255, 9, 10, 13));
      g.FillPath(&fill, &pill);
      Pen rim(Color(40, 255, 255, 255), .85f);
      g.DrawPath(&rim, &pill);
      g.SetClip(&pill);
      Content(g, previous, std::max(0.f, 1 - mix * 2.5f), -mix * 8);
      Content(g, mode, std::clamp((mix - .24f) * 1.6f, 0.f, 1.f), (1 - mix) * 8);
    }
    auto old = SelectObject(dc, bitmap);
    POINT origin{}, destination{area.left + (available - w) / 2,
        area.top + static_cast<LONG>((6 - 14 * (1 - opacity)) * scale)};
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
          state->Show(state->mode == Mode::lost ? Mode::compact : state->Idle());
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

  bool Show(Mode next) {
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
    const bool moving = previous != mode || width != SizeFor(mode).Width;
    if (!config.animations || !animate || !moving || !SetTimer(window, kFrame, USER_TIMER_MINIMUM, nullptr)) {
      started -= std::chrono::seconds(1);
    }
    if (!Frame()) return false;
    if (next != Mode::hidden) ShowWindow(window, SW_SHOWNOACTIVATE);
    if (next == Mode::lost || next == Mode::compact || next == Mode::preview ||
        (next == Mode::pinned && (Has("clock") || Has("cpu") || Has("memory")))) {
      SetTimer(window, kRefresh, 1000, nullptr);
    }
    if (next == Mode::preview || next == Mode::restored || next == Mode::lost) {
      SetTimer(window, kDwell, next == Mode::lost ? 4600 : 3200, nullptr);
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
  if (!options.alerts || !options.speech) s.announcer.Cancel();
  s.Sample();
  s.Metrics();
  if (options.alerts && options.since > 0) {
    s.since = options.since;
    if (old_since == s.since && (s.mode == Mode::lost || s.mode == Mode::compact)) return true;
    if (options.speech && options.announce) {
      s.announcer.Say(L"网络已断开，断网时间" + TimeOfDay(s.since, true));
    }
    return s.Show(Mode::lost);
  }
  if (options.alerts && options.duration >= 0 && old_since > 0) {
    s.duration = options.duration;
    if (options.speech && options.announce) {
      s.announcer.Say(L"网络已恢复，断网持续" + Elapsed(s.duration, true));
    }
    return s.Show(Mode::restored);
  }
  return s.Show(s.Idle());
}

bool NetworkIsland::Preview() {
  if (state_->config.since) return false;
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
