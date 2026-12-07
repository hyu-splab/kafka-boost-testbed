#include "monitor/consumer_progress_log.h"
#include "util/time_util.h"

#include <iomanip>
#include <iostream>
#include <numeric>
#include <utility>

namespace common::monitor {

int64_t ConsumerProgressLog::unix_ms(Clock::time_point time) const {
    return started_unix_ms_ + std::chrono::duration_cast<std::chrono::milliseconds>(time - started_at_).count();
}

void ConsumerProgressLog::report() {
    const int64_t interval_ms = interval_.count();
    int64_t epoch_ms = started_unix_ms_ / interval_ms * interval_ms;
    while (true) {
        const int64_t epoch_end = epoch_ms + interval_ms;
        const auto deadline = started_at_ + std::chrono::milliseconds(epoch_end - started_unix_ms_);
        std::optional<Clock::time_point> stopped;
        {
            std::unique_lock lock(stop_mutex_);
            stop_requested_.wait_until(lock, deadline, [this] { return stopped_at_.has_value(); });
            stopped = stopped_at_;
        }
        if (stopped && *stopped <= deadline - interval_) return;
        const bool partial_end = stopped && *stopped < deadline;
        write_epoch(epoch_ms, epoch_ms < started_unix_ms_ || partial_end);
        if (partial_end) return;
        epoch_ms = epoch_end;
    }
}

void ConsumerProgressLog::write_epoch(int64_t epoch_ms, bool partial) {
    std::vector<uint64_t> received(service_names_.size());
    std::vector<std::size_t> active(service_names_.size());
    for (std::size_t i = 0; i < client_count_; ++i) {
        auto &client = clients_[i];
        std::lock_guard lock(client.counts_mutex);
        auto counts = client.received_by_epoch.extract(epoch_ms);
        if (counts.empty()) continue;
        received[client.service_index] += counts.mapped();
        ++active[client.service_index];
    }

    if (!output_) return;
    const auto count = std::accumulate(received.begin(), received.end(), uint64_t{0});
    total_ += count;
    output_ << "------------------------------------------------------------\n"
            << "Epoch=" << epoch_ms / 1000 << "  IntervalSec=" << interval_.count() / 1000
            << "  Received=" << count << "  Total=" << total_;
    if (partial) output_ << "  Partial=1";
    output_ << '\n';
    for (std::size_t i = 0; i < service_names_.size(); ++i) {
        service_totals_[i] += received[i];
        output_ << std::left << std::setw(21) << ("[" + service_names_[i] + "]")
                << " Received=" << received[i] << "  Total=" << service_totals_[i]
                << "  ActiveClients=" << active[i] << '/' << assigned_clients_[i] << '\n';
    }
    output_.flush();
    if (!output_) std::cerr << "Failed to write consumer progress log.\n";
}

ConsumerProgressLog::ConsumerProgressLog(std::ofstream output, int interval_sec)
    : output_(std::move(output)), interval_(std::chrono::seconds(interval_sec)) {}

void ConsumerProgressLog::start(std::vector<std::string> service_names, const std::vector<int> &assignment) {
    service_names_ = std::move(service_names);
    assigned_clients_.resize(service_names_.size());
    service_totals_.resize(service_names_.size());
    client_count_ = assignment.size();
    clients_ = std::make_unique<Client[]>(client_count_);
    for (std::size_t i = 0; i < client_count_; ++i) {
        clients_[i].service_index = assignment[i];
        ++assigned_clients_[assignment[i]];
    }

    // Map monotonic time to Unix time so clock adjustments cannot reopen a completed epoch.
    started_at_ = Clock::now();
    started_unix_ms_ = util::get_current_timestamp();
    reporter_ = std::thread(&ConsumerProgressLog::report, this);
}

void ConsumerProgressLog::record(std::size_t client_index) {
    auto &client = clients_[client_index];
    std::lock_guard lock(client.counts_mutex);
    // Take the timestamp under the same lock used to drain this client's epoch.
    const int64_t epoch_ms = unix_ms(Clock::now()) / interval_.count() * interval_.count();
    ++client.received_by_epoch[epoch_ms];
}

void ConsumerProgressLog::finish() {
    {
        std::lock_guard lock(stop_mutex_);
        stopped_at_ = Clock::now();
    }
    stop_requested_.notify_one();
    reporter_.join();
}

bool ConsumerProgressLog::good() const { return output_.good(); }

}
