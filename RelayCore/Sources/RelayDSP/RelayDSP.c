#include "RelayDSP.h"
#include <math.h>
#include <string.h>

// Last 5 ms versus a previous window. Both channels vote for a shared lag.
static float mismatch(const float *pcm, int frames, int channels, int lag, int step) {
    float energy = 0, error = 0;
    const int end = 2 * frames;
    for (int i = end - frames / 2; i < end; i += step) {
        for (int ch = 0; ch < channels; ++ch) {
            const float a = pcm[i * channels + ch], b = pcm[(i - lag) * channels + ch];
            error += (a - b) * (a - b);
            energy += a * a + b * b;
        }
    }
    return energy > 0.00001f ? error / energy : 1;
}

static int matchPeriod(const float *pcm, int frames, int channels) {
    for (int i = 0; i < 2 * frames * channels; ++i) {
        if (!isfinite(pcm[i]) || fabsf(pcm[i]) > 1) return 0;
    }
    const int minimum = frames / 4, maximum = 2 * frames - frames / 2;
    int lag = minimum;
    float best = 1;
    for (int i = minimum; i <= maximum; i += 4) {
        const float score = mismatch(pcm, frames, channels, i, 6);
        if (score < best) { best = score; lag = i; }
    }
    const int coarse = lag;
    best = 1;
    for (int i = coarse - 3; i <= coarse + 3; ++i) {
        if (i < minimum || i > maximum) continue;
        const float score = mismatch(pcm, frames, channels, i, 1);
        if (score < best) { best = score; lag = i; }
    }
    return best <= 0.15f ? lag : 0;
}

int RelayDSPFillGap(const float *pcm, size_t samples, int frames, int channels,
                    int missing, int period, void *output, size_t bytes) {
    if (!pcm || !output || (frames != 441 && frames != 480) ||
        (channels != 1 && channels != 2) || missing < 0 || missing > 2 ||
        samples != (size_t)(2 * frames * channels) ||
        bytes != (size_t)(frames * channels) * sizeof(float)) return -1;

    if (missing == 0 && period < 0) period = matchPeriod(pcm, frames, channels);
    if (period < 0 || period > 2 * frames - frames / 2 ||
        (period != 0 && period < frames / 4)) return -1;

    const int end = 2 * frames, fade = frames / 10;
    if (period == 0) {
        if (missing != 0) return -1;
        int audible = 0;
        for (int ch = 0; ch < channels; ++ch) {
            const float a = pcm[(end - 1) * channels + ch];
            if (!isfinite(a) || fabsf(a) > 1) return -1;
            audible |= a != 0;
        }
        if (!audible) return -1;
        memset(output, 0, bytes);
    }

    for (int i = 0; i < (period == 0 ? fade : frames); ++i) {
        const int t = missing * frames + i;
        const int index = period == 0 ? end - 1 : end - period + t % period;
        const float gain = period == 0 ? (float)(fade - 1 - i) / fade
            : fminf(1, (float)(3 * frames - 1 - t) / (2 * frames));
        const float blend = fminf(1, (float)(t + 1) / fade);
        for (int ch = 0; ch < channels; ++ch) {
            const float a = pcm[(end - 1) * channels + ch], b = pcm[index * channels + ch];
            const float value = (a * (1 - blend) + b * blend) * gain;
            // Data need not offer typed or aligned storage.
            memcpy((unsigned char *)output + (i * channels + ch) * sizeof(float), &value, sizeof(value));
        }
    }
    return period;
}
