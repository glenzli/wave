// Keep this as the only include: the public header must provide its own types.
#include <echo/audio/waveform.hpp>

static_assert(sizeof(std::string) > 0);
static_assert(requires(const std::string& path, uint32_t levels) {
    echo::audio::build_waveform(path, levels);
});

int main() {}
