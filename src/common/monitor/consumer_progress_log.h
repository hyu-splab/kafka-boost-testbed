#pragma once

#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <fstream>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>

namespace common::monitor {

class ConsumerProgressLog {
public:
    ConsumerProgressLog(std::ofstream output, int interval_sec);

    void start(std::vector<std::string> service_names, const std::vector<int> &assignment);
    void record(std::size_t client_index);
    void finish();
    bool good() const;

private:
    struct Client {
        std::mutex counts_mutex;
        std::map<int64_t, uint64_t> received_by_epoch;
        int service_index;
    };

    using Clock = std::chrono::steady_clock;

    int64_t unix_ms(Clock::time_point time) const;
    void report();
    void write_epoch(int64_t epoch_ms, bool partial);

    std::ofstream output_;
    std::chrono::milliseconds interval_;
    Clock::time_point started_at_;
    int64_t started_unix_ms_;
    std::unique_ptr<Client[]> clients_;
    std::size_t client_count_;
    std::vector<std::string> service_names_;
    std::vector<std::size_t> assigned_clients_;
    std::vector<uint64_t> service_totals_;
    uint64_t total_ = 0;

    std::thread reporter_;
    std::mutex stop_mutex_;
    std::condition_variable stop_requested_;
    std::optional<Clock::time_point> stopped_at_;
};

}
