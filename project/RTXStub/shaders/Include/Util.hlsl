/* MIT License
 * 
 * Copyright (c) 2025 veka0
 * 
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 * 
 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.
 * 
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */

#ifndef __UTIL_HLSL__
#define __UTIL_HLSL__

#include "Generated/Signature.hlsl"
#include "Constants.hlsl"
#include "settings.hlsl"


// blueNoiseTexture is available as a Texture2DArray<float4> bound at t58.
// The engine exposes it as a 256x256 array with 128 layers.
static const uint kBlueNoiseTextureSize = 256;
static const uint kBlueNoiseLayerCount = 128;


float Hash21(float2 p)
{
    p = frac(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return frac(p.x * p.y);
}

float PuddleNoise(float2 p)
{
    float2 i = floor(p);
    float2 f = frac(p);

    // Smooth interpolation curve
    f = f * f * (3.0 - 2.0 * f);

    float a = Hash21(i);
    float b = Hash21(i + float2(1.0, 0.0));
    float c = Hash21(i + float2(0.0, 1.0));
    float d = Hash21(i + float2(1.0, 1.0));

    float x1 = lerp(a, b, f.x);
    float x2 = lerp(c, d, f.x);

    return lerp(x1, x2, f.y);
}

float4 mod289(float4 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }

float4 perm(float4 x) { return mod289(((x * 34.0) + 1.0) * x); }

float noise3(float3 p)
{
	float3 a = floor(p);
	float3 d = p - a;
	d = d * d * (3.0 - 2.0 * d);
	float4 b = a.xxyy + float4(0.0, 1.0, 0.0, 1.0);
	float4 k1 = perm(b.xyxy);
	float4 k2 = perm(k1.xyxy + b.zzww);
	float4 c = k2 + a.zzzz;
	float4 k3 = perm(c);
	float4 k4 = perm(c + 1.0);
	float4 o1 = frac(k3 * (1.0 / 41.0));
	float4 o2 = frac(k4 * (1.0 / 41.0));
	float4 o3 = o2 * d.z + o1 * (1.0 - d.z);
	float2 o4 = o3.yw * d.x + o3.xz * (1.0 - d.x);
	return o4.y * d.y + o4.x * (1.0 - d.y);
}

// 32-bit PCG Hash function to completely decorrelate neighbor pixel random sequences
uint PCG_Hash(uint3 v) {
    v = v * 1664525u + 1013904223u;
    v.x += v.y * v.z; v.y += v.z * v.x; v.z += v.x * v.y;
    v ^= v >> 16u;
    v.x += v.y * v.z; v.y += v.z * v.x; v.z += v.x * v.y;
    return v.x;
}

// Convert an unsigned integer hash smoothly into a pseudo-random float [0, 1)
float HashToFloat(uint hash) {
    return float(hash & 0x00ffffffu) / float(0x01000000u);
}

float2 HashToFloat2(uint3 v) {
    uint h0 = PCG_Hash(v);
    uint h1 = PCG_Hash(uint3(h0, v.y + 0x9E3779B9u, v.z + 0x85EBCA6Bu));
    return float2(HashToFloat(h0), HashToFloat(h1));
}

struct PathRNG
{
    uint state;
};

uint Hash(uint x)
{
    return PCG_Hash(uint3(x, x + 0x9E3779B9u, 0x85EBCA6Bu));
}

uint NextUInt(inout PathRNG rng)
{
    rng.state = Hash(rng.state + 1u);
    return rng.state;
}

float RandomFloat(uint seed)
{
    return HashToFloat(Hash(seed));
}

float NextFloat(inout PathRNG rng)
{
    return HashToFloat(NextUInt(rng));
}

float2 NextFloat2(inout PathRNG rng)
{
    return float2(
        NextFloat(rng),
        NextFloat(rng));
}

float4 SampleBlueNoise(uint2 pixelCoord, uint layerIndex) {
    layerIndex %= kBlueNoiseLayerCount;
    float2 uv = (pixelCoord + 0.5) / float2(kBlueNoiseTextureSize, kBlueNoiseTextureSize);
    return blueNoiseTexture.Sample(defaultSampler, float3(uv, layerIndex));
}

#ifndef BLUE_NOISE_R2_TEMPORAL
#define BLUE_NOISE_R2_TEMPORAL 1
#endif

float4 LoadBlueNoise(uint2 texelCoord, uint layerIndex) {
    uint2 wrappedCoord = texelCoord % uint2(kBlueNoiseTextureSize, kBlueNoiseTextureSize);
#if BLUE_NOISE_R2_TEMPORAL
    // The frame advance comes from the R2 offset instead, so the layer only separates bounces.
    uint temporalLayer = layerIndex % kBlueNoiseLayerCount;
#else
    uint temporalLayer = (g_view.frameCount + layerIndex) % kBlueNoiseLayerCount;
#endif
    uint3 noiseCoord = uint3(wrappedCoord, temporalLayer);
    return blueNoiseTexture.Load(uint4(noiseCoord, 0));
}

// R2 sequence (plastic-constant based) as a per-frame Cranley-Patterson rotation.
// Fixed-point multiply wraps exactly, so there is no float precision loss at high frame counts.
float2 R2Offset(uint frame) {
    return float2(frame * 3242174889u, frame * 2447445413u) * (1.0f / 4294967296.0f);
}

float2 SampleSTBN2(uint2 pixelCoord, uint bounceIndex, uint sampleIndex) {
    float4 noise = LoadBlueNoise(pixelCoord, bounceIndex + sampleIndex);
    float2 value = float2(noise.x, noise.y);
#if BLUE_NOISE_R2_TEMPORAL
    value += R2Offset(g_view.frameCount);
#endif
    float2 offset = float2(
        0.61803398875f * float(sampleIndex + 1u),
        0.38196601125f * float(sampleIndex + 1u));
    return frac(value + offset);
}

float SampleSTBN1(uint2 pixelCoord, uint bounceIndex, uint sampleIndex) {
    float4 noise = LoadBlueNoise(pixelCoord, bounceIndex + sampleIndex);
    float w = noise.w;
#if BLUE_NOISE_R2_TEMPORAL
    w += R2Offset(g_view.frameCount).x;
#endif
    return frac(w + 0.61803398875f * float(sampleIndex + 1u));
}

uint3 getDispatchDimensions() {
    return uint3(
        (g_dispatchDimensions >> 0*10) & 1023, 
        (g_dispatchDimensions >> 1*10) & 1023,
        g_dispatchDimensions >> 2*10
    );
}

float2 computeMotionVector(float3 steveSpacePositon, float3 steveSpaceMotion) {
    float4 clipPos = mul(float4(steveSpacePositon, 1), g_view.viewProj);
    float2 ndcPos = clipPos.xy / clipPos.w;

    float3 prevHitPos = steveSpacePositon - steveSpaceMotion;
    float4 prevClipPos = mul(float4(prevHitPos, 1), g_view.prevViewProj);
    float2 prevNdcPos = prevClipPos.xy / prevClipPos.w;

    return (prevNdcPos - ndcPos) * float2(0.5, -0.5); // Offset in UV space.
}

static const uint kWaterHistorySlot = 277;

float4 getPreviousWaterFrame() {
    float4 history = inputIncidentLight[kWaterHistorySlot];
    if (history.w != float((g_view.frameCount - 1u) & 65535u) ||
        !all(isfinite(history.xyz)) || history.x > g_view.time)
        return float4(g_view.time, g_view.waveWorksOriginInSteveSpace.xz, 0.0f);
    return history;
}

float3 rayDirFromNDC(float2 ndc) {
    // Note: as far as I can tell, view origin is always 0, hence it's not necessary to subtract it or even 
    // divide resulting vector by W. But I'm keeping the code here in case view origin becomes something else in the future.
    const float NDC_Z_Offset = 0.5;
    #if 0
    // Slightly faster but less precise.
    float3 rayDir = mad(ndc.x, g_view.posNdcToDirection[0].xyz, g_view.posNdcToDirection[2].xyz);
    rayDir = mad(ndc.y, g_view.posNdcToDirection[1].xyz, rayDir);
    return normalize(rayDir/mad(g_view.invViewProj._m23, NDC_Z_Offset, g_view.invViewProj._m33) - g_view.viewOriginSteveSpace);
    #else
    float4 steveSpacePos = mul(float4(ndc, NDC_Z_Offset, 1), g_view.invViewProj);
    steveSpacePos.xyz /= steveSpacePos.w;
    return normalize(steveSpacePos.xyz - g_view.viewOriginSteveSpace);
    #endif
}

// Returns true both for upscaling (e.g. DLSS) and anti-aliasing (e.g. DLAA)
bool isUpscalingEnabled() {
    return !g_view.enableTAA;
}

float2 getCameraJitter(uint2 pixelCoord) {
    uint3 hashInput = uint3(pixelCoord, g_view.frameCount + 8u);
    float2 sample = HashToFloat2(hashInput);
    return sample - 0.5f;
}

float2 getNDCjittered(uint2 pixelCoord) {
    float2 subpixelOffset = isUpscalingEnabled() ? g_view.subPixelJitter : getCameraJitter(pixelCoord);
    float2 ndc = g_view.recipRenderResolution * (pixelCoord + 0.5 + subpixelOffset);
    return mad(ndc, float2(2, -2), float2(-1, 1));
}

float3 safeNormalize(float3 v, float3 fallback) {
    float lenSq = dot(v, v);
    return lenSq > 1.0e-12 ? v * rsqrt(lenSq) : fallback;
}

float4 unpackNormal(uint packedNormal) {
    return float4(
        (int)((packedNormal << 8*3) & 0xff000000) >> 24, 
        (int)((packedNormal << 8*2) & 0xff000000) >> 24, 
        (int)((packedNormal << 8*1) & 0xff000000) >> 24, 
        (int)((packedNormal << 8*0) & 0xff000000) >> 24
    ) / 127.0;
}

uint packNormal(float4 normal) {
    int4 normalInt = int4(round(normal*127));
    return (
        ((uint)(normalInt.x << 24) >> 8*3) | 
        ((uint)(normalInt.y << 24) >> 8*2) | 
        ((uint)(normalInt.z << 24) >> 8*1) | 
        ((uint)(normalInt.w << 24) >> 8*0)
    );
}

float4 unpackVertexColor(uint packedColor) {
    return float4(
        (packedColor >> 8 * 0) & 0xff, 
        (packedColor >> 8 * 1) & 0xff, 
        (packedColor >> 8 * 2) & 0xff, 
        (packedColor >> 8 * 3) & 0xff
    ) / 255.0;
}

float4 unpackObjectInstanceTintColor(uint packedColor) {
    return float4(
        (packedColor >> 8 * 3) & 0xff, 
        (packedColor >> 8 * 2) & 0xff, 
        (packedColor >> 8 * 1) & 0xff, 
        (packedColor >> 8 * 0) & 0xff
    ) / 255.0;
}

float4 expandPackedColour(uint32_t packed)
{
	return float4(
		(float)((packed >> 24)) * (1.f / 255.f),
		(float)((packed >> 16) & 0xff) * (1.f / 255.f),
		(float)((packed >> 8) & 0xff) * (1.f / 255.f),
		(float)((packed >> 0) & 0xff) * (1.f / 255.f)
		);
}

float3 linearToRec2020(float3 color)
{
          static const float3x3 matrix_rec709_to_xyz = transpose(float3x3(0.412390917540, 0.357584357262, 0.180480793118, 0.212639078498, 0.715168714523, 0.072192311287, 0.019330825657, 0.119194783270, 0.950532138348));
        static const float3x3 matrix_xyz_to_p3d65 = transpose(float3x3(2.49349691194, -0.931383617919, -0.402710784451, -0.829488969562, 1.76266406032, 0.023624685842, 0.035845830244, -0.076172389268, 0.956884524008));
        static const float3x3 matrix_xyz_to_rec2020 = transpose(float3x3(1.71665118797, -0.355670783776, -0.253366281374, -0.666684351832, 1.61648123664, 0.015768545814, 0.017639857445, -0.042770613258, 0.942103121235));
    return mul(mul(color,matrix_rec709_to_xyz),matrix_xyz_to_rec2020);
}

float2 unpackVertexUV(uint packedUV, bool packedUvIncludesBias = false) {
    const float uvScale = 1.0 / 65535.0; // 1.0/0xffff
    const float biasScale = 1.0 / 32768.0;

    if (packedUvIncludesBias) {
        float2 uv = float2(packedUV << 1u & 0xfffeu, packedUV >> 15u & 0xfffeu) * uvScale;
        float2 bias = (float2(packedUV >> 15u & 1u, packedUV >> 31u) * 2.0 - 1.0) * biasScale;

        return uv + bias;
    } else {
        float2 uv = float2(packedUV & 0xffff, packedUV >> 16) * uvScale;

        // Quantize UVs according to largest possible texture size (32k on NVidia), fixes visible texture seams on certain objects.
        uv = round(uv * 32768) * (1.0 / 32768.0);

        return uv;
    }
}

// PERFORMANCE NOTE: This function issues a bindless GetDimensions (descriptor fetch + resinfo)
// per primary ray. Consider baking an 'is end portal' bit into ObjectInstance.flags if a flag
// bit becomes available, or cache the comparison against a known texture index.
bool isEndPortal(ObjectInstance objectInstance) {
    bool isBlock = objectInstance.flags & kObjectInstanceFlagChunk;

    uint2 textureSize;
    textures[objectInstance.colourTextureIdx].GetDimensions(textureSize.x, textureSize.y);

    // This works since all block textures are atlassed
    // onto the same texture except the end portal
    return isBlock && all(textureSize == 256u.xx);
}

// Determine whether g_view.directionToSun is actually direction to moon.
bool isMoonPrimaryLight() {
    if (abs(g_view.directionToSun.y) > 0.999) return g_view.skyTextureW > 0.9;
    float angle1 = g_view.sunAzimuth - PI;
    float angle2 = atan2(g_view.directionToSun.z, g_view.directionToSun.x);
    float angleDiff = abs(angle1-angle2);
    return min(angleDiff, (2*PI)-angleDiff) > 0.001;
}

bool isInNether()
{
	return any(g_view.constantAmbient);
}

bool isInEnd() {
    return g_view.skyBackgroundType == 2;
}

static  bool inNether = isInNether();
static bool inEnd = isInEnd();

// Need to replace eventually. Initially used to keep coherence with BetterRTX for people familiar with it, but need to ask permission
float3 rotateBySunAngle(float3 dir, bool inverse = false)
{
	float a = inverse ? -SUN_ZENITH : SUN_ZENITH;
	float b = inverse ? -SUN_AZIMUTH : SUN_AZIMUTH;
	float3x3 zenith = {
		1.0, 0.0,     0.0,
		0.0, cos(a), -sin(a),
		0.0, sin(a),  cos(a),
	};
	float3x3 azimuth = {
		 cos(b), 0.0,  sin(b),
		 0.0,    1.0,  0.0,
		-sin(b), 0.0,  cos(b),
	};
	return inverse ? mul(zenith, mul(azimuth, dir)) : mul(azimuth, mul(zenith, dir));
}

float3 getTrueDirectionToSun() {
    return isMoonPrimaryLight() ?  rotateBySunAngle(-g_view.directionToSun) : rotateBySunAngle(g_view.directionToSun);
}

float3 getTrueDirectionToMoon() {
    return isMoonPrimaryLight() ?  rotateBySunAngle(g_view.directionToSun):  rotateBySunAngle(-g_view.directionToSun);
}

float getTime() {
    float3 directionToSun = getTrueDirectionToSun();
    float time = 0.5 * atan2(directionToSun.x, directionToSun.y) / PI;
    return time < 0 ? time + 1 : time;
}

float3 CosineHemisphereSampling(float2 u, float3 n) {
    // Shirley-Chiu concentric mapping keeps blue-noise stratification intact
    float2 o = 2.0 * u - 1.0;
    float2 d = 0.0;
    if (o.x != 0.0 || o.y != 0.0)
    {
        float r, phi;
        if (abs(o.x) > abs(o.y)) { r = o.x; phi = (PI / 4.0) * (o.y / o.x); }
        else { r = o.y; phi = PI / 2.0 - (PI / 4.0) * (o.x / o.y); }
        d = r * float2(cos(phi), sin(phi));
    }

    float3 p = float3(d.x, d.y, sqrt(max(0.0, 1.0 - dot(d, d))));
    n = safeNormalize(n, float3(0, 1, 0));

    float3 up = abs(n.z) < 0.999 ? float3(0,0,1) : float3(1,0,0);
    float3 t = safeNormalize(cross(up, n), float3(1, 0, 0));
    float3 b = cross(n, t);

    return safeNormalize(p.x * t + p.y * b + p.z * n, n);
}

void buildOrthonormalBasis(float3 v, out float3 b1, out float3 b2) {
    float sign = v.z >= 0.0 ? 1.0 : -1.0;
    float a = -1.0 / (sign + v.z);
    float b = v.x * v.y * a;
    b1 = float3(1.0 + sign * v.x * v.x * a, sign * b, -sign * v.x);
    b2 = float3(b, sign + v.y * v.y * a, -v.y);
}

float3 getBentNormal(float3 geometryNormal, float3 shadingNormal, float3 viewToGeometryDirection) {
    // If you find an issue with bent normals, revert to normal normal by #if 0
    // Specular reflection in shading normal
    float3 R = reflect(viewToGeometryDirection, shadingNormal);
    float a = dot(geometryNormal, R);
    if (a < 0) // Perturb normal
    {
        float b = max(0.001, dot(shadingNormal, geometryNormal));
        return normalize(-viewToGeometryDirection + normalize(R - shadingNormal * a / b));
    }
    else {
        return shadingNormal;
    }

}

float3 randConeJitter(float3 dir, float radius, float2 jitter) {
    float z = 1.0 - jitter.y * (1.0 - cos(radius));

    float sinTheta = sqrt(1.0 - z * z);
    float phi = 2.0 * PI * jitter.x;

    float3 localDir = float3(cos(phi) * sinTheta, sin(phi) * sinTheta, z);

    float3 tan, biTan;
    buildOrthonormalBasis(dir, tan, biTan);

    return normalize(
    tan * localDir.x +
    biTan * localDir.y +
    dir * localDir.z);
}


float3 FixShadingNormal(float3 Ng, float3 Ns)
{
    if (dot(Ng, Ns) < 0)
    {
        Ns = normalize(Ns - 2.0 * dot(Ns, Ng) * Ng);
    }

    return Ns;
}

float ShadingNormalCorrectionRadiance(float3 wi, float3 wo, float3 Ng, float3 Ns)
{
    // Radiance-mode correction for reflected directions pointing away from the surface.
    float wiNg = dot(wi, Ng);
    float woNg = dot(wo, Ng);
    float wiNs = dot(wi, Ns);
    float woNs = dot(wo, Ns);

    if (wiNg <= 0.0 || woNg <= 0.0 || wiNs <= 0.0 || woNs <= 0.0)
    {
        return 0.0;
    }

    float denominator = wiNg * woNs;
    if (denominator <= 1e-8)
    {
        return 0.0;
    }

    float correction = (wiNs * woNg) / denominator;
    return min(correction, 4.0);
}

float PDF_SunCone(bool isTwinSun)
{
    
    float cosThetaMax = cos(isTwinSun ? END_TWIN_SUN_RADIUS : (inEnd ? END_SUN_RADIUS : SUN_RADIUS));

    return 1.0 /
        (2.0 * PI * (1.0 - cosThetaMax));
}

float PDF_twinSunCone()
{
    float cosThetaMax = cos(END_TWIN_SUN_RADIUS);

    return 1.0 /
        (2.0 * PI * (1.0 - cosThetaMax));
}

float3 getDirectionToSun()
{
   

    if (SUN_AZIMUTH == 0.0 && SUN_ZENITH == 0.0)
    {
        return g_view.directionToSun;
    }
    return rotateBySunAngle(g_view.directionToSun);

}
float3 getUnderwaterDirectionToSun()
{
   

    if (SUN_AZIMUTH == 0.0 && SUN_ZENITH == 0.0)
    {
        return g_view.underwaterDirectionToSun;
    }
    return rotateBySunAngle(g_view.underwaterDirectionToSun);

}

float4 getMediaExtinction(int medium) {

    return g_view.mediaExtinction[medium];
}

float3 getScattering()
{
    return g_view.primaryMediaScattering;
}

float3 getMediaAbsorption()
{
    return g_view.primaryMediaAbsorption;
}

float3 getMediaPrimaryExtinction()
{
    return g_view.primaryMediaExtinction;
}
float3 calcTransmittance(float distance, float3 extinction)
{
	return exp(-extinction * distance);
}
float calcDensityModifier(in float3 position)
{
	float densityModifier = 1;
	if (!g_view.cameraIsUnderWater)
	{
        // We only use height fog when the camera is in the air
        densityModifier = saturate(mad(position.y, g_view.heightToFogScale, g_view.heightToFogBias));
		
	}
	return densityModifier;
}

// From Raytracing Gems 
// Clean ray offset that avoids self intersection
float3 offset_ray(const float3 p, const float3 n)
{
    static const float origin = 1.0f / 32.0f;
    static const float float_scale = 1.0f / 65536.0f;
    static const float int_scale = 256.0f;

    int3 of_i = int3(int_scale * n.x, int_scale * n.y, int_scale * n.z);

    float3 p_i = float3(
        asfloat(asint(p.x) + ((p.x < 0) ? -of_i.x : of_i.x)),
        asfloat(asint(p.y) + ((p.y < 0) ? -of_i.y : of_i.y)),
        asfloat(asint(p.z) + ((p.z < 0) ? -of_i.z : of_i.z)));

    return float3(abs(p.x) < origin ? p.x + float_scale * n.x : p_i.x,
        abs(p.y) < origin ? p.y + float_scale * n.y : p_i.y,
        abs(p.z) < origin ? p.z + float_scale * n.z : p_i.z);

}

float saturatedLinearRemapZeroToOne(in float value, in float zeroValue, in float oneValue)
{
    return saturate(mad(value, 1.f / (oneValue - zeroValue), -zeroValue / (oneValue - zeroValue)));
}


float getBiomeAdjustedRainLevel()
{
    if (isInNether() || isInEnd()) return 0.0;
    
    return min(g_view.rainLevel, g_view.skyColorBlend);
}

    float PhaseDraine(float cosTheta, float g, float alpha)
{
    float g2 = g * g;
    float denom = 1.0 + g2 - 2.0 * g * cosTheta;

    float normalization =
        1.0 + alpha * (1.0 + 2.0 * g2) / 3.0;

    return
        (1.0 - g2) * (1.0 + alpha * cosTheta * cosTheta) /
        (4.0 * PI * normalization *
         pow(max(denom, 1e-6), 1.5));
}

float DrainePhase(float cosTheta, float g, float alpha)
{
    float piFactor = 1.0 / (4.0 * PI);
    float gSquared = g * g;
    float numerator1 = 1 - gSquared;
    float denom1 = (1 - gSquared - (g * 2) * cosTheta);
    float numerator2 = 1 + (alpha * (cosTheta * cosTheta));
    float denom2 = 1 * alpha * (1 + 2 * gSquared) / 3.0;
    return piFactor * (numerator1 / denom1) * (numerator2 / denom2);
}



uint readAccumulationFrameIdx() { return outputBufferToneMappingHistogram[uint2(0,0)]; }
void storeAccumulationFrameIdx(uint frameIdx) { outputBufferToneMappingHistogram[uint2(0,0)] = frameIdx; }

// FPS
float readAverageFps() { return outputBufferToneCurve[uint2(1,0)]; }
void storeAverageFps(float fps) { outputBufferToneCurve[uint2(1,0)] = fps; }

// Last Frame Timestamp
float readLastFrameTimestamp() { return outputBufferToneCurve[0..xx]; }
void storeLastFrameTimestamp(float timestamp) { outputBufferToneCurve[0..xx] = timestamp; }

// Accumulation Start Timestamp
float readAccumulationStartTimestamp() { return outputBufferToneCurve[uint2(2,0)]; }
void storeAccumulationStartTimestamp(float timestamp) { outputBufferToneCurve[uint2(2,0)] = timestamp; }


#endif