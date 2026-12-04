#ifndef SKY_HLSL
    #define SKY_HLSL

    #include "settings.hlsl"
    #include "Util.hlsl"
    #include "fog.hlsl"

    float Rayleigh(float mu) {
        return 3.0 * (1.0 + mu * mu) / (16.0 * PI);
    }

    float HG(float mu, float g) {
        return (1.0 - g * g) / ((4.0 + PI) * pow(1.0 + g * g - 2.0 * g * mu, 1.5));
    }

    float4 getSunColor() {
        return getTrueDirectionToSun().y > 0.0 ? NOON_SUN_COLOR : MOON_COLOR;  
    }


    // Maps a 3D vector to 2D UV coordinates on an unwrapped cross/box layout
    float2 CubeToUV(float3 r, float2 uvScale)
    {
        float3 absR = abs(r);
        float2 uv = float2(0, 0);
        int faceIndex = 0;
        float scale;
        // Find the dominant axis to determine the cube face
        if (absR.x >= absR.y && absR.x >= absR.z)
        {
            // X-dominant (Left/Right faces)
            faceIndex = r.x > 0 ? 0 : 1;
            scale = 0.5f / absR.x;
            uv.x = r.x > 0 ? -r.z : r.z;
            uv.y = -r.y;
            uv /= absR.x;
        }
        else if (absR.y >= absR.x && absR.y >= absR.z)
        {
            // Y-dominant (Top/Bottom faces)
            faceIndex = r.y > 0 ? 2 : 3;
            scale = 0.5f / absR.y;
            uv.x = r.x;
            uv.y = r.y > 0 ? r.z : -r.z;
            uv /= absR.y;
        }
        else
        {
            // Z-dominant (Front/Back faces)
            faceIndex = r.z > 0 ? 4 : 5;
            scale = 0.5f / absR.z;
            uv.x = r.z > 0 ? r.x : -r.x;
            uv.y = -r.y;
            uv /= absR.z;
        }
        
        return frac(mad(uv, float2(scale, scale), float2(0.5f, 0.5f)) * uvScale);
    }

    float3 endSkyColor(float3 dir)
    {
        Texture2D skyTexture = textures[g_view.skyTextureIdx];
        float3 staticSkyTex = skyTexture.SampleLevel(linearSampler, CubeToUV(dir, g_view.skyTextureUVScale), 0).rgb;
        return staticSkyTex;
    }


    // Atmospheric sampling is done in kilometers for the analytic layer model, so the
    // planet radius, atmosphere radius, and scattering coefficients all stay in the same
    // unit system. The world-space camera offset is converted to km before entry.
    static const float  EARTH_RADIUS_KM = 6360.0f;
    static const float  ATM_RADIUS_KM   = 6420.0f;
    static const float  EARTH_RADIUS = EARTH_RADIUS_KM;
    static const float  ATM_RADIUS   = ATM_RADIUS_KM;
    static const float  H_RAYLEIGH   =  inEnd ? 20.55f : 8.0f;
    static const float  H_MIE        = inEnd ? 1.7f : 1.2f;

    static const float3 BETA_RAYLEIGH = float3(5.202f, 13.558f, 24.100f) * 1e-3f;
    static const float3 END_RAYLEIGH = float3(5.32f, 1.26f, 28.56f) * 1e-3f;
    static const float3 RAIN_RAYLEIGH = float3(33.202f, 33.558f, 33.900f) * 1e-3f;

    static const float  BETA_MIE_S    = 45.996f * 1e-3f;
    static const float  BETA_MIE_E    = 8.440f * 1e-3f;

    // Ozone absorption (Chappuis band) - keep the same color tint and scale as the older
    // tuned values, but in the analytic km-based model.
    static const float3 BETA_OZONE_ABSORPTION = float3(0.00225f, 0.00145f, 0.00010f);


    // [PRE99], see also https://www.desmos.com/calculator/giz0uiar7k
    float3 atmosphere_mieCoefficientsPreetham(float turbidity) {
        turbidity = max(turbidity, 1.0f);
        const float3 a0 = float3(-0.005191f, -0.007839f, -0.012032f);
        const float3 a1 = float3( 0.005218f,  0.007880f,  0.012095f);
        return a0 + a1 * turbidity;
    }

    float sampleMieDensity(float altitude) {
        return exp(-max(altitude, 0.0f) / max(H_MIE, 1e-4f));
    }

    static float3 RAYLEIGH_SCATTERING_BASE = lerp(BETA_RAYLEIGH, RAIN_RAYLEIGH, getBiomeAdjustedRainLevel());

    // Calculate the air density ratio at a given height (km) relative to sea level.
    // Fitted to U.S. Standard Atmosphere 1976. The coefficients are valid for km-scaled heights.
    float sampleRayleighDensity(float altitude) {
        const float a0 = 0.00947927584794f;
        const float a1 = -0.138528179963f;
        const float a2 = -0.00235619411773f;
        float h = max(altitude, 0.0f);
        return exp2(a0 + a1 * h + a2 * h * h);
    }

    // Ozone density is kept in the same km-scaled domain as the rest of the atmosphere.
    static const float3 OZONE_ABSORPTION_BASE = BETA_OZONE_ABSORPTION;

    // Calculate the ozone number density in 10^17 molecules/m^3.
    // The altitude is expressed in km, so the curve remains consistent with the rest of the model.
    float sampleOzoneDensity(float altitude) {
        float x = max(altitude, 0.0f);
        float x2 = x * x;
        float x3 = x2 * x;
        float x4 = x2 * x2;

        const float d10 = 3.14463183276f;
        const float d11 = 0.0498300739786f;
        const float d12 = -0.13053950591f;
        const float d13 = 0.021937805502f;
        const float d14 = -0.000931031499395f;
        float d1 = exp2(d10 + d11 * x + d12 * x2 + d13 * x3 + d14 * x4);

        const float d20 = -15.9975955967f;
        const float d21 = 2.79421136239f;
        const float d22 = -0.128226752502f;
        const float d23 = 0.00249280242662f;
        const float d24 = -0.0000185558309121f;
        float d2 = exp2(d20 + d21 * x + d22 * x2 + d23 * x3 + d24 * x4);

        return d1 + d2;
    }
    

    // Evaluates atmospheric layers at a given altitude in kilometers using the new analytic curves.
    void GetLayerDensities(float3 pos, out float dRayleigh, out float dMie, out float dOzone)
    {
        float alt = max(length(pos) - EARTH_RADIUS, 0.0f);

        dRayleigh = sampleRayleighDensity(alt);
        dMie      = sampleMieDensity(alt);
        dOzone    = sampleOzoneDensity(alt);
    }

    // Use the newer analytic atmosphere coefficients in preference to the old fixed-exp density path.
    float3 GetAtmosphereMieCoefficients(float turbidity)
    {
        float3 coeff = atmosphere_mieCoefficientsPreetham(turbidity);
        return max(coeff, 0.0f);
    }

    // Extinction coefficient at point x. All densities are in km-space, so the coefficients
    // must also be expressed in inverse-km (1/km) to maintain physically meaningful optical depth.
    float3 GetExtinction(float dR, float dM, float dO)
    {
        float3 mieCoeff = GetAtmosphereMieCoefficients(ATMOSPHERE_TURBIDITY);
        float3 rayleighExt = (inEnd ? END_RAYLEIGH : RAYLEIGH_SCATTERING_BASE) * dR;
        float3 mieExt = (mieCoeff * 0.75f + float3(0.010f, 0.014f, 0.022f)) * dM;
        
        // dO peaks at ~48.2 (10^17 molecules/m^3); multiply by 0.02075f to normalize to 1/km
        float3 ozoneExt = OZONE_ABSORPTION_BASE * max(dO, 0.0f) * 0.02075f;
        
        return rayleighExt + mieExt + ozoneExt;
    }

    // Low-sample direct transmittance (replaces Hillaire's Transmittance LUT)
    float3 EvaluateAnalyticTransmittance(float3 pos, float3 sunDir, float perPixelNoise)
    {
        sunDir = safeNormalize(sunDir, float3(0.0f, 1.0f, 0.0f));
        perPixelNoise = saturate(perPixelNoise);

        float t0, t1;
        if (!RaySphereIntersect(pos, sunDir, ATM_RADIUS, t0, t1) || t1 <= 0.0f)
        return float3(1, 1, 1);

        
        // Intersect the ground for planet shadowing
        float groundNear, groundFar;
        if (RaySphereIntersect(pos, sunDir, EARTH_RADIUS, groundNear, groundFar)&& groundFar > 0.0001f && groundNear < t1)
        {
            return float3(0.0, 0.0, 0.0);
        }

        if (t1 <= 0.0f) return float3(1, 1, 1);
        
        const int SUN_STEPS = 4; 
        float stepLen = t1 / (float)SUN_STEPS;
        float3 accumOpticalDepth = float3(0, 0, 0);
        
        for (int i = 0; i < SUN_STEPS; ++i)
        {
            // Use the perPixelNoise to jitter the light ray sample points as well
            float stepFraction = (float)i + perPixelNoise;
            float3 sPos = pos + sunDir * (stepLen * stepFraction);
            
            float dR, dM, dO;
            GetLayerDensities(sPos, dR, dM, dO);
            accumOpticalDepth += GetExtinction(dR, dM, dO) * stepLen;
        }
        return exp(-accumOpticalDepth);
    }

    // Phase Functions
    float RayleighPhase(float cosTheta)
    {
        return (3.0f / (16.0f * 3.14159265f)) * (1.0f + cosTheta * cosTheta);
    }

    float CornetteShanksMiePhase(float cosTheta, float g)
    {
        float g2 = g * g;
        float num = 3.0f * (1.0f - g2) * (1.0f + cosTheta * cosTheta);
        float mieBase = 1.0f + g2 - 2.0f * g * cosTheta;
        float denom = 8.0f * 3.14159265f * (2.0f + g2) * pow(max(mieBase, 1e-6f), 1.5f);
        return num / denom;
    }

    float KleinNishinaPhase(float cosTheta, float e) {
        return e / (2.0 * PI * (e * (1.0 - cosTheta) + 1.0) * log(2.0 * e + 1.0));
    }

    #if SKY_MULTISCATTER_MODE == 1
        float3 EstimateAtmosphereMultipleScattering(
        float3 pos, float3 sunDir, float3 localScattering,
        float3 rayleighColor, float3 mieCoeff, inout PathRNG rng)
        {
            const int MARCH_STEPS = 3;
            const float INV_FOUR_PI = 1.0 / (4.0 * PI);
            float3 incidentRadiance = 0.0;
            float3 scatteringFraction = 0.0;
            float3 direction = SampleUniformSphere(NextFloat2(rng));

            // Opposite directions cover the full sphere with two samples.
            for (int rayIndex = 0; rayIndex < 2; ++rayIndex)
            {
                float3 sampleDir = rayIndex == 0 ? direction : -direction;
                float t0, t1;
                if (!RaySphereIntersect(pos, sampleDir, ATM_RADIUS, t0, t1) || t1 <= 0.0)
                continue;

                float groundNear, groundFar;
                if (RaySphereIntersect(pos, sampleDir, EARTH_RADIUS, groundNear, groundFar) && groundNear > 0.0)
                t1 = min(t1, groundNear);

                float stepLength = t1 / float(MARCH_STEPS);
                float phaseRayleigh = RayleighPhase(dot(sampleDir, sunDir));
                float3 rayThroughput = 1.0;
                float3 rayRadiance = 0.0;
                float3 rayScatteringFraction = 0.0;

                for (int stepIndex = 0; stepIndex < MARCH_STEPS; ++stepIndex)
                {
                    float3 samplePos = pos + sampleDir * (stepLength * (float(stepIndex) + NextFloat(rng)));
                    float dR, dM, dO;
                    GetLayerDensities(samplePos, dR, dM, dO);
                    float3 extinction = GetExtinction(dR, dM, dO);
                    float3 stepTransmittance = exp(-extinction * stepLength);
                    float3 integratedWeight = (1.0 - stepTransmittance) / max(extinction, 1e-6);
                    float3 scattering = dR * rayleighColor + dM * mieCoeff * SKY_MIE_SCATTERING_STRENGTH;
                    float3 sunTransmittance = EvaluateAnalyticTransmittance(samplePos, sunDir, NextFloat(rng));

                    // Isotropic Mie avoids rare, extreme forward-lobe samples in this low-sample estimate.
                    float3 source = (dR * rayleighColor * phaseRayleigh +
                    dM * mieCoeff * SKY_MIE_SCATTERING_STRENGTH * INV_FOUR_PI) * sunTransmittance;
                    rayRadiance += rayThroughput * source * integratedWeight;
                    rayScatteringFraction += rayThroughput * scattering * integratedWeight;
                    rayThroughput *= stepTransmittance;
                }

                incidentRadiance += 0.5 * rayRadiance;
                scatteringFraction += 0.5 * rayScatteringFraction;
            }

            // Bound the noisy feedback estimate so the higher-order series stays stable.
            scatteringFraction = clamp(scatteringFraction, 0.0, 0.95);
            return localScattering * incidentRadiance / (1.0 - scatteringFraction);
        }
    #endif

    float3 ProceduralStars(float3 rayDir, float nightFactor, bool isPrimaryRay = true)
    {
        if (rayDir.y <= 0.0f || nightFactor <= 0.0f) return 0.0f;

        const float STAR_LONGITUDE_CELLS = 128.0f;
        const float STAR_LATITUDE_CELLS = 128.0f;
        float3 dir = normalize(rayDir);
        float2 sphericalUv = float2( atan2(dir.z, dir.x) * (0.5f / PI) + 0.5f, asin(clamp(dir.y, -1.0f, 1.0f)) / PI + 0.5f);
        float2 cellPosition = sphericalUv * float2(STAR_LONGITUDE_CELLS, STAR_LATITUDE_CELLS);
        uint2 cell = uint2(floor(cellPosition));
        float2 cellUv = frac(cellPosition) - 0.5f;
        uint seed = PCG_Hash(uint3(cell, 0x51A7u));
        float starChance = HashToFloat(seed);

        if (starChance > 0.075f) return 0.0f;

        float2 starOffset = float2( HashToFloat(PCG_Hash(uint3(seed, 0x13u, 0x71u))) - 0.5f, HashToFloat(PCG_Hash(uint3(seed, 0x37u, 0xB3u))) - 0.5f);
        float distanceFromStar = length(cellUv - starOffset);
        float size = lerp(0.0072f, 0.055f, HashToFloat(PCG_Hash(uint3(seed, 0x55u, 0x91u))));
        float star = 1.0f - smoothstep(size * 0.3f, size, distanceFromStar);
        float brightness = lerp(0.15f, 1.6f, HashToFloat(PCG_Hash(uint3(seed, 0xA1u, 0xC7u))));
        
        // Boost star brightness for primary rays to prevent RR denoiser from filtering them as noise
        if (isPrimaryRay)
        brightness *= 1.5f;
        
        float colorMix = HashToFloat(PCG_Hash(uint3(seed, 0xD3u, 0xE9u)));
        float3 starColor = colorMix < 0.5f? lerp(float3(1.0f, 0.78f, 0.58f), float3(1.0f, 0.95f, 0.82f), colorMix * 2.0f) : lerp(float3(1.0f, 0.95f, 0.82f), float3(0.68f, 0.78f, 1.0f), (colorMix - 0.5f) * 2.0f);

        return starColor * star * brightness * nightFactor;
    }

    // ProceduralStars averaged over many cells, i.e. what a rough bounce should see instead of single stars.
    // Mean = chance of a star in a cell (0.075) * mean brightness (0.15..1.6 -> 0.875)
    //      * mean colour (the three colour stops weighted 1:2:1)
    //      * mean area the star profile covers inside its cell (size 0.0072..0.055, numerically 0.00158).
    // Update these numbers together with ProceduralStars.
    float3 MeanStarRadiance(float3 rayDir, float nightFactor)
    {
        if (rayDir.y <= 0.0f || nightFactor <= 0.0f) return 0.0f;
        const float3 meanStarColor = (float3(1.0f, 0.78f, 0.58f) + 2.0f * float3(1.0f, 0.95f, 0.82f) + float3(0.68f, 0.78f, 1.0f)) * 0.25f;
        return 0.075f * 0.875f * 0.00158f * meanStarColor * nightFactor;
    }


    // moonDetail: 1 = the moon disc, 0 = none (the bounce sees the moon only through its direct light sample).
    float3 getSun(float3 dir, float3 atmospherePos, bool drawSunDisc, float moonDetail) {
        float3 sunDir = inEnd ? END_SUN_DIRECTION : getTrueDirectionToSun();
        float3 moonDir = getTrueDirectionToMoon();
        float cosThetaSun = dot(dir, sunDir);
        float mDotL = dot(dir, moonDir);

        float upPos = clamp(dir.y, 0, 1);
        float downPos = clamp(dir.y, -1, 0);
        float negatedDownPos = -1.0 * downPos;
        float midPos = upPos + negatedDownPos;
        float negatedMidPos = 1.0 - midPos;
        float zenithBlend = clamp(pow(upPos, 0.35), 0, 1);
        float horizonBlend = clamp(pow(negatedMidPos, 4.5), 0, 1);
        float groundBlend = clamp(pow(negatedDownPos, 0.25), 0, 1);

        float invCos = 1.0 - cosThetaSun;
        float invCos1 = 1.0 - mDotL;
        float angularDist = clamp(invCos, -1.0, 1.0);
        float angularDist1 = clamp(invCos1, -1.0, 1.0);
        float sunHeightFactor = smoothstep(groundBlend, groundBlend + 0.28, dir.y);
        float sunRadius = inEnd ? END_SUN_DISC_SIZE : SUN_DISC_RADIUS;

        float theta = acos(clamp(cosThetaSun, -1.0, 1.0));
        float radial = theta / max(sunRadius, 1e-5);
        float edgeWidth = inEnd ? 0.08 : SUN_DISC_EDGE_SOFTNESS;
        float sun = 1.0 - smoothstep(1.0 - edgeWidth, 1.0, radial);
        float discRadius = saturate(radial);
        float discMu = sqrt(saturate(1.0 - discRadius * discRadius));
        float limbDarkening = lerp(
        1.0 - (inEnd ? 0.6 : SUN_DISC_LIMB_DARKENING),
        1.0,
        discMu);
        // Explicit special handling for the end sun disc 
        // Will calculate the edge of the cirlce and also find the distance from the center
        if(inEnd)
        {
            // 1. Sharp Outer Edge Mask
            // Cuts off instantly at radial = 1.0. 
            // step(radial, 1.0) returns 1.0 inside the circle, and 0.0 outside.
            float sharpMask = step(radial, 1.0);

            // 2. Fade Towards Middle
            // 'radial' goes from 0.0 (center) to 1.0 (edge). 
            // Using it directly means the edge is brightest, fading to 0 at the center.
            float centerFade = radial;

            // Optional: Control the fade curve
            centerFade = pow(centerFade, 23.0); // Makes the center darker faster
            centerFade = sqrt(centerFade);    // Keeps the center brighter longer

            // 3. Combine Mask and Gradient
            sun = centerFade * sharpMask;
        }
        
        
        
        float3 sunColor = inEnd ? END_SUN_COLOR * END_SUN_DISC_INTENSITY : (NOON_SUN_COLOR).rgb;
        
        float3 twinSunDisc = 0.0;
        #if USE_END_TWIN_SUNS

            if(inEnd) {
                float3 twinSunDir = END_TWIN_SUN_DIRECTION;
                float cosThetaTwinSun = dot(dir, twinSunDir);
                float invCosTwinSun = 1.0 - cosThetaTwinSun;
                float angularDistTwinSun = clamp(invCosTwinSun, -1.0, 1.0);
                float thetaTwinSun = acos(clamp(cosThetaTwinSun, -1.0, 1.0));
                float radialTwinSun = thetaTwinSun / END_TWIN_SUN_DISC_SIZE;
                float twinSun = 1.0 - smoothstep(0.9, 1.0, radialTwinSun);
                twinSunDisc = twinSun * END_TWIN_SUN_COLOR * END_TWIN_SUN_DISC_INTENSITY;
            }

        #endif

        float3 fullSun = inEnd ? sun * limbDarkening * sunColor * 15.0 : sun * limbDarkening * sunColor * SUN_DISC_INTENSITY;
        if (drawSunDisc && any(fullSun > 0.0))
        fullSun *= EvaluateAnalyticTransmittance(atmospherePos, dir, 0.5);
        fullSun += twinSunDisc;
        float moon = smoothstep(
        0.0002 * 0.86,
        0.0001 * 0.86 * 0.03,
        angularDist1);

        float3 moonColor =  float3(0.12, 0.321,0.65);
        float3 fullmoon = inEnd ? 0.0 : moon * moonColor * sunHeightFactor;

        float3 celestial = (drawSunDisc ? fullSun : 0.0.xxx) + fullmoon * moonDetail;

        return celestial;
    }
    


    float3 RenderHillaireAnalytical(float3 cameraPosKm, float3 rayDir, float3 sunDir, float  sunIntensity,PathRNG rng, float skyDetail, bool drawSunDisc)
    {
        
        float3 rayOrig = cameraPosKm + float3(0.0f, EARTH_RADIUS + 0.001f, 0.0f);
        
        // 1. Ray / Atmosphere Shell Intersection
        float t0, t1;
        if (!RaySphereIntersect(rayOrig, rayDir, ATM_RADIUS, t0, t1) || t1 <= 0.0f)
        return float3(0.0, 0.0, 0.0);

        t0 = max(t0, 0.0f);

        // Clamp the ray against the ground plane if looking downwards to prevent marching through the core
        float groundT0, groundT1;
        if (RaySphereIntersect(rayOrig, rayDir, EARTH_RADIUS, groundT0, groundT1))
        {
            float tGround = (groundT0 > 1e-4f) ? groundT0 : ((groundT1 > 1e-4f) ? groundT1 : -1.0f);
            if (tGround > 0.0f)
            {
                t1 = min(t1, tGround);
            }
        }


        const int SAMPLE_STEPS = 6;
        float rayDistance = t1 - t0;
        

        float stepLen = rayDistance / (float)SAMPLE_STEPS;
        
        float3 totalLuminance = float3(0, 0, 0);
        float3 throughput = float3(1, 1, 1);
        
        float3 rayleighColor = inEnd ? END_RAYLEIGH : RAYLEIGH_SCATTERING_BASE;
        float3 mieCoeff = GetAtmosphereMieCoefficients(ATMOSPHERE_TURBIDITY);

        float cosTheta = dot(rayDir, sunDir);
        
        float pR = RayleighPhase(cosTheta);
        float pM = KleinNishinaPhase(cosTheta, 2000);
        #if SKY_MULTISCATTER_MODE == 1
            float3 moonDir = getTrueDirectionToMoon();
            float moonFade = (inEnd || inNether) ? 0.0 : smoothstep(0.0, 0.06, moonDir.y);
            float4 moonColor = MOON_COLOR;
            float3 moonIntensity = moonColor.rgb * (0.00045 * exp2(moonColor.a * SUN_INTENSITY)) *
            MOON_SKY_SCATTERING_BOOST * moonFade;
            float moonCosTheta = dot(rayDir, moonDir);
            float moonPhaseRayleigh = RayleighPhase(moonCosTheta);
            float moonPhaseMie = KleinNishinaPhase(moonCosTheta, 2000);
        #endif
        float3 mieSunColor = inEnd
        ? END_SUN_COLOR
        : lerp(getSunColor().rgb, float3(1.0f, 0.78f, 0.52f), 0.25f);


        #if SKY_MULTISCATTER_MODE == 0
            float3 multiscatterFactor = (rayleighColor * 0.4 * pR ) * 0.18f;
        #endif

        
        float dither = NextFloat(rng);

        for (int i = 0; i < SAMPLE_STEPS; ++i)
        {
            
            float stepFraction = (float)i + NextFloat(rng);
            
            float3 samplePos = rayOrig + rayDir * (t0 + stepLen * stepFraction);
            
            
            float dR, dM, dO;
            GetLayerDensities(samplePos, dR, dM, dO);
            
            float3 extinction = GetExtinction(dR, dM, dO);
            float3 stepTransmittance = exp(-extinction * stepLen);
            

            float3 sunTransmittance = EvaluateAnalyticTransmittance(samplePos, sunDir, dither);
            
            // Lighting logic
            float3 mieScattering =
            dM * (mieCoeff) * pM * SKY_MIE_SCATTERING_STRENGTH;
            float3 directScattering = (
            dR * rayleighColor * pR +
            mieScattering) * sunTransmittance;
            #if SKY_MULTISCATTER_MODE == 1
                float3 localScattering = dR * rayleighColor + dM * mieCoeff * SKY_MIE_SCATTERING_STRENGTH;
                float3 multiScattering = EstimateAtmosphereMultipleScattering(
                samplePos, sunDir, localScattering, rayleighColor, mieCoeff, rng);
            #elif SKY_MULTISCATTER_MODE == 0
                float3 multiScattering = multiscatterFactor * (dR + dM) * saturate(sunTransmittance + 0.25f);
            #else
                #error Invalid SKY_MULTISCATTER_MODE
            #endif
            float3 stepLuminance = (directScattering + multiScattering) * sunIntensity;
            
            
            float3 safeExtinction = max(extinction, float3(1e-4f, 1e-4f, 1e-4f));
            float3 integScattering = (stepLuminance - stepLuminance * stepTransmittance) / safeExtinction;
            totalLuminance += throughput * integScattering;
            totalLuminance =  totalLuminance;
            throughput *= stepTransmittance;
        }
        
        
        

        // skyDetail: 1 = every star, 0 = the star field's mean (rough bounces, see RenderSky).
        
        float nightFactor = smoothstep(0.12f, -0.08f, sunDir.y);
        float3 stars = skyDetail > 0.0f ? ProceduralStars(rayDir, nightFactor, drawSunDisc) : 0.0f;
        totalLuminance += lerp(MeanStarRadiance(rayDir, nightFactor), stars, skyDetail);
        


        // Fade the sun itself by the atmosphere transmittance so it naturally blends out
        // as the sun sinks toward the horizon instead of remaining a flat bright disc.
        float3 sun = getSun(rayDir, rayOrig, drawSunDisc, skyDetail);
        
        
        return LinearSRGBToACES(totalLuminance + sun);
    }





#endif // SKY_HLSL