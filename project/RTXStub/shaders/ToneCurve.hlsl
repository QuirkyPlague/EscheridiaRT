#include "Include/Generated/Signature.hlsl"
#include "Include/Util.hlsl"
#include "Include/settings.hlsl"

static const uint HISTOGRAM_FIRST_BIN = 1;
static const uint HISTOGRAM_BIN_COUNT = 255;

// Sun elevation range over which the exposure cap goes from night to day. Starting below the horizon
// lets exposure begin lifting during twilight; raise DAY_FADE_START to delay, lower to brighten earlier.
static const float DAY_FADE_START = -0.25;
static const float DAY_FADE_END = 0.2;

float getDayFade()
{
    return smoothstep(DAY_FADE_START, DAY_FADE_END, getTrueDirectionToSun().y);
}

[numthreads(256, 1, 1)]
void ToneCurve(
    uint3 dispatchThreadID : SV_DispatchThreadID,
    uint3 groupThreadID : SV_GroupThreadID,
    uint groupIndex : SV_GroupIndex,
    uint3 groupID : SV_GroupID)
{
    // This pass dispatches one group. A single lane computes exposure from the
    // tile histogram; slot 0 remains available for the accumulation frame index.
    if (dispatchThreadID.x != 0)
        return;

    uint totalWeightedTiles = 0;
    for (uint bin = HISTOGRAM_FIRST_BIN;
         bin < HISTOGRAM_FIRST_BIN + HISTOGRAM_BIN_COUNT;
         ++bin)
    {
        totalWeightedTiles += outputBufferToneMappingHistogram[uint2(bin, 0)];
    }

    float previousExposureEV = outputBufferToneCurve[uint2(3, 0)];
    if (!isfinite(previousExposureEV) ||
        previousExposureEV < EXPOSURE_MIN ||
        previousExposureEV > EXPOSURE_MAX)
    {
        previousExposureEV = 0.0;
    }

    float effectiveLogLuminance = log2(MIN_ADAPTATION_LUMINANCE);

    // Blend the percentile-trimmed geometric mean with the full arithmetic mean.
    if (totalWeightedTiles > 0)
    {
        uint percentileTarget = max(
            1u,
            (uint)ceil((float)totalWeightedTiles * saturate(EXPOSURE_PERCENTILE)));
        uint cumulativeTiles = 0;
        float weightedLogLuminance = 0.0;
        float weightedLuminance = 0.0;

        for (uint bin = HISTOGRAM_FIRST_BIN;
             bin < HISTOGRAM_FIRST_BIN + HISTOGRAM_BIN_COUNT;
             ++bin)
        {
            uint binTiles = outputBufferToneMappingHistogram[uint2(bin, 0)];
            uint includedTiles = min(binTiles, percentileTarget - cumulativeTiles);
            float binLogLuminance = AUTO_EXPOSURE_MIN +
                ((bin - HISTOGRAM_FIRST_BIN + 0.5) / (float)HISTOGRAM_BIN_COUNT) *
                (AUTO_EXPOSURE_MAX - AUTO_EXPOSURE_MIN);
            weightedLogLuminance += binLogLuminance * float(includedTiles);
            weightedLuminance += exp2(binLogLuminance) * float(binTiles);
            cumulativeTiles += includedTiles;
        }

        float trimmedLogLuminance = weightedLogLuminance / float(cumulativeTiles);
        float averageLogLuminance = log2(weightedLuminance / float(totalWeightedTiles));
        float measuredLogLuminance = lerp(
            trimmedLogLuminance, averageLogLuminance, saturate(EXPOSURE_HIGHLIGHT_METERING));
        effectiveLogLuminance = max(measuredLogLuminance, effectiveLogLuminance);
        outputBufferToneCurve[uint2(4, 0)] = measuredLogLuminance;
    }

    float sunFade = getDayFade();
    float dynamicMaxEV = (inEnd || inNether) ? EXPOSURE_MAX : lerp(EXPOSURE_MAX_NIGHT, EXPOSURE_MAX_DAY, sunFade);
    float targetExposureEV = clamp(
        log2(TARGET_EXPOSURE_EV) + EXPOSURE_COMPENSATION_EV - effectiveLogLuminance,
        EXPOSURE_MIN,
        dynamicMaxEV);

    // ResolveLightMeasurement stores a smoothed FPS; use 60 Hz until it is valid.
    float fps = readAverageFps();
    float deltaTime = (isfinite(fps) && fps > 0.0) ? 1.0 / fps : 1.0 / 60.0;
    float adaptationTime = (targetExposureEV < previousExposureEV)
        ? EXPOSURE_ADAPT_BRIGHT_SECONDS : EXPOSURE_ADAPT_DARK_SECONDS;
    float blend = 1.0 - exp(-deltaTime / adaptationTime);
    outputBufferToneCurve[uint2(3, 0)] = lerp(previousExposureEV, targetExposureEV, blend);

    // Clear bins per frame so temporal data can contribute
    for (uint clearBin = HISTOGRAM_FIRST_BIN;
         clearBin < HISTOGRAM_FIRST_BIN + HISTOGRAM_BIN_COUNT;
         ++clearBin)
    {
        outputBufferToneMappingHistogram[uint2(clearBin, 0)] = 0;
    }
}
