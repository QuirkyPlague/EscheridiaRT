#ifndef TONEMAPPING_HLSL
#define TONEMAPPING_HLSL

float luminance(float3 color) {
    return dot(color, float3(0.2126, 0.7152, 0.0722));
}

float luminanceACES(float3 color) {
    return dot(color, float3(0.27222872, 0.67408177, 0.05368952));
}

#endif //TONEMAPPING_HLSL