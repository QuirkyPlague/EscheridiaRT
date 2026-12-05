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


// Linear sRGB (Rec.709, D65) <-> ACEScg (AP1, D60), with white-point adaptation.
static const float3x3 sRGB_to_AP1 = float3x3(
    0.6130974, 0.3395231, 0.0473795,
    0.0701937, 0.9163539, 0.0134524,
    0.0206156, 0.1095698, 0.8698146
);

static const float3x3 AP1_to_sRGB = float3x3(
     1.70505097, -0.62179200, -0.08325897,
    -0.13025637,  1.14080469, -0.01054832,
    -0.02400337, -0.12896901,  1.15297238
);

float3 LinearSRGBToACEScg(float3 color)
{
    return mul(sRGB_to_AP1, color);
}

float3 ACEScgToLinearSRGB(float3 color)
{
    return mul(AP1_to_sRGB, color);
}


#endif
