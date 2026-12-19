// This is from the MCRTX Shader template project https://github.com/veka0/mcrtx-shader-template?tab=readme-ov-file 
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
#ifndef __RENDERER_HLSL__
    #define __RENDERER_HLSL__

    #include "Generated/Signature.hlsl"
    #include "Material.hlsl"
    #include "Util.hlsl"
    #include "Resampling.hlsl"
    #include "sky.hlsl"
    #include "tonemapping.hlsl"
    #include "brdf.hlsl"
    #include "water.hlsl"
    #include "fog.hlsl"
    #include "DirectLighting.hlsl"
    #include "RayReconstruction.hlsl"

    // Sun disk / point light shadow jitter. Takes the RNG by value so the caller's stream is unchanged.
    // Blue noise needs a distinct salt (pixel offset) per use so the sources stay decorrelated.
    float2 ShadowJitterXi(PathRNG rng, uint2 salt, uint bounce, uint sampleIndex)
    {
        float2 xi = NextFloat2(rng);
        #if ENABLE_RAY_RECONSTRUCTION && RR_BLUE_NOISE_SUN
            if (rrBlueNoiseActive())
            xi = SampleSTBN2(g_rrPixel + salt, bounce, sampleIndex);
        #endif
        return xi;
    }
    
    static const uint kBlueNoiseLayerMask = kBlueNoiseLayerCount - 1;

    uint GetBlueNoiseLayerIndex(uint2 pixelCoord, uint frameSeed) {
        return (pixelCoord.x + pixelCoord.y + frameSeed) & kBlueNoiseLayerMask;
    }

    float4 GetBlueNoiseValue(uint2 pixelCoord) {
        uint layerIndex = GetBlueNoiseLayerIndex(pixelCoord, g_view.frameCount);
        return LoadBlueNoise(pixelCoord, layerIndex);
    }

    struct LightData
    {
        float3 color;
        float intensity;
        bool isLarge;
    };

    LightData UnpackLight(uint packedData)
    {
        LightData lightData;
        lightData.isLarge = (packedData >> 24) & 0x80;
        lightData.color = float3(
        (float)((packedData >> 24) & 0x7f) / 127.0,
        (float)((packedData >> 16) & 0xff) / 255.0,
        (float)((packedData >> 8) & 0xff) / 255.0);
        // The packed channels are treated as linear Rec.709 by the existing lighting.
        lightData.color = LinearSRGBToACEScg(lightData.color);
        lightData.intensity = (float)((packedData >> 0) & 0xff) / 255.0;
        return lightData;
    }
    float PointLightDistanceFade(float distanceSquared)
    {
        return 1.0;
    }

    float PointLightImportance(float3 color)
    {
        // Keep nonzero contributions sampleable even for near-zero luminance.
        float maxChannel = max(abs(color.r), max(abs(color.g), abs(color.b)));
        return max(luminanceACES(color), 1e-4 * maxChannel);
    }

    float3 PointLightSpecular(float3 N, float3 V, float3 L, float3 F0, float roughness, float NdotV, float viewMasking, out float3 fresnel)
    {
        float3 H = normalize(V + L);
        float NdotL = max(dot(N, L), 0.0);
        float NdotH = max(dot(N, H), 0.0001);
        float VdotH = max(dot(V, H), 0.0001);
        fresnel = fresnelSchlick(VdotH, F0);
        float distribution = D_GGX(NdotH, roughness * roughness);
        float geometry = viewMasking * G1_SmithGGX(NdotL, roughness);
        return fresnel * distribution * geometry / max(4.0 * NdotV * NdotL, 1e-6);
    }

    float PointLightTarget(LightInfo lightInfo, SurfaceInfo surface, float3 N, float3 ng, float3 V,
    float diffuseWeight, float NdotV, float viewMasking, out float3 specular, out float3 fresnel)
    {
        specular = 0.0;
        fresnel = 0.0;
        LightData lightData = UnpackLight(lightInfo.packedData);
        float3 toLight = float3(lightInfo.position) - surface.position;
        float distanceSquared = dot(toLight, toLight);
        float distanceFade = PointLightDistanceFade(distanceSquared);
        if (distanceFade <= 0.0) return 0.0;
        float3 lightDirection = toLight * rsqrt(max(distanceSquared, 1e-6));
        float NdotL = max(dot(N, lightDirection), 0.0);
        if (NdotL <= 0.0 || dot(ng, lightDirection) <= 0.0) return 0.0;

        specular = PointLightSpecular(N, V, lightDirection, surface.F0, surface.roughness, NdotV, viewMasking, fresnel);
        float3 diffuse = (1.0 - fresnel) * surface.color * (1.0 - surface.metalness) * diffuseWeight / PI;
        // Keep support for contributions missed by the approximate diffuse target.
        float targetBRDF = PointLightImportance(lightData.color * (max(diffuse + specular, 0.0) + 1e-4));
        return targetBRDF * lightData.intensity * POINT_LIGHT_INTENSITY *
        NdotL * distanceFade / max(distanceSquared, 1e-4);
    }

    float3 SampleSSSExitPointLight(float3 position, float3 normal, uint bounce, inout PathRNG rng)
    {
        uint lightCount = min(g_view.cpuLightsCount, 98304u);
        if (lightCount == 0) return 0.0;
        uint candidateCount = min(lightCount, uint(bounce == 0 ? RIS_LIGHT_CANDIDATE_COUNT : RIS_LIGHT_CANDIDATE_COUNT_INDIRECT));
        Reservoir reservoir;
        InitReservoir(reservoir);
        LightInfo selectedLight;
        selectedLight.position = 0.0;
        selectedLight.packedData = 0;
        float selectedTarget = 0.0;

        [loop]
        for (uint candidate = 0; candidate < candidateCount; ++candidate)
        {
            uint index = min(uint(NextFloat(rng) * lightCount), lightCount - 1u);
            LightInfo candidateLight = inputLightsBuffer[index];
            LightData data = UnpackLight(candidateLight.packedData);
            float3 toLight = float3(candidateLight.position) - position;
            float distanceSquared = dot(toLight, toLight);
            float3 lightDirection = toLight * rsqrt(max(distanceSquared, 1e-6));
            float target = PointLightImportance(data.color) * data.intensity *
            max(dot(normal, lightDirection), 0.0) * PointLightDistanceFade(distanceSquared) /
            max(distanceSquared, 1e-4);
            if (UpdateReservoir(reservoir, index, target * float(lightCount), rng))
            {
                selectedLight = candidateLight;
                selectedTarget = target;
            }
        }
        if (reservoir.weightSum <= 0.0) return 0.0;
        FinalizeReservoir(reservoir, selectedTarget);

        LightData light = UnpackLight(selectedLight.packedData);
        float3 toLight = float3(selectedLight.position) - position;
        float distanceSquared = dot(toLight, toLight);
        float distance = sqrt(max(distanceSquared, 1e-6));
        float3 direction = toLight / distance;
        float cosine = max(dot(normal, direction), 0.0);
        float fade = PointLightDistanceFade(distanceSquared);
        if (reservoir.W <= 0.0 || cosine <= 0.0 || fade <= 0.0) return 0.0;

        RayDesc shadowRay;
        shadowRay.Origin = offset_ray(position, normal);
        shadowRay.TMin = 0.0;
        shadowRay.TMax = max(distance - 0.55, 0.0);
        float3 shadowedColor = 0.0;
        [loop]
        for (uint sampleIndex = 0; sampleIndex < POINT_LIGHT_SHADOW_SAMPLES; ++sampleIndex)
        {
            shadowRay.Direction = randConeJitter(direction, POINT_LIGHT_SHADOW_RADIUS,
            ShadowJitterXi(rng, uint2(211u, 43u), bounce, sampleIndex));
            NextFloat2(rng);
            if (shadowRay.TMax > shadowRay.TMin)
            {
                shadowPayload shadow;
                TraceShadowRay(shadowRay, shadow);
                shadowedColor += ApplyGlassTransmission(light.color, shadow.glassTransmission) * shadow.transmission;
            }
            else shadowedColor += light.color;
        }
        return shadowedColor * (light.intensity * POINT_LIGHT_INTENSITY * cosine * fade * reservoir.W /
        (PI * max(distanceSquared, 1e-4) * float(POINT_LIGHT_SHADOW_SAMPLES)));
    }


    struct RayState
    {
        RayDesc rayDesc;
        float3 color;
        float3 throughput;
        float3x3 colorTransfer;
        bool hasGlassTransfer;
        float distance;
        float3 motion;
        float primaryParallaxOffset;
        uint instanceMask; // 8 bits, see INSTANCE_MASK macros in Constants.hlsl
        bool hitWater;
        bool inUnderwaterGlass;
        bool inSSSMedium;
        float sssMediumThickness;
        float3 sssSlabOrigin;
        float3 sssSlabNormal;
        uint sssSlabInstance;
        uint sssSlabQuad;
        float3 sssSigmaS;
        float3 sssSigmaT;
        bool scattered;
        float lobeRoughness; // roughness of the lobe that picked the current direction (0 = camera ray or mirror)
        bool lobeIsDiffuse;

        void Init()
        {
            color = 0;
            throughput = 1;
            colorTransfer = float3x3(1, 0, 0, 0, 1, 0, 0, 0, 1);
            hasGlassTransfer = false;
            distance = 0;
            motion = 0;
            primaryParallaxOffset = 0;
            instanceMask = 0xff & ~INSTANCE_MASK_SUN_OR_MOON;
            hitWater = false;
            inUnderwaterGlass = false;
            inSSSMedium = false;
            sssMediumThickness = 0;
            sssSlabOrigin = 0;
            sssSlabNormal = 0;
            sssSlabInstance = 0;
            sssSlabQuad = 0;
            sssSigmaS = 0;
            sssSigmaT = 0;
            scattered = false;
            lobeRoughness = 0;
            lobeIsDiffuse = false;
        }

        float3 ApplyThroughput(float3 radiance)
        {
            float3 weighted = throughput * radiance;
            return hasGlassTransfer ? mul(colorTransfer, weighted) : weighted;
        }

        float MaxThroughput()
        {
            float3 bound = throughput;
            return max(bound.x, max(bound.y, bound.z));
        }

        void ApplyGlassTint(float3 tint)
        {
            // Keep the filter in path order: it acts on later incident radiance,
            // not on the already accumulated camera-side throughput.
            float3x3 weight = float3x3(throughput.x, 0, 0, 0, throughput.y, 0, 0, 0, throughput.z);
            float3x3 filter = float3x3(tint.x, 0, 0, 0, tint.y, 0, 0, 0, tint.z);
            float3x3 glass = mul(sRGB_to_AP1, mul(filter, AP1_to_sRGB));
            colorTransfer = hasGlassTransfer ? mul(colorTransfer, mul(weight, glass)) : mul(weight, glass);
            throughput = 1.0;
            hasGlassTransfer = true;
        }
    };

    

    float SunBlendWeight(float3 sunDirection)
    {
        float width = max(DAY_NIGHT_BLEND_HEIGHT, 1e-4);
        return inEnd ? 1.0 : smoothstep(-width, width, sunDirection.y);
    }

    float4 GetCelestialDirectLightColor(float3 position, float3 direction, bool isMoon, inout PathRNG rng)
    {
        if (isMoon) return MOON_COLOR;
        return GetSunDirectLightColor(position, direction, rng);
    }

    float GetMainSurfaceLightIntensity(float4 color)
    {
        return inEnd ? exp2(3.0 * color.a) : exp2(color.a * SUN_INTENSITY);
    }

    void RenderSky(inout RayState rayState, in RayDesc ray, inout PathRNG rng, bool isPrimaryRay, int bounce)
    {
        if (all(rayState.throughput == 0)) return;
        
        float3 sunDir =  inEnd ? END_SUN_DIRECTION : getTrueDirectionToSun();
        float3 moonDir = getTrueDirectionToMoon();

        float sunFade = saturate(sunDir.y);
        float moonFade = saturate(moonDir.y);

        float3 mainLightDir = sunDir;

        float4 sunColor = inEnd ? float4(END_SUN_COLOR, END_SUN_INTENSITY) : NOON_SUN_COLOR;
        
        float sunEv = inEnd ? 1.0 * exp2( 0.03 * sunColor.a) : 1.0 * exp2(sunColor.a * SUN_INTENSITY);
        float skyLuminanceMult = inEnd ? END_RAYLEIGH_MULT : RAYLEIGH_MULT;
        float3 sunLuminance = inEnd ? 0.00000085 * exp2( sunColor.a * SUN_INTENSITY) : 0.00045 * exp2( sunColor.a * SUN_INTENSITY);
        float sunStrength = luminance( sunColor.rgb * sunLuminance);
        #if SKY_MULTISCATTER_MODE == 0
        if (!inEnd)
        {
            float4 moonColor = MOON_COLOR;
            float moonStrength = luminance(moonColor.rgb * (0.0035 * exp2(moonColor.a * SUN_INTENSITY)));
            sunStrength = lerp(moonStrength, sunStrength, SunBlendWeight(sunDir));
        }
        #endif
        mainLightDir =  sunDir;
        // The atmosphere function adds the planet radius internally; pass the
        // existing 1000-meter offset converted to kilometers.
        float minSunIntensity = 1.248;

        sunStrength = max(sunStrength, minSunIntensity); // This allows for the sun to have an effect on the sky even after sunset
        
        // Calculate nighttime indirect boost separately - only applied to indirect contribution, not sky rendering
        
        float3 worldPos = float3(0,500,0);
        float3 rayOriginKm = worldPos * 0.001;

        // Stars and the moon disc are tiny and very bright. A glossy or diffuse bounce finds them only by
        // chance, so they turn into glitter that hardly adds any light; such bounces see the star field's
        // mean instead, and the moon only through its direct light sample (as the sun). Mirror-like
        // bounces (still water, glass) keep both.
        #if PREFILTER_SKY_ON_ROUGH_BOUNCES
            float skyDetail = isPrimaryRay ? 1.0 : 1.0 - smoothstep(0.05, 0.15, rayState.lobeRoughness);
        #else
            float skyDetail = 1.0;
        #endif

        float3 finalColor = RenderHillaireAnalytical(
        rayOriginKm,
        rayState.rayDesc.Direction,
        mainLightDir,
        sunStrength,
        rng,skyDetail,isPrimaryRay);
        

        #if WHITE_FURNACE == 1
            finalColor = float3(1.0.xxx);
        #endif
        
        rayState.color += rayState.ApplyThroughput(finalColor);
    }

    void RenderVanilla(HitInfo hitInfo, inout RayState rayState, inout PathRNG rng, in float3 totalRadiance, in float3 directLight, in float3 rayColor, inout float firstHitDist, int bounceCount, in RayDesc ray)
    {
        
        ObjectInstance objectInstance = objectInstances[hitInfo.objectInstanceIndex];
        GeometryInfo geometryInfo = GetGeometryInfo(hitInfo, objectInstance);
        SurfaceInfo surfaceInfo = MaterialVanilla(hitInfo, geometryInfo, objectInstance);
        const bool isBlockBreakingOverlay = objectInstance.flags == (kObjectInstanceFlagAlphaTestThresholdHalf | kObjectInstanceFlagTextureAlphaControlsVertexColor);
        
        /*
        if (isBlockBreakingOverlay) {
            // Game does some fuckery and doesnt exactly provide the correct vertex positions. Why? I have no idea
            // Constructs motion vectors off the hit positions and previous frame transforms
            
            surfaceInfo.position = rayState.rayDesc.Origin + rayState.rayDesc.Direction * hitInfo.rayT;
            surfaceInfo.prevPosition = surfaceInfo.position + g_view.previousToCurrentCameraPosWorldSpace + g_view.previousViewOriginSteveSpace - g_view.viewOriginSteveSpace;
        }
        */
        #if WHITE_FURNACE == 1
            float3 direction = normalize(rayState.rayDesc.Direction);
            float3 V = -direction;
            float3 N =  surfaceInfo.normal;
            float3 ng = normalize(mul(geometryInfo.modelSpaceGeometryNormal, (float3x3)objectInstance.modelToWorld));
            // normal flipping 
            if(dot(ng,V) < 0.0)
            {
                ng = -ng;
            }
            if(dot(N,V) < 0.0)
            {
                N = -N;
            }
            float3 effectiveH = normalize(lerp(N, N + V, surfaceInfo.roughness * surfaceInfo.roughness));
            float3 kS = fresnelSchlick(max(dot(V,effectiveH), 0.001), surfaceInfo.F0);
            float3 T; float3 B;
            BuildOrthonormalBasis(N, T, B);
            float3 tangentView = float3(dot(V, T),dot(V, B),dot(V, N));

            
            

            float specularProbability = saturate(luminanceACES(kS));
            

            float diffuseWeight = max(luminanceACES(surfaceInfo.color), 0.0);
            float specularWeight = specularProbability;
            float diffuseContribution =
            (1.0 - specularProbability) * diffuseWeight;

            specularProbability =
            specularWeight /
            max(specularWeight + diffuseContribution, 1e-5);

            specularProbability = clamp(specularProbability, 0.04, 0.96);
            #if ENABLE_RAY_RECONSTRUCTION && !RR_PSR
                if (g_rrActive && bounceCount == 0)
                specularProbability = min(specularProbability,
                1.0f - RR_PRIMARY_MIN_DIFFUSE_PROBABILITY);
            #endif
            specularProbability = lerp(
            specularProbability,
            1.0,
            surfaceInfo.metalness
            );

            float xi_lobe = NextFloat(rng);
            float3 nextDirection;
            rayState.lobeIsDiffuse = false;
            if (xi_lobe < specularProbability)
            {
                float2 XiSpecular = NextFloat2(rng);
                float3 microfacetNormal = SampleVNDFGGX(tangentView, surfaceInfo.roughness * surfaceInfo.roughness, XiSpecular); 
                float3 tangentReflDir = reflect(-tangentView, microfacetNormal); 
                nextDirection = normalize(tangentReflDir.x * T +tangentReflDir.y * B +tangentReflDir.z * N);
                float3 H = normalize(microfacetNormal.x * T + microfacetNormal.y * B + microfacetNormal.z * N); 
                
                if (dot(N, nextDirection) > 0.0)
                {
                    float3 specWeight = specularBRDFGGX(N, nextDirection, V, surfaceInfo.F0, H, surfaceInfo.roughness, specularProbability);
                    rayState.throughput *= specWeight;
                    rayState.rayDesc.Direction = nextDirection;
                }
                else
                {
                    rayState.throughput = float3(0.0, 0.0, 0.0);
                }
            }
            else
            {
                rayState.lobeIsDiffuse = true;
                float2 XiDiffuse = NextFloat2(rng);
                #if DIFFUSE_METHOD == 1
                    float3 T, B;
                    BuildOrthonormalBasis(N, T, B);
                    float3 wo_local = float3(dot(V, T),dot(V, B),dot(V, N));

                    float4 EONSample = sample_EON(wo_local,surfaceInfo.roughness,XiDiffuse.x,XiDiffuse.y);
                    float3 wi_local = EONSample.xyz;
                    float localDiffusePdf = max(EONSample.w, 1e-4);
                    nextDirection =T * wi_local.x + B * wi_local.y + N * wi_local.z;

                    nextDirection = normalize(nextDirection);
                    float rawNdotL = dot(N, nextDirection);
                    if (rawNdotL <= 0.0)
                    {
                        rayState.throughput = 0;
                    }
                    float NdotL_d = max(dot(N, nextDirection), 0.0001); 
                    float NdotV_d = max(dot(N, V), 0.0001); 
                    float3 H = normalize(V + nextDirection); 
                    float VdotH_d = max(dot(V, H), 0.0001);
                    float LdotH = max(dot(nextDirection,H), 0.001);
                    float3 rho = surfaceInfo.color * (1.0 - surfaceInfo.metalness);
                    float3 F = fresnelSchlick(LdotH, surfaceInfo.F0);
                    float3 diffuseBRDF = (1.0 - F) * f_EON(rho, surfaceInfo.roughness, wi_local, wo_local, USE_ACCURATE_DIFFUSE_BRDF); 
                    
                    float3 weight_d = ((diffuseBRDF * NdotL_d) / (localDiffusePdf * max(1.0 - specularProbability, 1e-4))); 
                    rayState.rayDesc.Direction = nextDirection;
                    rayState.throughput *= weight_d; 
                #elif DIFFUSE_METHOD == 2
                    nextDirection = CosineHemisphereSampling(XiDiffuse, N); 
                    rayState.throughputr *= diffuseBRDFHammonConserving(N, nextDirection, V, surfaceInfo.color, surfaceInfo.metalness,surfaceInfo.roughness, surfaceInfo.F0, specularProbability); 
                    rayState.rayDesc.Direction = nextDirection;
                #else
                    // Default to Lambertian if no method is specified
                    nextDirection = CosineHemisphereSampling(XiDiffuse, N); 
                    rayState.rayDesc.Direction = nextDirection;
                    rayState.throughput *= diffuseBRDFLambert(N, nextDirection, V, surfaceInfo.color, surfaceInfo.metalness,surfaceInfo.roughness, surfaceInfo.F0, specularProbability); 
                #endif  
            }

            rayState.rayDesc.Origin = offset_ray(surfaceInfo.position, ng);
            rayState.distance += hitInfo.rayT;
            rayState.motion += surfaceInfo.position - surfaceInfo.prevPosition;
        #else
            bool inWater = rayState.hitWater;
            bool isWater = hitInfo.materialType == MATERIAL_TYPE_WATER; 
            bool applyGlassTint = false;
            float3 glassTint = 1.0;

            float2 Xi = NextFloat2(rng);
            float2 XiSpec = NextFloat2(rng);
            float2 XiDiffuse = NextFloat2(rng);
            

            #if ENABLE_RAY_RECONSTRUCTION && RR_BLUE_NOISE_SPECULAR
                if (rrBlueNoiseActive())
                Xi = SampleSTBN2(g_rrPixel + uint2(31u, 89u), uint(bounceCount), 0u);
            #endif

            #if ENABLE_RAY_RECONSTRUCTION && RR_BLUE_NOISE_SPECULAR
                if (rrBlueNoiseActive())
                XiSpec = SampleSTBN2(g_rrPixel + uint2(73u, 151u), uint(bounceCount), 0u);
            #endif
            
            #if ENABLE_RAY_RECONSTRUCTION && RR_BLUE_NOISE_DIFFUSE
                if (rrBlueNoiseActive())
                XiDiffuse = SampleSTBN2(g_rrPixel, uint(bounceCount), 0u);
            #endif
            float3 sunDir =  inEnd ? END_SUN_DIRECTION : getTrueDirectionToSun();
            float3 moonDir = inEnd ? -sunDir : getTrueDirectionToMoon();
            float sunWeight = SunBlendWeight(sunDir);
            float3 direction = normalize(rayState.rayDesc.Direction);
            float3 geometryPosition = surfaceInfo.position;
            float3 geometryPreviousPosition = surfaceInfo.prevPosition;
            bool useFlatWaterGuide = hitInfo.materialType == MATERIAL_TYPE_WATER && isUpscalingEnabled() && !g_rrActive;

            float parallaxHeight = 0.0f;
            float waterIOR = 1.333f;
            if (hitInfo.materialType == MATERIAL_TYPE_WATER) 
            {
                WaterMaterial waterMat;
                waterMat.SetUp(surfaceInfo, geometryInfo, objectInstance, direction, bounceCount, parallaxHeight);
                waterIOR = waterMat.IOR.x;
                if (bounceCount == 0) rayState.primaryParallaxOffset = useFlatWaterGuide ? 0.0 : parallaxHeight;
            }
            bool isCloud = objectInstance.flags & kObjectInstanceFlagClouds;
            if (hitInfo.materialType == MATERIAL_TYPE_OPAQUE || hitInfo.materialType == MATERIAL_TYPE_ALPHA_TEST) surfaceInfo.alpha = 1;

            float3 nextDirection;
            float lobeRoughness = 1.0f; // diffuse unless a reflection or refraction lobe is picked below
            bool lobeIsDiffuse = false;
            float3 transmission = 1.0; // Initialize transmission - tracks how much light passes through the surface
            float3 N = surfaceInfo.normal;
            float3 V = -direction;
            float3 ng = normalize(mul(geometryInfo.modelSpaceGeometryNormal, (float3x3)objectInstance.modelToWorld));
            float3 F0 = surfaceInfo.F0;
            // squared roughness for brdf calculations
            // Path regularization: after a rough bounce, a glossy lobe is widened to cut glossy-to-glossy fireflies
            bool isFullyOpaqueAlphaBlend = hitInfo.materialType == MATERIAL_TYPE_ALPHA_BLEND && surfaceInfo.alpha >= 0.9999f;
            bool isTransparentSurface = hitInfo.materialType == MATERIAL_TYPE_WATER || (hitInfo.materialType == MATERIAL_TYPE_ALPHA_BLEND && !isFullyOpaqueAlphaBlend);
            
            if (ROUGHNESS_REGULARIZATION > 0.0 && bounceCount > 0 && hitInfo.materialType != MATERIAL_TYPE_WATER && hitInfo.materialType != MATERIAL_TYPE_ALPHA_BLEND)
            surfaceInfo.roughness = max(surfaceInfo.roughness, ROUGHNESS_REGULARIZATION * rayState.lobeRoughness);
            float roughness = max(surfaceInfo.roughness * surfaceInfo.roughness, 0.0); 
            // view based normal flipping
            if(dot(ng,V) < 0.0)
            {
                ng = -ng;
            }
               if(dot(N,V) < 0.0)
            {
                N = -N;
            }

            // Keep the primary shading normal; use the flat geometry normal on later path bounces.
            // keep the bounces on transparents for refraction caustics
            
            if (bounceCount > 0 && !isTransparentSurface)
            {
                N = ng;
            }
            
            N = FixShadingNormal(ng, N);
            N = getBentNormal(ng, N, direction);


            

            // DLSS Ray Reconstruction guides of the primary surface (RayReconstruction.hlsl)
       
            if (bounceCount == 0) rrWritePrimarySurfaceGuide(surfaceInfo.position, ng, N, V, surfaceInfo.roughness, surfaceInfo.color, surfaceInfo.metalness, F0);
            
            
            // Build a tangent space basis for sampling the microfacit
            // VNDF expects a microfacit normal in tangent space 
            // I recommend using Zombye's VNDF as that is what im using
            float3 T; float3 B;
            BuildOrthonormalBasis(N, T, B);
            float3 tangentView = float3(dot(V, T),dot(V, B),dot(V, N));

            // This tip was from Jaekmichie
            // Sample the VNDF microfacit early before computing the specular path so you can use the exact microfacit for the probability
            // This helps with variance because it knows exactly what the surface is going to do
            // May also help energy conservation
            float3 microfacetNormal = SampleVNDFGGX(tangentView, surfaceInfo.roughness * surfaceInfo.roughness, XiSpec); 
            float3 tangentReflDir = reflect(-tangentView, microfacetNormal); 
            float3 H = normalize(microfacetNormal.x * T + microfacetNormal.y * B + microfacetNormal.z * N); 

            // Im rendering in ACEScg but you can just use a normal luminance function here
            // Compute Fresnel off the actual half vector that specular would be using
            // Then get the first probability by comparing the luminance of fresnel
            // There may be a better way to handle diffuse contribution instead of just the overal texture luminance but i havent reasearched far enough yet
            // you set the probability between 0.04 and 0.96 because of the typical F0 being 0.04 on most surfaces and that 0.04 gets filled in by fresnel
            // lerp towards 1.0 based on metalness since metals dont have a diffuse term
            float3 kS = fresnelSchlick(max(dot(V,H), 0.001), F0);
      
            float specularProbability = saturate(luminanceACES(kS));
            

            float diffuseWeight = max(luminanceACES(surfaceInfo.color), 0.0);
            float specularWeight = specularProbability;
            float diffuseContribution = (1.0 - specularProbability) * diffuseWeight;

            specularProbability = specularWeight /max(specularWeight + diffuseContribution, 1e-5);

            specularProbability = clamp(specularProbability, 0.04, 0.96);
           
   

            specularProbability = lerp(specularProbability,1.0,surfaceInfo.metalness);

            float alphaBlendOpacity = (surfaceInfo.alpha);

            
            // DLSS Ray Reconstruction: a polished metal's guides describe what it reflects (RayReconstruction.hlsl)
            if (bounceCount == 0 && !isTransparentSurface) rrReplacePrimarySurface(hitInfo.materialType, surfaceInfo, ng, N, V, 1.0, inWater, 0.0f);

            bool rayRefractedGoesInside = false;

            
            bool isAlphaTest = hitInfo.materialType == MATERIAL_TYPE_ALPHA_TEST;
            float sssDistance = isAlphaTest ? 0.15 : 0.35;
            bool isSSSVolume = surfaceInfo.subsurface > 0.0 && !isCloud && !isTransparentSurface && !inWater && (hitInfo.materialType == MATERIAL_TYPE_OPAQUE || hitInfo.materialType == MATERIAL_TYPE_ALPHA_TEST);


            // SSS takes a bit of diffuse energy
            // With the new random-walk model this likely doesnt need to be as harsh of a cutoff anymore
            // TODO: MAKE MAX PROBABILITY SETTING 
            float sssMaxProb = saturate(surfaceInfo.subsurface);
            float rrSSSAmount = 0.0;
            #if ENABLE_RAY_RECONSTRUCTION && RR_APPROXIMATE_SSS
                if (g_rrActive && isSSSVolume) rrSSSAmount = sssMaxProb;
            #endif
            float rrSSSNormalization = rrSSSAmount > 0.0 ? DisneySSSNormalization(dot(N, V), surfaceInfo.roughness) : 1.0;
            #if DISABLE_SSS_RANDOM_WALK
                float sssEnergyFraction = 0.0;
            #else
                float sssEnergyFraction = isSSSVolume ? sssMaxProb - rrSSSAmount : 0.0;
            #endif
            float sssProbability = (1.0 - specularProbability) * sssEnergyFraction;
            float diffuseProbability = isTransparentSurface ? 0.0f : max((1.0 - specularProbability), 1e-4);
            float diffuseEnergyScale = 1.0;
            float directDiffuseWeight = isTransparentSurface
            ? max((1.0f - specularProbability) * surfaceInfo.alpha, 1e-4)
            : diffuseEnergyScale;

            
            


            // block overlay needs to be handled separately
            // ray color and radiance must be computed separately along with the motion data
            if(isBlockBreakingOverlay)
            {

                rayColor = surfaceInfo.color;
                totalRadiance = 0;
                
                
                rayState.rayDesc.TMin = hitInfo.rayT;
                // Update other ray properties
                rayState.distance = saturate(hitInfo.rayT);
                rayState.motion = surfaceInfo.position - surfaceInfo.prevPosition;
                //if (bounceCount > 1) return;
                
            }
            else
            {
                if (isTransparentSurface && !isCloud)
                {
                    float eta = isWater
                        ? (inWater ? waterIOR : 1.0f / waterIOR)
                        : GlassInterfaceEta(hitInfo.frontFacing, inWater, waterIOR);

                    // DLSS Ray Reconstruction: still water and clear glass describe what they reflect or let through (RayReconstruction.hlsl)
                    if (bounceCount == 0)
                    {
                        SurfaceInfo guideSurface = surfaceInfo;
                        if (isWater) guideSurface.position = geometryPosition;
                        rrReplacePrimarySurface(hitInfo.materialType, guideSurface, ng, N, V, eta, inWater, isWater ? parallaxHeight : 0.0f);
                    }
                    #if RR_TRANSPARENT_GUIDES
                        // DLSS Ray Reconstruction: guides for what the pixel shows through the surface (RayReconstruction.hlsl)
                        if (bounceCount == 0) rrWriteTransparentPrimaryGuide(isWater ? geometryPosition : surfaceInfo.position, ng, N, V, surfaceInfo.roughness, surfaceInfo.color, surfaceInfo.alpha, eta, isWater);
                    #endif
                    if (bounceCount == 0 && isWater)
                    rrWriteWaterReflectionGuide(geometryPosition, geometryPreviousPosition, ng, N, direction);
                    float alpha = max(roughness, 0.0001f);
                    float3 microfacetNormalTS = SampleVNDFGGX(tangentView, alpha, XiSpec);
                    float3 microfacetNormal = normalize(microfacetNormalTS.x * T + microfacetNormalTS.y * B + microfacetNormalTS.z * N);

                    float cosThetaT;
                    float F_diel = DielectricFresnel(max(dot(V, microfacetNormal), 0.0f), eta, cosThetaT);
                    float opacity = saturate(surfaceInfo.alpha);
                    float reflectionProbability = F_diel;
                    #if ENABLE_RAY_RECONSTRUCTION && RR_WATER_REFLECTION_SAMPLING && !RR_PSR
                        if (g_rrActive && bounceCount == 0)
                        reflectionProbability = max(F_diel, 0.5f);
                    #endif
                    float transmissionProbability = (1.0f - reflectionProbability) * (1.0f - opacity);

                    if (Xi.x < reflectionProbability)
                    {
                        nextDirection = reflect(direction, microfacetNormal);
                        lobeRoughness = surfaceInfo.roughness;
                        rayColor *= F_diel / reflectionProbability;
                        if (dot(N, nextDirection) <= 0.0f || dot(ng, nextDirection) <= 0.0f)
                        {
                            rayColor = 0.0;
                        }
                        else
                        {
                            rayColor *= G1_SmithGGX(dot(N, nextDirection), surfaceInfo.roughness);
                        }
                    }
                    else if (Xi.x < reflectionProbability + transmissionProbability)
                    {
                        nextDirection = refract(direction, microfacetNormal, eta);
                        lobeRoughness = surfaceInfo.roughness;
                        rayColor *= (1.0f - F_diel) / (1.0f - reflectionProbability);
                        if (dot(nextDirection, nextDirection) < 1e-6f ||
                        dot(N, nextDirection) >= 0.0f || dot(ng, nextDirection) >= 0.0f)
                        {
                            rayColor = 0.0;
                        }
                        else
                        {
                            float masking = G1_SmithGGX(-dot(N, nextDirection), surfaceInfo.roughness);
                            // Radiance transport scales by (etaIncident / etaTransmitted)^2.
                            rayColor *= masking * eta * eta;
                            if (!isWater)
                            {
                                glassTint = GetAlphaBlendTransmissionTint(surfaceInfo.color);
                                applyGlassTint = true;
                            }
                            if (isWater)
                            {
                                rayState.hitWater = !inWater;
                            }
                           
                        }
                    }
                    else
                    {
                        lobeIsDiffuse = true;
                        nextDirection = CosineHemisphereSampling(XiDiffuse, N);
                        if (dot(ng, nextDirection) <= 0.0f)
                        {
                            rayColor = 0.0;
                        }
                        else
                        {
                            rayColor *= diffuseBRDFLambert(N, nextDirection, V, surfaceInfo.color, surfaceInfo.metalness, surfaceInfo.roughness, surfaceInfo.F0, 0.0f) / (1.0f - reflectionProbability);
                        }
                    }
                }
                else if (Xi.x < specularProbability)
                {
                    nextDirection = normalize(tangentReflDir.x * T +tangentReflDir.y * B +tangentReflDir.z * N);
                    rayColor *= specularBRDFGGX(N, nextDirection, V, F0,H, surfaceInfo.roughness, specularProbability);
                    if (dot(ng, nextDirection) <= 0.0) rayColor = 0.0;
                    
                    lobeRoughness = surfaceInfo.roughness;
                }
                else
                { 
                    lobeIsDiffuse = true;
                    #if DIFFUSE_METHOD == 1
                        float3 T, B;
                        BuildOrthonormalBasis(N, T, B);
                        float3 wo_local = float3(dot(V, T),dot(V, B),dot(V, N));

                        float4 EONSample = sample_EON(wo_local,surfaceInfo.roughness,XiDiffuse.x,XiDiffuse.y);
                        float3 wi_local = EONSample.xyz;
                        float localDiffusePdf = max(EONSample.w, 1e-4);
                        nextDirection =T * wi_local.x + B * wi_local.y + N * wi_local.z;

                        nextDirection = normalize(nextDirection);
                        float rawNdotL = dot(N, nextDirection);
                        if (rawNdotL <= 0.0)
                        {
                            rayColor = 0.0;
                        }
                        float NdotL_d = max(dot(N, nextDirection), 0.0001); 
                        float NdotV_d = max(dot(N, V), 0.0001); 
                        float3 H = normalize(V + nextDirection); 
                        float VdotH_d = max(dot(V, H), 0.0001);
                        float LdotH = max(dot(nextDirection,H), 0.001);
                        float3 rho = surfaceInfo.color * (1.0 - surfaceInfo.metalness);
                        float3 F = fresnelSchlick(LdotH, surfaceInfo.F0);
                        float3 diffuseBRDF = (1.0 - F) * f_EON(rho, surfaceInfo.roughness, wi_local, wo_local, USE_ACCURATE_DIFFUSE_BRDF) * diffuseEnergyScale; 
                        if (rrSSSAmount > 0.0)
                        diffuseBRDF = EvaluateRRSSSDiffuse(N, nextDirection, V, rho, surfaceInfo.roughness, F0, rrSSSAmount, rrSSSNormalization);
                        
                        float3 weight_d = ((diffuseBRDF * NdotL_d) / (localDiffusePdf * max(diffuseProbability, 1e-4))); 

                        rayColor *= weight_d; 
                    #elif DIFFUSE_METHOD == 2
                        nextDirection = CosineHemisphereSampling(XiDiffuse, N); 
                        float3 diffuseWeight = diffuseBRDFHammonConserving(N, nextDirection, V, surfaceInfo.color, surfaceInfo.metalness,surfaceInfo.roughness, surfaceInfo.F0, 1.0 - diffuseProbability);
                        diffuseWeight *= diffuseEnergyScale;
                        if (rrSSSAmount > 0.0)
                        {
                            float NdotL = max(dot(N, nextDirection), 0.0);
                            float3 rho = surfaceInfo.color * (1.0 - surfaceInfo.metalness);
                            diffuseWeight = EvaluateRRSSSDiffuse(N, nextDirection, V, rho, surfaceInfo.roughness, F0, rrSSSAmount, rrSSSNormalization) *
                            NdotL / (max(PDF_CosineHemisphere(NdotL), 1e-8) * max(diffuseProbability, 1e-4));
                        }
                        rayColor *= diffuseWeight;
                    #else
                        // Default to Lambertian if no method is specified
                        nextDirection = CosineHemisphereSampling(XiDiffuse, N); 
                        float3 diffuseWeight = diffuseBRDFLambert(N, nextDirection, V, surfaceInfo.color, surfaceInfo.metalness,surfaceInfo.roughness, surfaceInfo.F0, 1.0 - diffuseProbability);
                        diffuseWeight *= diffuseEnergyScale;
                        if (rrSSSAmount > 0.0)
                        {
                            float NdotL = max(dot(N, nextDirection), 0.0);
                            float3 rho = surfaceInfo.color * (1.0 - surfaceInfo.metalness);
                            diffuseWeight = EvaluateRRSSSDiffuse(N, nextDirection, V, rho, surfaceInfo.roughness, F0, rrSSSAmount, rrSSSNormalization) *
                            NdotL / (max(PDF_CosineHemisphere(NdotL), 1e-8) * max(diffuseProbability, 1e-4));
                        }
                        rayColor *= diffuseWeight;
                    #endif  
                    
                }

                float sunRadius = inEnd ? END_SUN_RADIUS : SUN_RADIUS;
                for (int lightIndex = 0; lightIndex < 2; ++lightIndex)
                {
                    bool isMoon = lightIndex == 1;
                    float lightWeight = isMoon ? 1.0 - sunWeight : sunWeight;
                    if (lightWeight <= 0.0) continue;
                    float3 lightDirection = isMoon ? moonDir : sunDir;
                    float4 lightColor = GetCelestialDirectLightColor(surfaceInfo.position, lightDirection, isMoon, rng);
                    if (!any(lightColor.rgb > 0.0)) continue;
                    float lightIntensity = GetMainSurfaceLightIntensity(lightColor);
                    DirectLight light = sampleDirectLightData(lightDirection, lightColor.rgb, lightIntensity, sunRadius, true, surfaceInfo, geometryPosition, N, ng, V, directDiffuseWeight, rrSSSAmount, rrSSSNormalization, rng, inWater, false, ShadowJitterXi(rng, uint2(97u, 19u), uint(bounceCount), 0u));
                    totalRadiance += lightWeight * light.radiance;
                }

                #if USE_END_TWIN_SUNS
                    // sample the twin sun direction for the end
                    if(inEnd)
                    {
                        float twinSunEV = 1.0 * exp2(END_TWIN_SUN_INTENSITY);
                        DirectLight twinSunLight = sampleDirectLightData(END_TWIN_SUN_DIRECTION, END_TWIN_SUN_COLOR, twinSunEV, END_TWIN_SUN_RADIUS, true, surfaceInfo, geometryPosition, N, ng, V, directDiffuseWeight, rrSSSAmount, rrSSSNormalization, rng, inWater, true, ShadowJitterXi(rng, uint2(173u, 61u), uint(bounceCount), 0u));
                        totalRadiance += twinSunLight.radiance;
                    }
                    
                #endif // USE_END_TWIN_SUNS
                
                
                // Apply emissive lighting.
                // TODO, move this to surface Info later
                float3 emissiveColor = surfaceInfo.color;
                float emissionEV = 1.0 * exp2(EMISSION_STENGTH);
                float3 emission = emissiveColor * surfaceInfo.emissive * emissionEV;
                totalRadiance += emission;

                uint mediaType = objectInstance.offsetPack5 >> 8; // See MEDIA_TYPE macros in Constants.hlsl.
                
                
                
                if (g_view.cpuLightsCount > 0)
                {
                    uint lightCount = min(g_view.cpuLightsCount, 98304u);
                    uint candidateCount = min(lightCount, uint(bounceCount == 0 ? RIS_LIGHT_CANDIDATE_COUNT : RIS_LIGHT_CANDIDATE_COUNT_INDIRECT));
                    Reservoir lightReservoir;
                    InitReservoir(lightReservoir);
                    float NdotView = max(dot(N, V), 0.0001);
                    float viewMasking = G1_SmithGGX(NdotView, surfaceInfo.roughness);
                    LightInfo selectedLight;
                    selectedLight.position = 0.0;
                    selectedLight.packedData = 0;
                    float selectedTarget = 0.0;
                    #if RIS_LIGHT_SELECTION_MODE == 0
                        float3 selectedSpecular = 0.0;
                        float3 selectedFresnel = 0.0;
                    #endif

                    [loop]
                    for (uint candidate = 0; candidate < candidateCount; ++candidate)
                    {
                        float candidateXi = NextFloat(rng);
                        #if ENABLE_RAY_RECONSTRUCTION && RR_BLUE_NOISE_SUN
                            if (rrBlueNoiseActive())
                            candidateXi = SampleSTBN2(g_rrPixel + uint2(109u, 17u), uint(bounceCount), candidate).x;
                        #endif
                        uint candidateIndex = min(uint(candidateXi * lightCount), lightCount - 1u);
                        LightInfo candidateLight = inputLightsBuffer[candidateIndex];
                        #if RIS_LIGHT_SELECTION_MODE == 1
                            LightData candidateData = UnpackLight(candidateLight.packedData);
                            float3 candidateToLight = float3(candidateLight.position) - surfaceInfo.position;
                            float candidateFade = PointLightDistanceFade(dot(candidateToLight, candidateToLight));
                            float target = PointLightImportance(candidateData.color) * candidateData.intensity * candidateFade;
                        #else
                            float3 candidateSpecular, candidateFresnel;
                            float target = PointLightTarget(candidateLight, surfaceInfo, N, ng, V, directDiffuseWeight,
                            NdotView, viewMasking, candidateSpecular, candidateFresnel);
                        #endif
                        if (UpdateReservoir(lightReservoir, candidateIndex, target * float(lightCount), rng))
                        {
                            selectedLight = candidateLight;
                            selectedTarget = target;
                            #if RIS_LIGHT_SELECTION_MODE == 0
                                selectedSpecular = candidateSpecular;
                                selectedFresnel = candidateFresnel;
                            #endif
                        }
                    }

                    if (lightReservoir.weightSum > 0.0)
                    {
                        LightData lightData = UnpackLight(selectedLight.packedData);
                        float3 toLight = float3(selectedLight.position) - surfaceInfo.position;
                        float lightDistanceSquared = dot(toLight, toLight);
                        float lightDistanceFade = PointLightDistanceFade(lightDistanceSquared);
                        float lightDistance = sqrt(max(lightDistanceSquared, 1e-6));
                        float3 lightDirection = toLight / lightDistance;
                        float NdotLight = max(dot(N, lightDirection), 0.0);
                        float lightDistanceSqClamped = max(lightDistanceSquared, 1e-4);
                        FinalizeReservoir(lightReservoir, selectedTarget);

                        if (lightReservoir.W > 0.0 && lightDistanceFade > 0.0 && NdotLight > 0.0 && dot(ng, lightDirection) > 0.0 &&
                        dot(N, V) > 0.0 && dot(ng, V) > 0.0)
                        {
                            #if RIS_LIGHT_SELECTION_MODE == 1
                                float3 lightFresnel;
                                float3 lightSpecular = PointLightSpecular(N, V, lightDirection, F0, surfaceInfo.roughness, NdotView, viewMasking, lightFresnel);
                            #else
                                float3 lightFresnel = selectedFresnel;
                                float3 lightSpecular = selectedSpecular;
                            #endif

                            float3 diffuseColor = surfaceInfo.color * (1.0 - surfaceInfo.metalness);
                            float3 lightDiffuse;
                            #if DIFFUSE_METHOD == 1
                                float3 localLight = float3(
                                dot(lightDirection, T),
                                dot(lightDirection, B),
                                NdotLight);
                                float3 localView = float3(
                                dot(V, T),
                                dot(V, B),
                                NdotView);
                                lightDiffuse = (1.0 - lightFresnel) * f_EON(diffuseColor, surfaceInfo.roughness, localLight, localView, USE_ACCURATE_DIFFUSE_BRDF);
                            #elif DIFFUSE_METHOD == 2
                                float3 halfVector = normalize(V + lightDirection);
                                float VdotHalf = max(dot(V, halfVector), 0.0001);
                                float3 F_V = fresnelSchlick(NdotView, F0);
                                float3 F_L = fresnelSchlick(NdotLight, F0);
                                float facingFactor = 0.5 + 2.0 * VdotHalf * VdotHalf * surfaceInfo.roughness;
                                float3 hammonShape = (1.0 - F_V) * (1.0 - F_L) *
                                (1.0 + (facingFactor - 1.0) * pow(1.0 - NdotView, 5.0)) *
                                (1.0 + (facingFactor - 1.0) * pow(1.0 - NdotLight, 5.0));
                                lightDiffuse = hammonShape * diffuseColor / PI;
                            #else
                                lightDiffuse = (1.0 - lightFresnel) * diffuseColor / PI;
                            #endif
                            if (rrSSSAmount > 0.0)
                            lightDiffuse = EvaluateRRSSSDiffuse(N, lightDirection, V, diffuseColor, surfaceInfo.roughness, F0, rrSSSAmount, rrSSSNormalization);
                            float3 lightBRDF = lightDiffuse * directDiffuseWeight + lightSpecular;

                            RayDesc lightShadowRay;
                            float3 shadowedLightColor = 0.0;
                            lightShadowRay.Origin = offset_ray(surfaceInfo.position, ng);
                            lightShadowRay.TMin = 0.0;
                            lightShadowRay.TMax = max(lightDistance - 0.55, 0.0);

                            [loop]
                            for (uint shadowSample = 0; shadowSample < POINT_LIGHT_SHADOW_SAMPLES; ++shadowSample)
                            {
                                lightShadowRay.Direction = randConeJitter(lightDirection, POINT_LIGHT_SHADOW_RADIUS, ShadowJitterXi(rng, uint2(41u, 233u), uint(bounceCount), shadowSample));
                                NextFloat2(rng);
                                if (lightShadowRay.TMax > lightShadowRay.TMin)
                                {
                                    shadowPayload lightShadow;      
                                    TraceShadowRay(lightShadowRay, lightShadow);
                                    shadowedLightColor += ApplyGlassTransmission(lightData.color, lightShadow.glassTransmission) * lightShadow.transmission;
                                }
                                else
                                {
                                    shadowedLightColor += lightData.color;
                                }
                            }
                            shadowedLightColor /= float(POINT_LIGHT_SHADOW_SAMPLES);

                            float3 lightRadiance = shadowedLightColor * lightData.intensity * POINT_LIGHT_INTENSITY;
                            lightRadiance *= NdotLight * lightDistanceFade / lightDistanceSqClamped;
                            lightRadiance *= lightBRDF;
                            lightRadiance *= lightReservoir.W;
                            totalRadiance += lightRadiance;
                        }
                    }
                }
                
                if (dot(nextDirection, ng) < 0.0 && (isTransparentSurface || (isSSSVolume && !DISABLE_SSS_RANDOM_WALK))) ng = -ng;


                float3 surfaceMotion = surfaceInfo.position - surfaceInfo.prevPosition;
                if (bounceCount == 0 && useFlatWaterGuide)
                surfaceMotion = geometryPosition - geometryPreviousPosition;
                
                
                rayState.rayDesc.Direction = nextDirection; 
                rayState.lobeRoughness = lobeRoughness;
                rayState.lobeIsDiffuse = lobeIsDiffuse;
                if (dot(nextDirection, ng) < 0.0 && isTransparentSurface) ng = -ng;
                rayState.rayDesc.Origin = offset_ray(isWater ? geometryPosition : surfaceInfo.position, ng);


                // Update other ray properties
                rayState.distance += hitInfo.rayT;
                rayState.motion += surfaceMotion;
            }
            
            
            // Enchantment Glint (unlit effect)
            if (objectInstance.flags & kObjectInstanceFlagGlint)
            totalRadiance += (sin(3.0 * g_view.time) * 0.5 + 0.5) * LinearSRGBToACEScg(float3(077, 23, 255) / 255.0);

            rayState.color += rayState.ApplyThroughput(totalRadiance);
            rayState.throughput *= rayColor ;
            if (applyGlassTint) rayState.ApplyGlassTint(glassTint);
            
            
        #endif
    }

    float3 SampleFogDirectRadiance(float3 position, float3 direction, float3 sunDirection, float3 moonDirection, float sunWeight,
    float dropletSize, float3 sigmaT, bool hitWater, PathRNG rng)
    {
        float sunRadius = inEnd ? END_SUN_RADIUS : SUN_RADIUS;
        float gHG, gD, alpha, draineWeight;
        GetApproximateMieParameters(5, gHG, gD, alpha, draineWeight);
        float3 celestialRadiance = 0.0;
        for (int lightIndex = 0; lightIndex < 2; ++lightIndex)
        {
            bool isMoon = lightIndex == 1;
            float lightWeight = isMoon ? 1.0 - sunWeight : sunWeight;
            if (lightWeight <= 0.0) continue;
            float3 lightDirection = isMoon ? moonDirection : sunDirection;
            float4 lightColor = GetCelestialDirectLightColor(position, lightDirection, isMoon, rng);
            if (!any(lightColor.rgb > 0.0)) continue;
            float lightIntensity = inEnd ? 16.3 * exp2(lightColor.a) : 0.3 * exp2(lightColor.a * SUN_INTENSITY);
            DirectLight light = sampleVolumetricDirectLightData(lightDirection, lightColor.rgb, lightIntensity, sunRadius, true, position, direction, rng, hitWater, false, sigmaT, false, true);
            celestialRadiance += lightWeight * light.radiance *
            PhaseApproximateMie(dot(direction, light.direction), gHG, gD, alpha, draineWeight);
        }
        float3 twinSunRadiance = 0.0;
        #if USE_END_TWIN_SUNS
            if (inEnd)
            {
                float4 twinSunColor = float4(END_TWIN_SUN_COLOR, END_TWIN_SUN_INTENSITY);
                float twinSunEv = 16.3 * exp2(twinSunColor.a);
                DirectLight twinSunLight = sampleVolumetricDirectLightData(END_TWIN_SUN_DIRECTION, twinSunColor.rgb, twinSunEv,
                END_TWIN_SUN_RADIUS, true, position, direction, rng, hitWater, false, sigmaT, true, true);
                twinSunRadiance = twinSunLight.radiance * PhaseApproximateMie(dot(direction, twinSunLight.direction), gHG, gD, alpha, draineWeight);
            }
        #endif

        return celestialRadiance + twinSunRadiance;
    }

    bool IsBounceLimitTransparentHit(HitInfo hitInfo)
    {
        if (hitInfo.materialType != MATERIAL_TYPE_WATER && hitInfo.materialType != MATERIAL_TYPE_ALPHA_BLEND)
        return false;

        ObjectInstance objectInstance = objectInstances[hitInfo.objectInstanceIndex];
        if ((objectInstance.flags & kObjectInstanceFlagClouds) ||
        objectInstance.flags == (kObjectInstanceFlagAlphaTestThresholdHalf | kObjectInstanceFlagTextureAlphaControlsVertexColor))
        return false;
        if (hitInfo.materialType == MATERIAL_TYPE_WATER) return true;

        GeometryInfo geometryInfo = GetGeometryInfo(hitInfo, objectInstance);
        SurfaceInfo surfaceInfo = MaterialVanilla(hitInfo, geometryInfo, objectInstance);
        return surfaceInfo.alpha < 0.9999f;
    }

    float3 RenderRay(RayDesc rayDesc, out float outputDistance, out float3 outputMotion, in float2 pixelPos, inout float firstHitDist)
    {
        RayQuery<RAY_FLAG_NONE> q;
        RayState rayState;
        rayState.Init();
        rayState.hitWater = g_view.cameraIsUnderWater;
        rayState.rayDesc = rayDesc;
        PathRNG rng;

        float3 totalRadiance = 0;
        float3 directLight = 0;
        float3 rayColor = 1.0;
        float fogDistance = rayDesc.TMax;
        const float maxDistance = 65504;
        float primaryDistance = maxDistance;
        float3 primaryMotion = 0.0;

        float3 sunDir =  inEnd ? END_SUN_DIRECTION : getTrueDirectionToSun();
        float3 moonDir = inEnd ? -sunDir : getTrueDirectionToMoon();
        float sunWeight = SunBlendWeight(sunDir);

        int i = 0;
        int sssSteps = 0;
        for (uint pathStep = 0; i < MAX_BOUNCES || rayState.inSSSMedium; ++pathStep)
        {
            bool wasInSSSMedium = rayState.inSSSMedium;
            uint baseSeed = uint(pixelPos.x) + uint(pixelPos.y) * g_view.renderResolution.x;
            baseSeed ^= g_view.frameCount * 0x9E3779B9u;
            baseSeed ^= pathStep * 0x85EBCA6Bu;
            rng.state = PCG_Hash(uint3(baseSeed, g_view.frameCount, pathStep));
            rayState.lobeIsDiffuse = false;
            // Only the camera ray needs opaque triangles exposed as candidates for back-face rejection.
            uint rayFlags = RAY_FLAG_SKIP_PROCEDURAL_PRIMITIVES;
            if (i == 0) rayFlags |= RAY_FLAG_FORCE_NON_OPAQUE;
            q.TraceRayInline(SceneBVH, rayFlags, rayState.instanceMask, rayState.rayDesc);
            while (q.Proceed())
            {
                HitInfo hitInfo = GetCandidateHitInfo(q);
                
                if (!(i == 0 && hitInfo.materialType == MATERIAL_TYPE_OPAQUE && !hitInfo.frontFacing) &&
                AlphaTestHitLogic(hitInfo))
                {
                    q.CommitNonOpaqueTriangleHit();
                }
            }

            bool hitSurface = q.CommittedStatus() == COMMITTED_TRIANGLE_HIT;
            #if WHITE_FURNACE != 1
                // At the last surface vertex, look straight through transparent layers instead
                // of sampling a lobe whose continuation would be discarded by the bounce limit.
                if (!wasInSSSMedium && i == MAX_BOUNCES - 1 && hitSurface &&
                IsBounceLimitTransparentHit(GetCommittedHitInfo(q)))
                {
                    q.TraceRayInline(SceneBVH, rayFlags | RAY_FLAG_FORCE_NON_OPAQUE, rayState.instanceMask, rayState.rayDesc);
                    while (q.Proceed())
                    {
                        HitInfo hitInfo = GetCandidateHitInfo(q);
                        if (!(i == 0 && hitInfo.materialType == MATERIAL_TYPE_OPAQUE && !hitInfo.frontFacing) &&
                        AlphaTestHitLogic(hitInfo) && !IsBounceLimitTransparentHit(hitInfo))
                        {
                            q.CommitNonOpaqueTriangleHit();
                        }
                    }
                    hitSurface = q.CommittedStatus() == COMMITTED_TRIANGLE_HIT;
                }
            #endif
            float surface = rayDesc.TMax;
            if (hitSurface)
            {
                HitInfo hitInfo = GetCommittedHitInfo(q);
                surface = hitInfo.rayT;
            }
            if (!wasInSSSMedium) rrNoteBounceDistance(i, hitSurface, surface); // DLSS Ray Reconstruction: hit distances (RayReconstruction.hlsl)

            if (rayState.inSSSMedium)
            {
                ++sssSteps;
                float slabExit = rayState.rayDesc.TMax;
                float3 slabExitNormal = 0.0;
                if (rayState.sssMediumThickness > 0.0)
                {
                    float depth = dot(rayState.rayDesc.Origin - rayState.sssSlabOrigin, rayState.sssSlabNormal);
                    float depthRate = dot(rayState.rayDesc.Direction, rayState.sssSlabNormal);
                    if (depthRate > 1e-6)
                    {
                        slabExit = max((rayState.sssMediumThickness - depth) / depthRate, 0.0);
                        slabExitNormal = rayState.sssSlabNormal;
                    }
                    else if (depthRate < -1e-6)
                    {
                        slabExit = max(-depth / depthRate, 0.0);
                        slabExitNormal = -rayState.sssSlabNormal;
                    }
                }

                float end = min(surface, min(slabExit, rayState.rayDesc.TMax));
                float start = rayState.rayDesc.TMin;
                float3 albedo = rayState.sssSigmaS / rayState.sssSigmaT;
                // Include a small throughput term so unscattered paths remain sampleable
                // even in channels with zero scattering albedo.
                float3 channelWeight = max(rayState.throughput, 0.0) * (albedo + 0.05);
                float weightSum = channelWeight.x + channelWeight.y + channelWeight.z;
                if (weightSum <= 0.0) break;
                float3 channelProbability = channelWeight / weightSum;
                float channelSample = NextFloat(rng);
                uint channel = channelSample < channelProbability.x ? 0
                : (channelSample < channelProbability.x + channelProbability.y ? 1 : 2);
                float distance = -log(max(1.0 - NextFloat(rng), 1e-7)) / rayState.sssSigmaT[channel];
                float segmentLength = max(end - start, 0.0);
                bool scattered = distance < segmentLength;
                float traveled = scattered ? distance : segmentLength;
                float3 transmittance = exp(-rayState.sssSigmaT * traveled);
                float3 distanceDensity = scattered ? transmittance * rayState.sssSigmaT : transmittance;
                float distancePdf = dot(channelProbability, distanceDensity);
                if (distancePdf <= 0.0) break;

                if (scattered)
                {
                    rayState.throughput *= transmittance * rayState.sssSigmaS / distancePdf;
                    if (sssSteps >= 1) break;
                    float3 scatterPos = rayState.rayDesc.Origin + rayState.rayDesc.Direction * (start + distance);
                    rayState.rayDesc.Direction = SampleUniformSphere(NextFloat2(rng));
                    rayState.lobeRoughness = 1.0;
                    rayState.rayDesc.Origin = offset_ray(scatterPos, rayState.rayDesc.Direction);
                    rayState.rayDesc.TMin = 0.0;
                    rayState.scattered = true;
                }
                else
                {
                    rayState.throughput *= transmittance / distancePdf;
                    bool slabBoundary = slabExit < rayState.rayDesc.TMax
                    && (!hitSurface || slabExit < surface - 1e-4f);
                    if (!slabBoundary && hitSurface && rayState.sssMediumThickness > 0.0)
                    {
                        HitInfo slabHit = GetCommittedHitInfo(q);
                        slabBoundary = slabHit.objectInstanceIndex == rayState.sssSlabInstance
                        && slabHit.primitiveId / 2 == rayState.sssSlabQuad
                        && abs(slabExit - surface) < 1e-4f;
                    }
                    if (!slabBoundary && !hitSurface) break;

                    float3 exitPos = rayState.rayDesc.Origin + rayState.rayDesc.Direction * end;
                    float3 exitNormal = slabExitNormal;
                    if (rayState.sssMediumThickness > 0.0)
                    {
                        // The slab is virtual; resume lighting and transport at the
                        // actual alpha-tested surface, not 0.1 m behind it.
                        if (!slabBoundary) break;
                        float depth = dot(exitPos - rayState.sssSlabOrigin, rayState.sssSlabNormal);
                        float3 surfaceExitPos = exitPos - depth * rayState.sssSlabNormal;
                        float3 connection = surfaceExitPos - exitPos;
                        float connectionLength = length(connection);
                        if (connectionLength > 1e-5f)
                        {
                            float3 connectionDirection = connection / connectionLength;
                            RayDesc connectionRay;
                            connectionRay.Origin = offset_ray(exitPos, connectionDirection);
                            float3 connectionEnd = offset_ray(surfaceExitPos, -connectionDirection);
                            connectionRay.Direction = connectionDirection;
                            connectionRay.TMin = 0.0f;
                            connectionRay.TMax = max(dot(connectionEnd - connectionRay.Origin, connectionDirection), 0.0f);
                            if (connectionRay.TMax > 0.0f)
                            {
                                shadowPayload connectionShadow;
                                TraceShadowRay(connectionRay, connectionShadow);
                                if (all(connectionShadow.transmission == 0.0f) || all(connectionShadow.glassTransmission == 0.0f)) break;
                            }
                        }
                        exitPos = surfaceExitPos;
                    }
                    else
                    {
                        HitInfo exitHit = GetCommittedHitInfo(q);
                        if (exitHit.frontFacing || exitHit.materialType != MATERIAL_TYPE_OPAQUE) break;
                        ObjectInstance exitObject = objectInstances[exitHit.objectInstanceIndex];
                        GeometryInfo exitGeometry = GetGeometryInfo(exitHit, exitObject);
                        SurfaceInfo exitSurface = MaterialVanilla(exitHit, exitGeometry, exitObject);
                        if (exitSurface.subsurface <= 0.0f) break;
                        exitNormal = normalize(mul(exitGeometry.modelSpaceGeometryNormal, (float3x3)exitObject.modelToWorld));
                        if (dot(exitNormal, rayState.rayDesc.Direction) < 0.0) exitNormal = -exitNormal;
                    }

                    float sunRadius = inEnd ? END_SUN_RADIUS : SUN_RADIUS;
                    for (int lightIndex = 0; lightIndex < 2; ++lightIndex)
                    {
                        bool isMoon = lightIndex == 1;
                        float lightWeight = isMoon ? 1.0 - sunWeight : sunWeight;
                        if (lightWeight <= 0.0) continue;
                        float3 lightDirection = isMoon ? moonDir : sunDir;
                        float4 lightColor = GetCelestialDirectLightColor(exitPos, lightDirection, isMoon, rng);
                        if (!any(lightColor.rgb > 0.0)) continue;
                        float lightIntensity = GetMainSurfaceLightIntensity(lightColor);
                        DirectLight exitLight = sampleVolumetricDirectLightData(lightDirection, lightColor.rgb, lightIntensity, sunRadius, true, exitPos, exitNormal, rng, rayState.hitWater, false, 0.0, false, true);
                        rayState.color += rayState.ApplyThroughput(lightWeight * exitLight.radiance * (max(dot(exitNormal, exitLight.direction), 0.0) / PI));
                    }
                    #if USE_END_TWIN_SUNS
                        if (inEnd)
                        {
                            float twinSunEV = exp2(END_TWIN_SUN_INTENSITY);
                            DirectLight twinLight = sampleVolumetricDirectLightData(END_TWIN_SUN_DIRECTION, END_TWIN_SUN_COLOR, twinSunEV, END_TWIN_SUN_RADIUS, true, exitPos, exitNormal, rng, rayState.hitWater, false, 0.0, true, false);
                            rayState.color += rayState.ApplyThroughput(twinLight.radiance * (max(dot(exitNormal, twinLight.direction), 0.0) / PI));
                        }
                    #endif
                    rayState.color += rayState.ApplyThroughput(SampleSSSExitPointLight(exitPos, exitNormal, uint(max(i - 1, 0)), rng));
                    rayState.inSSSMedium = false;
                    rayState.sssMediumThickness = 0.0;
                    rayState.sssSigmaT = 0.0;
                    rayState.sssSigmaS = 0.0;
                    rayState.rayDesc.Direction = CosineHemisphereSampling(NextFloat2(rng), exitNormal);
                    rayState.lobeRoughness = 1.0;
                    rayState.rayDesc.Origin = offset_ray(exitPos, exitNormal);
                    rayState.rayDesc.TMin = 0.0;
                }

                
            }
            else
            {
                float volumeStart = rayState.rayDesc.TMin;
                float volumeExit = rayState.rayDesc.TMax;
                float3 sigmaS3 = 0.0;
                float3 sigmaT3 = 0.0;
                float waterDropletSize = WATER_DROPLET_SIZE;
                if (!PathTracedFogEnabled() || rayState.inUnderwaterGlass)
                {
                    volumeStart = volumeExit;
                }
                else if (rayState.hitWater)
                {
                    sigmaT3 = max(LinearSRGBToACEScg(getMediaExtinction(MEDIA_TYPE_WATER).rgb), 0.0);
                    sigmaS3 = min(LinearSRGBToACEScg(float3(0.01, 0.04, 0.065)), sigmaT3);
                    waterDropletSize = 16;
                }
                else if (!DISABLE_PATH_TRACED_FOG_EXCEPT_WATER)
                {
                    float atmosphereT0;
                    float atmosphereT1;
                    float ATMOSPHERE_RADIUS = 550.0f;

                    if (RaySphereIntersect(rayState.rayDesc.Origin,rayState.rayDesc.Direction,ATMOSPHERE_RADIUS,atmosphereT0,atmosphereT1))
                    {
                        volumeStart = max(volumeStart, atmosphereT0);
                        volumeExit = min(volumeExit, atmosphereT1);
                    }
                    else
                    {
                        volumeStart = volumeExit;
                    }

                    #if OVERRIDE_END_FOG_SCATTERING
                        sigmaS3 = END_FOG_SCATTERING_COLOR * END_FOG_SCATTERING_INTENSITY;
                    #else
                        sigmaS3 = getScattering();
                    #endif
                    sigmaT3 =
                    inEnd ?
                    getMediaPrimaryExtinction() :
                    g_view.cameraIsUnderWater ? getMediaExtinction(MEDIA_TYPE_AIR).rgb : getMediaPrimaryExtinction();

                    sigmaT3 = lerp(
                    sigmaT3,
                    float3(0.0125, 0.0125, 0.0125),
                    getBiomeAdjustedRainLevel());
                    sigmaS3 = max(LinearSRGBToACEScg(sigmaS3), 0.0);
                    sigmaT3 = max(LinearSRGBToACEScg(sigmaT3), 0.0);
                }
                else
                {
                    volumeStart = volumeExit;
                }

                if(rayState.hitWater)
                {
                    // basic beers law absorption for a performant water solution for now
                    rayState.throughput *= max(calcTransmittance(hitSurface ? surface : rayState.rayDesc.TMax, getMediaExtinction(MEDIA_TYPE_WATER).rgb), 0.001);
                }

                float tEnd = min(surface, volumeExit);
                // Construct the homogenous medium
                // https://la.disneyresearch.com/wp-content/uploads/Monte-Carlo-Methods-for-Volumetric-Light-Transport-Simulation-Paper.pdf
                // Construct the homogenous medium

                // Majorant for delta tracking.
                float medium = tEnd;
                float densityModifier = 0.0f;
                bool mediumScattered = false;
                float3 waterSegmentWeight = 1.0;
                bool samplePrimaryFogDirect = false;

                #if !WHITE_FURNACE
                    #if ENABLE_RAY_RECONSTRUCTION && RR_FOG_DIRECT_SAMPLING
                        samplePrimaryFogDirect = g_rrActive && i == 0 && !rayState.hitWater && volumeStart < tEnd;
                        if (samplePrimaryFogDirect)
                        {
                            float3 volumeOrigin = rayState.rayDesc.Origin + rayState.rayDesc.Direction * volumeStart;
                            float segmentLength = tEnd - volumeStart;
                            float extinction = max(0.0f, max(sigmaT3.x, max(sigmaT3.y, sigmaT3.z)));
                            float opticalDepth = extinction * IntegrateHeightDensity(
                            volumeOrigin, rayState.rayDesc.Direction, 0.0f, segmentLength);
                            float scatterProbability = saturate(1.0f - exp(-opticalDepth));
                            if (scatterProbability > 0.0f)
                            {
                                PathRNG directRng;
                                directRng.state = PCG_Hash(uint3(baseSeed ^ 0xD1B54A35u, g_view.frameCount, 0x94D049BBu));
                                float directDistanceSample = NextFloat(directRng);
                                #if RR_BLUE_NOISE_FOG
                                    if (rrBlueNoiseActive())
                                    directDistanceSample = SampleSTBN2(g_rrPixel + uint2(211u, 101u), uint(i), 0u).x;
                                #endif
                                float distance = SampleHeightFogDistance(volumeOrigin, rayState.rayDesc.Direction,
                                segmentLength, extinction, directDistanceSample * scatterProbability);
                                if (distance <= segmentLength)
                                {
                                    float3 position = volumeOrigin + rayState.rayDesc.Direction * distance;
                                    float density = calcDensityModifier(position);
                                    float3 sigmaT = sigmaT3 * density;
                                    float3 scatterWeight = sigmaS3 * density / max(sigmaT, 1e-6f);
                                    rayState.color += rayState.ApplyThroughput(scatterProbability * scatterWeight *
                                    SampleFogDirectRadiance(position, rayState.rayDesc.Direction, sunDir, moonDir, sunWeight,
                                    waterDropletSize, sigmaT, false, directRng));
                                }
                            }
                        }
                    #endif
                    if (rayState.hitWater && volumeStart < tEnd)
                    {
                        uint channel = min((uint)(NextFloat(rng) * 3.0f), 2u);
                        float sampledSigmaT = sigmaT3[channel];
                        float segmentLength = tEnd - volumeStart;
                        float distance = segmentLength;
                        if (sampledSigmaT > 0.0f)
                        {
                            float distanceSample = NextFloat(rng);
                            #if ENABLE_RAY_RECONSTRUCTION && RR_BLUE_NOISE_FOG
                                if (rrBlueNoiseActive())
                                distanceSample = SampleSTBN2(g_rrPixel + uint2(151u, 53u), uint(i), 0u).x;
                            #endif
                            distance = -log(max(1.0f - distanceSample, 1e-7f)) / sampledSigmaT;
                        }
                        mediumScattered = distance < segmentLength;
                        float traveled = mediumScattered ? distance : segmentLength;
                        float3 transmittance = exp(-sigmaT3 * traveled);
                        float3 distanceDensity = mediumScattered ? transmittance * sigmaT3 : transmittance;
                        float distancePdf = (distanceDensity.x + distanceDensity.y + distanceDensity.z) / 3.0f;
                        if (distancePdf <= 0.0f) break;
                        waterSegmentWeight = mediumScattered
                        ? transmittance * sigmaS3 / distancePdf
                        : transmittance / distancePdf;
                        if (mediumScattered)
                        {
                            medium = volumeStart + distance;
                            densityModifier = 1.0f;
                            rayState.scattered = true;
                        }
                    }
                    else if (volumeStart < tEnd)
                    {
                        float maxThroughput = rayState.MaxThroughput();
                        if (maxThroughput < 1e-5f)
                        {
                            // Skip fog delta-tracking for negligible throughput
                            mediumScattered = false;
                        }
                        else
                        {
                            float majorant = max(sigmaT3.x, max(sigmaT3.y, sigmaT3.z));
                            majorant = max(majorant, 1e-6f);

                            float t = volumeStart;
                            // limit to 100 delta tracking steps. less accuracy but more performant than unlimited esp if we are going forward with 20+ bounces
                            for(int step = 0; step < 100; step++)
                            {
                                float xi = NextFloat(rng);
                                #if ENABLE_RAY_RECONSTRUCTION && RR_BLUE_NOISE_FOG
                                    if (rrBlueNoiseActive() && step == 0)
                                    xi = SampleSTBN2(g_rrPixel + uint2(151u, 53u), uint(i), 0u).x;
                                #endif
                                xi = max(xi, 1e-6f);
                                t += -log(xi) / majorant;

                                if (t >= tEnd)
                                break;

                                float3 candidatePos =
                                rayState.rayDesc.Origin +
                                rayState.rayDesc.Direction * t;
                                
                                densityModifier = calcDensityModifier(candidatePos);

                                float3 localSigmaT3 = sigmaT3 * densityModifier;
                                float localSigmaT =
                                max(localSigmaT3.x, max(localSigmaT3.y, localSigmaT3.z));

                                if (NextFloat(rng) < localSigmaT / majorant)
                                {
                                    medium = t;
                                    mediumScattered = true;
                                    rayState.scattered = true;
                                    break;
                                }
                            }
                        }
                    }
                    
                #endif
                rayState.throughput *= waterSegmentWeight;
                
                float3 totalScatter = 0.0;

                if (mediumScattered)
                {
                    #if ENABLE_RAY_RECONSTRUCTION && RR_FOG_BACKGROUND_MOTION
                        if (g_rrActive && i == 0 && hitSurface)
                        {
                            HitInfo backgroundHit = GetCommittedHitInfo(q);
                            rrDescribeFoggedPrimarySurface(backgroundHit, rayDesc.Direction, primaryDistance, primaryMotion);
                        }
                    #endif

                    float3 scatterPos =
                    rayState.rayDesc.Origin +
                    rayState.rayDesc.Direction * medium;

                    float3 sigmaS =
                    sigmaS3 * densityModifier;

                    float3 sigmaT =
                    sigmaT3 * densityModifier;

                    float3 scatterWeight = rayState.hitWater ? 1.0.xxx : sigmaS / max(sigmaT, 1e-6);

                    float gHG, gD, alpha, draineWeight;
                    GetApproximateMieParameters(waterDropletSize, gHG, gD, alpha, draineWeight);
                    if (!samplePrimaryFogDirect)
                    {
                        rayState.color += rayState.ApplyThroughput(scatterWeight *
                        SampleFogDirectRadiance(scatterPos, rayState.rayDesc.Direction, sunDir, moonDir, sunWeight,
                        waterDropletSize, sigmaT, rayState.hitWater, rng));
                    }
                    float phasePdf;
                    float cosTheta;
                    float2 phaseNoise = 0.0f;
                    bool usePhaseNoise = false;
                    #if ENABLE_RAY_RECONSTRUCTION && RR_BLUE_NOISE_FOG
                        if (rrBlueNoiseActive())
                        {
                            phaseNoise = SampleSTBN2(g_rrPixel + uint2(37u, 197u), uint(i), 0u);
                            usePhaseNoise = true;
                        }
                    #endif
                    float3 nextDirection = SampleApproximateMie(rayState.rayDesc.Direction,gHG,gD,alpha,draineWeight,rng,phaseNoise,usePhaseNoise,phasePdf, cosTheta);
                    float sampledPhase = PhaseApproximateMie(cosTheta,gHG,gD,alpha,draineWeight);

                    rayState.lobeRoughness = 1.0;
                    // disable fog bounces for now
                    
                    rayState.throughput *= scatterWeight *
                    ((sampledPhase) / max(phasePdf, 1e-6));

                    rayState.rayDesc.Direction = nextDirection;
                    
                    rayState.rayDesc.Origin =
                    offset_ray(scatterPos, rayState.rayDesc.Direction);
                    


                }
                else
                {
                    if (hitSurface)
                    {
                        HitInfo hitInfo = GetCommittedHitInfo(q);

                        RenderVanilla(
                        hitInfo,
                        rayState,
                        rng,
                        totalRadiance,
                        directLight,
                        rayColor,
                        fogDistance,
                        i, rayDesc);
                        if (i == 0)
                        {
                            primaryDistance = clamp(hitInfo.rayT + rayState.primaryParallaxOffset, 0.0f, maxDistance);
                            primaryMotion = rayState.motion;
                        }
                    }
                    else
                    {
                        RenderSky(rayState, rayDesc, rng, i == 0, i);
                        break;
                    }
                }
            }

            rrNoteBounceLobe(i, rayState.lobeRoughness, rayState.lobeIsDiffuse, rayState.rayDesc.Origin, rayState.inSSSMedium); // DLSS Ray Reconstruction: hit distances (RayReconstruction.hlsl)
            if (!wasInSSSMedium)
            {
                ++i;
                if (rayState.inSSSMedium) sssSteps = 0;
            }
            
            
            
            
            // Russian Roullete
            if ((wasInSSSMedium ? i : i - 1) > 1)
            {
                float p = rayState.MaxThroughput();
                p = min(p, 0.95f);

                if (p <= 0.0f) break;
                if (NextFloat(rng) >= p) break;

                rayState.throughput /= p;
            }
            
            
            // Terminate rays that can't contribute anymore.
            if (all(rayState.throughput == 0) || (rayState.hasGlassTransfer && rayState.MaxThroughput() == 0))
            break;
        }

        outputDistance = primaryDistance;
        firstHitDist = primaryDistance;
        outputMotion = primaryMotion;


        
        return rayState.color;
    }
#endif
