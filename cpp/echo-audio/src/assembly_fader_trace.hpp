#pragma once

#include "echo/audio/assembly_playback.hpp"
#include "source_gain_trace.hpp"

namespace echo::audio {

// The selected faders share the same producer and callback frame clocks.
class AssemblyFaderTrace {
  public:
    AssemblyFaderTrace(std::size_t track, std::size_t bus, const AssemblyMixControls& initial) :
        track_index_(track), bus_index_(bus), track_gain_(initial.tracks[track].gain_centibels),
        bus_gain_(initial.buses[bus].gain_centibels) {}

    void process(const AssemblyMixControls& controls, std::uint64_t frame, std::size_t queued) {
        const auto observe = [frame, queued](SourceGainTrace& trace, auto& applied, auto gain) {
            if (applied == gain)
                return;
            applied = gain;
            trace.start_ramp(std::pow(10.0F, static_cast<float>(gain) / 2000.0F), frame, queued);
        };
        observe(track_, track_gain_, controls.tracks[track_index_].gain_centibels);
        observe(bus_, bus_gain_, controls.buses[bus_index_].gain_centibels);
    }

    void publish(std::uint64_t last) {
        track_.publish(last);
        bus_.publish(last);
    }

    void device_read(const float* samples, std::size_t frames, std::uint64_t last) {
        const auto first = last + 1 - frames;
        track_.device_read(samples, frames, 2, first, last);
        bus_.device_read(samples, frames, 2, first, last);
    }

    [[nodiscard]] AssemblyFaderObservation snapshot() const {
        return {track_.snapshot(), bus_.snapshot()};
    }

  private:
    const std::size_t track_index_;
    const std::size_t bus_index_;
    std::int16_t track_gain_;
    std::int16_t bus_gain_;
    SourceGainTrace track_;
    SourceGainTrace bus_;
};

} // namespace echo::audio
