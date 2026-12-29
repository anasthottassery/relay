#pragma once
#include <stddef.h>

/// Input is two contiguous interleaved Float32 packets. Output is one packet.
/// On the first miss, pass -1 to search or 0 to fade with only one real packet.
/// Subsequent misses reuse the returned positive lag from the same history.
/// Returns -1 for no fill, 0 for a short fade, or the selected lag in frames.
int RelayDSPFillGap(const float *pcm, size_t samples, int frames, int channels,
                    int missing, int period, void *output, size_t bytes);
