#pragma once

#include <cstddef>
#include <cstdint>
#include <vector>

namespace echo::audio {

/// Prepared second-order Butterworth cutoff filter for decoded PCM.
///
/// State is channel-local and owned by the decode producer. A zero cutoff is
/// an exact bypass. The realtime sink only consumes already filtered frames.
class ButterworthFilter {
  public:
    enum class Pass { High, Low };

    ButterworthFilter(
        std::uint16_t cutoff_hertz,
        std::uint32_t sample_rate,
        std::size_t channel_count,
        Pass pass = Pass::High
    );

    [[nodiscard]] float process_sample(float input, std::size_t channel);
    void reset();
    [[nodiscard]] bool enabled() const;

  private:
    struct ChannelState {
        double delay_one = 0.0;
        double delay_two = 0.0;
    };

    double b_zero_ = 1.0;
    double b_one_ = 0.0;
    double b_two_ = 0.0;
    double a_one_ = 0.0;
    double a_two_ = 0.0;
    bool enabled_ = false;
    std::vector<ChannelState> states_;
};

using LowCutFilter = ButterworthFilter;

} // namespace echo::audio
