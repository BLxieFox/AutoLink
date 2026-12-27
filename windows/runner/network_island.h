#pragma once

#include <cstdint>
#include <memory>
#include <set>
#include <string>

struct IslandStyle {
  int background = 0x090a0d;
  int foreground = 0xf6f7fa;
  int accent = 0x5de4a3;
  int warning = 0xff8069;
  int opacity = 100;
  int width = 100;
  int height = 100;
  int font = 13;
  int radius = 32;
  int x = 50;
  int y = 0;
  int seconds = 3;
  bool bold = false;
  bool shadow = true;
  bool colorful = true;
};

struct IslandOptions {
  IslandStyle style;
  bool mode_alerts = true;
  bool alerts = false;
  bool pinned = false;
  bool animations = true;
  int64_t since = 0;      // Unix milliseconds, zero when online.
  int64_t duration = -1;  // Recovery event only, in seconds.
  std::wstring text;
  std::set<std::string> fields;
};

// The popup belongs to the monitor, independent of Flutter's window lifecycle.
class NetworkIsland {
 public:
  NetworkIsland();
  ~NetworkIsland();
  bool Configure(const IslandOptions& options);
  bool Preview();
  bool PreviewStyle(const IslandStyle& style, const std::string& sample);
  bool NotifyMode(bool game);
  void Traffic(const std::wstring& down, const std::wstring& up);

 private:
  struct State;
  std::unique_ptr<State> state_;
};
