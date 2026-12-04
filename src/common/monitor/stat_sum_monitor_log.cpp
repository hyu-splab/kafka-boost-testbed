#include "monitor/stat_sum_monitor_log.h"
#include "monitor/stat_sum_monitor_message_adaptor.h"

#include <libmoniq/adaptor/latency_monitoring_message_adaptor.h>

#include <cmath>
#include <random>

namespace common {
namespace monitor {

namespace {

constexpr double DL_MEAN_MS = 3;
constexpr double DL_STDDEV_MS = 0;

double sample_dl_delay_ms() {
    if constexpr (DL_STDDEV_MS == 0.0) {
        return DL_MEAN_MS;
    }
    static const double log_variance = std::log1p(std::pow(DL_STDDEV_MS / DL_MEAN_MS, 2));
    thread_local std::mt19937 engine(std::random_device{}());
    thread_local std::lognormal_distribution<double> delay(
        std::log(DL_MEAN_MS) - log_variance / 2, std::sqrt(log_variance));
    return delay(engine);
}

}

StatSumMonitorLog::StatSumMonitorLog(
    common::monitor::IStatSumMonitorMessageAdaptor *message_adaptor,
    const std::string& raw_data, const std::string& status, int64_t responded_at
): moniq::JsonBasedLatencyMonitorLog(message_adaptor, raw_data, status, responded_at), message_adaptor(message_adaptor) {}

std::vector<std::string> StatSumMonitorLog::get_headers() const {
        return { "Service", "Content", "Status", "RequestedAt", "RespondedAt", "Latency" };
    }

std::vector<std::string> StatSumMonitorLog::get_values() const {
    return {
        get_service(), get_content(), get_status(), std::to_string(get_requested_at()),
        std::to_string(get_responded_at()), std::to_string(get_latency_ms())
    };
}

void StatSumMonitorLog::preprocess() {
    moniq::JsonBasedLatencyMonitorLog::preprocess();
    extracted_service_ = message_adaptor->extract_service_name(get_raw_data());
    if (extracted_service_->find("for-rsu") == std::string::npos && extracted_service_->find("for_rsu") == std::string::npos) {
        dl_delay_ms_ = sample_dl_delay_ms();
    }
}

std::string StatSumMonitorLog::get_service() const {
    if (!extracted_service_.has_value()) throw moniq::NotProcessedException();
    return extracted_service_.value();
}

double StatSumMonitorLog::get_latency_ms() const {
    return moniq::JsonBasedLatencyMonitorLog::get_latency() + dl_delay_ms_;
}

}
}