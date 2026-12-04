#ifndef COLORS_HLSL
#define COLORS_HLSL

float3 SRGBToLinear(float3 color)
{
    float3 low = color / 12.92;
    float3 high = pow((color + 0.055) / 1.055, 2.4);

    return lerp(
        high,
        low,
        float3(
            color.r <= 0.04045,
            color.g <= 0.04045,
            color.b <= 0.04045
        )
    );
}


// Linear sRGB (Rec.709 primaries, D65) -> ACES2065-1 (AP0 primaries, ~D60)
static const float3x3 sRGB_to_AP0 = float3x3(
    0.4397010, 0.3829780, 0.1773350,
    0.0897923, 0.8134230, 0.0967616,
    0.0175440, 0.1115440, 0.8707040
);

// ACES2065-1 (AP0 primaries, ~D60) -> Linear sRGB (Rec.709 primaries, D65)
static const float3x3 AP0_to_sRGB = float3x3(
     2.52169, -1.13413, -0.38756,
    -0.27648,  1.37272, -0.09624,
    -0.01538, -0.15298,  1.16835
);

// ACES2065-1 (AP0) -> ACEScg (AP1) [Same white point, no chromatic adaptation needed]
static const float3x3 AP0_to_AP1 = float3x3(
     1.4514393161, -0.2365107469, -0.2149285693,
    -0.0765537734,  1.1762296998, -0.0996759264,
     0.0083161484, -0.0060324498,  0.9977163014
);

// ACEScg (AP1) -> ACES2065-1 (AP0)
static const float3x3 AP1_to_AP0 = float3x3(
     0.6954522414, 0.1406786965, 0.1638690622,
     0.0447945634, 0.8596711185, 0.0955343182,
    -0.0055258826, 0.0040252103, 1.0015006723
);

// Helper functions (expects linear input/output)
float3 LinearSRGBToACES(float3 color)
{
    return mul(sRGB_to_AP0, color);
}

float3 ACESToLinearSRGB(float3 color)
{
    return mul(AP0_to_sRGB, color);
}

float3 ACESToACEScg(float3 color)
{
    return mul(AP0_to_AP1, color);
}

float3 ACEScgToACES(float3 color)
{
    return mul(AP1_to_AP0, color);
}


#endif
