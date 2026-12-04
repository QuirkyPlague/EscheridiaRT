#ifndef TONEMAPPING_HLSL
#define TONEMAPPING_HLSL

float luminance(float3 color) {
    return dot(color, float3(0.2126, 0.7152, 0.0722));
}

float luminanceACES(float3 color) {
    return dot(color, float3(0.34396645, 0.72816610, -0.07213255));
}

#endif //TONEMAPPING_HLSL