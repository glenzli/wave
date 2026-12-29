#pragma once
#include <array>
#include <cstdint>

namespace SpectrogramPalette {
using Color = std::array<std::uint8_t, 4>;
// Ordered luminance from charcoal to pale gold stays identical across themes,
// so a given dB value always means the same color.
inline Color color(std::uint8_t magnitude) {
    constexpr std::array<Color, 8> stops{
        {{17, 17, 17, 255},
         {37, 37, 37, 255},
         {66, 64, 60, 255},
         {100, 91, 74, 255},
         {145, 123, 88, 255},
         {190, 160, 108, 255},
         {230, 199, 136, 255},
         {255, 240, 181, 255}}
    };
    const unsigned scaled = static_cast<unsigned>(magnitude) * 7;
    const unsigned first = scaled / 255, fraction = scaled % 255;
    if (first == 7)
        return stops.back();
    Color result{};
    for (unsigned channel = 0; channel < 4; ++channel)
        result[channel] = static_cast<std::uint8_t>(
            (stops[first][channel] * (255 - fraction) + stops[first + 1][channel] * fraction + 127)
            / 255
        );
    return result;
}
} // namespace SpectrogramPalette
