#pragma once

#include <cstdint>
#include <memory>
#include <set>
#include <string>

struct IslandOptions {
  bool alerts = false;
  bool pinned = false;
  bool speech = false;
  bool animations = true;
  bool announce = false;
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
  void Traffic(const std::wstring& down, const std::wstring& up);

 private:
  struct State;
  std::unique_ptr<State> state_;
};
