#pragma once

namespace policy {
constexpr unsigned long long cooldown = 7200ULL * 10000000ULL;
constexpr unsigned long long restartLatency = 5ULL * 10000000ULL;

inline bool eligible(unsigned long long now, unsigned long long last) {
    return !last || (now >= last && now - last >= cooldown);
}

inline bool on_time(unsigned long long now, unsigned long long deadline) {
    return now >= deadline && now - deadline < restartLatency;
}

inline bool restart_window(unsigned hour, unsigned minute, unsigned day,
                           unsigned armed_day, unsigned long long last_day) {
    return hour == 3 && minute == 0 && day == armed_day && day > last_day;
}
}
