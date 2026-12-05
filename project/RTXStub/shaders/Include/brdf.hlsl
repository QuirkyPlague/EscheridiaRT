#ifndef BRDF_HLSL
    #define BRDF_HLSL

    #include "sky.hlsl"
    #include "shadows.hlsl"

    #define BRDF_PI radians(180.0)
    #define BRDF_FIX 1e-10

    struct ShadingFrame
    {
        float3 T;
        float3 B;
        float3 Ng;
        float3 Ns;
    };

    float3 fresnelSchlick(float cosTheta, float3 F0) {
        float f = pow(1.0 - cosTheta, 5.0);
        return f + F0 * (1.0 - f);
    }

    // Exact unpolarized dielectric Fresnel reflectance for bidirectional interfaces (air <-> dielectric).
    // cosThetaI: angle with incident surface/microfacet normal (cosThetaI >= 0).
    // eta: ratio of incident medium IOR to transmitted medium IOR (eta_i / eta_t).
    // outCosThetaT: cosine of transmitted angle, or 0 on total internal reflection (TIR).
    float DielectricFresnel(float cosThetaI, float eta, out float outCosThetaT) {
        cosThetaI = clamp(cosThetaI, 0.0f, 1.0f);
        float sinThetaI2 = max(0.0f, 1.0f - cosThetaI * cosThetaI);
        float sinThetaT2 = eta * eta * sinThetaI2;

        if (sinThetaT2 >= 1.0f) {
            outCosThetaT = 0.0f;
            return 1.0f; // Total internal reflection
        }

        outCosThetaT = sqrt(max(0.0f, 1.0f - sinThetaT2));

        float rParallel = (cosThetaI - eta * outCosThetaT) / max(cosThetaI + eta * outCosThetaT, 1e-5f);
        float rPerp     = (eta * cosThetaI - outCosThetaT) / max(eta * cosThetaI + outCosThetaT, 1e-5f);

        return clamp(0.5f * (rParallel * rParallel + rPerp * rPerp), 0.0f, 1.0f);
    }



    float DistributionGGX(float3 N, float3 H, float roughness) {
        float r = max(roughness, 0.001);
        float a = r * r;
        float a2 = a * a;
        float NdotH = max(dot(N, H), 1e-6);
        float NdotH2 = NdotH * NdotH;

        float num = a2;
        float denom = NdotH2 * (a2 - 1.0) + 1.0;
        denom = PI * denom * denom;

        return num / denom;
    }

    float GeometrySchlickGGX(float NdotV, float roughness) {
        float r = max(roughness, 0.001) + 1.0;
        float k = r * r / 8.0;

        float num = NdotV;
        float denom = NdotV * (1.0 - k) + k;

        return num / denom;
    }
    float GeometrySmith(float3 N, float3 V, float3 L, float roughness) {
        float NdotV = max(dot(N, V), 1e-6);
        float NdotL = max(dot(N, L), 1e-6);
        float ggx2 = GeometrySchlickGGX(NdotV, roughness);
        float ggx1 = GeometrySchlickGGX(NdotL, roughness);

        return ggx1 * ggx2;
    }



    float BurleyFrostbite(float roughness, float n_dot_l, float n_dot_v, float v_dot_h)
    {
        float energyBias = 0.5 * roughness;
        float energyFactor = lerp(1.0, 1.0 / 1.51, roughness);

        float FD90MinusOne = energyBias + 2.0 * v_dot_h * v_dot_h * roughness - 1.0f;
        float FDL = 1.0f + (FD90MinusOne * pow(1.0f - n_dot_l, 5.0f));
        float FDV = 1.0f + (FD90MinusOne * pow(1.0f - n_dot_v, 5.0f));

        return FDL * FDV * energyFactor;
    }

    //from Zombye
    float3 SampleVNDFGGX(float3 V, float alpha, float2 u) {
        float3 Vh = safeNormalize(float3(alpha * V.x, alpha * V.y, V.z), float3(0, 0, 1));

        float lengthSq = Vh.x * Vh.x + Vh.y * Vh.y;
        float3 tangent = lengthSq > 0 ? float3(-Vh.y, Vh.x, 0) / sqrt(lengthSq) : float3(1, 0, 0);
        float3 bitangent = cross(Vh, tangent);

        float r = sqrt(u.x);
        float phi = 2.0 * PI * u.y;
        float t1 = r * cos(phi);
        float t2 = r * sin(phi);
        float s = 0.5 * (1.0 + Vh.z);
        t2 = (1.0 - s) * sqrt(max(0.0, 1.0 - t1 * t1)) + s * t2;

        float3 Nh = t1 * tangent
        + t2 * bitangent
        + sqrt(max(0.0, 1.0 - t1 * t1 - t2 * t2)) * Vh;

        return safeNormalize(float3(alpha * Nh.x, alpha * Nh.y, max(0.0, Nh.z)), float3(0, 0, 1));
    }

    float DisneyDiffuse(float NdotL, float NdotV, float LdotH, float roughness) {
        float energyBias = lerp(0.0, 0.5, roughness);
        float energyFactor = lerp(1.0, 1.0 / 1.51, roughness);
        float fd90 = energyBias + 2.0 * LdotH * LdotH * roughness;
        float lightScatter = 1.0 + (fd90 - 1.0) * pow(clamp(1.0 - NdotL, 0.0, 1.0), 5.0);
        float viewScatter = 1.0 + (fd90 - 1.0) * pow(clamp(1.0 - NdotV, 0.0, 1.0), 5.0);
        return (lightScatter * viewScatter * energyFactor / PI);
    }

    float D_GGX(float NdotH, float roughness) {
        float r = max(roughness, 0.001);
        float a = r;
        float a2 = a * a;
        float NdotH2 = NdotH * NdotH;
        float num = a2;
        float denom = (NdotH2 * (a2 - 1.0) + 1.0);
        denom = PI * denom * denom;
        return num / max(denom, 0.0000001);
    }

    float G_SchlickGGX(float NdotV, float roughness) {
        float r = max(roughness, 0.001) + 1.0;
        float k = (r * r) / 8.0;
        float num = NdotV;
        float denom = NdotV * (1.0 - k) + k;
        return num / denom;
    }

    float G1_SmithGGX(float NdotV, float roughness) {
        float a = roughness * roughness;
        float a2 = a * a;
        float NdotV2 = NdotV * NdotV;
        return (2.0 * NdotV) /
        max(NdotV + sqrt(a2 + (1.0 - a2) * NdotV2), 0.00001);
    }

    float V_SmithGGXCorrelated(float NoV, float NoL, float roughness) {
        float a2 = roughness * roughness;
        float GGXV = NoL * sqrt(NoV * NoV * (1.0 - a2) + a2);
        float GGXL = NoV * sqrt(NoL * NoL * (1.0 - a2) + a2);
        return 0.5 / (GGXV + GGXL);
    }
    
    

    float G_Smith(float NdotV, float NdotL, float roughness) {
        float ggx2 = G1_SmithGGX(NdotV,roughness);
        float ggx1 = G1_SmithGGX(NdotL, roughness);
        return ggx2 * ggx1;
    }

    float PDF_GGXVNDF(float NdotV, float NdotH, float VdotH, float roughness) {
        float D = D_GGX(NdotH, roughness * roughness);
        float G1 = G1_SmithGGX(NdotV, roughness);

        return (D * G1 * max(0.0, VdotH)) / max(NdotV, 0.00001);
    }

    float PDF_GGX_Reflection(float NdotV, float NdotH, float VdotH, float roughness) {
        return PDF_GGXVNDF(NdotV, NdotH, VdotH, roughness) / (4.0 * max(VdotH, 0.0001));
    }


    float PDF_CosineHemisphere(float NdotL) {
        return max(0.0, NdotL) / PI;
    }

    float MISWeight(float pdfA, float pdfB)
    {
        pdfA *= pdfA;
        pdfB *= pdfB;

        return pdfA / (pdfA + pdfB);
    }
    float3 FdezAgueraMultipleScattering(float NdotV, float NdotL, float roughness, float3 F0) {
        float a = roughness * roughness;

        // Analytical directional albedo E(x) approximations
        float E_v = saturate(1.0 - a * (1.0 - NdotV));
        float E_l = saturate(1.0 - a * (1.0 - NdotL));
        float E_avg = saturate(1.0 - a * 0.5);

        // Directional average of Fresnel
        float3 F_avg = F0 + (1.0 - F0) / 21.0;

        // Evaluate multiple scattering term
        float3 Fms = (F_avg * (1.0 - E_v) * (1.0 - E_l)) / (PI * (1.0 - F_avg * (1.0 - E_avg)) + 1e-5);

        return Fms;
    }

    // Analytical approximation of the GGX directional albedo E(µ)
    float Evaluate_E(float mu, float roughness) {
        float4 c0 = float4(-1.0, -0.0275, -0.572,  0.022);
        float4 c1 = float4( 1.0,  0.0425,  1.040, -0.040);
        
        float4 r = roughness * c0 + c1;
        float a = r.x * min(r.y, exp2(-9.28 * mu)) + r.z;
        float b = r.w;
        
        return min(a + b, 1.0);
    }

    // Analytical approximation of the GGX average albedo E_avg across all angles
    float Evaluate_Eavg(float roughness) {
        return 1.0 - roughness * (0.35416 + roughness * (0.04167 - roughness * 0.16667));
    }

    // Average Fresnel term derived by Fdez-Agüera
    float3 Evaluate_Favg(float3 F0) {
        return F0 + (float3(1.0, 1.0, 1.0) - F0) / 21.0;
    }

    float3 diffuseBRDFLambert(float3 N, float3 L, float3 V, float3 albedo, float metalness, float roughness, float3 F0, float specularProbability) 
    {
        float NdotL = max(dot(N, L), 0.0001); 
        float NdotV= (dot(N, V)); 
        float3 H = normalize(V + L); 
        float VdotH = max(dot(V, H), 0.0001); 
        float LdotH = max(dot(L,H), 0.001);
        float3 F = fresnelSchlick(VdotH, F0); 
        
        float rawNdotL = dot(N, L);
        float3 thp = 1.0;
        if (rawNdotL <= 0.0 || dot(N, V) <= 0.0)
        {
            return float3(0.0, 0.0, 0.0);
        }
        float diffMultiplier = 1 / PI ; 
        float3 kD = (1.0 - F) * (1.0 - metalness);
        float3 diffuseBRDF = kD * albedo * (diffMultiplier); 
        
        
        float localDiffusePdf = PDF_CosineHemisphere(rawNdotL);
        
        float diffProb = 1.0 - specularProbability;
        thp = ((diffuseBRDF * NdotL) / (localDiffusePdf * max(diffProb, 1e-4))); 

        return thp;
    }

    float3 diffuseBRDFHammon(float3 N, float3 L, float3 V, float3 albedo, float metalness, float roughness, float3 F0, float specularProbability) 
    {
        float rawNdotL = dot(N, L);
        float NdotL = max(dot(N, L), 0.0001); 
        float NdotV = max(dot(N, V), 0.0001); 

        if (rawNdotL <= 0.0) return float3(0.0, 0.0, 0.0);

        // --- HAMMON DIFFUSE SPECULAR-COUPLED MATH ---
        // 1. Compute half vector and standard Fresnel for the layer boundary
        float3 H = normalize(V + L);
        float VdotH = max(dot(V, H), 0.0001);
        float3 F = fresnelSchlick(VdotH, F0);

        // 2. Hammon's facing and grazing transmission weights
        // This scales the light passing through the rough specular boundary
        float3 transmissionFacing = float3(1.0, 1.0, 1.0) - F0;
        float3 transmissionGrazing = float3(1.0, 1.0, 1.0) - F;

        // 3. Smooth vs Rough Blend factors (Hammon's analytical approximation)
        // This dictates how the microfacets diffuse incoming light before it hits the substrate
        float smoothDiffuse = (1.0 / PI) * (transmissionGrazing.x * transmissionGrazing.y * transmissionGrazing.z); // simplified grayscale luminance approx or vector form
        
        // Vector form keeping full color channel fidelity for colored F0:
        float3 smoothDiffuseColor = (float3(1.0, 1.0, 1.0) - F) * (float3(1.0, 1.0, 1.0) - fresnelSchlick(NdotL, F0));
        float3 roughDiffuseColor = float3(0.21, 0.21, 0.21) * (float3(1.0, 1.0, 1.0) - F0);

        // Blend between smooth facing behavior and rough scattered behavior based on roughness
        float3 hammonDiffuseLobe = (1.0 / PI) * lerp(smoothDiffuseColor, roughDiffuseColor, roughness);
        // --------------------------------------------

        // Strict energy floor for metals
        float3 kD = hammonDiffuseLobe * (1.0 - metalness);
        float3 diffuseBRDF = kD * albedo; 

        // Your engine's native path-splitting normalization
        float localDiffusePdf = max(PDF_CosineHemisphere(NdotL), 1e-4); 
        float diffProb = 1.0 - specularProbability;

        return (diffuseBRDF * NdotL) / (localDiffusePdf * max(diffProb, 1e-4)); 
    }

    float3 diffuseBRDFHammonConserving(float3 N, float3 L, float3 V, float3 albedo, float metalness, float roughness, float3 F0, float specularProbability) 
    {
        
        float NdotL = max(dot(N, L), 0.0001); 
        float NdotV = max(dot(N, V), 0.0001); 


        float3 H = normalize(V + L);
        float VdotH = max(dot(V, H), 0.0001);

        // 1. Fetch the exact boundaries
        float3 F_V = fresnelSchlick(NdotV, F0);
        float3 F_L = fresnelSchlick(NdotL, F0);

        // 2. Hammon's Reciprocal Transmission Shell
        // We replace the empirical scaling factors with a strict reciprocal mask
        float3 transmission = (float3(1.0, 1.0, 1.0) - F_V) * (float3(1.0, 1.0, 1.0) - F_L);

        // 3. Hammon Roughness Factor Adjustment
        // This scales down the diffuse profile at sharp grazing angles for smooth surfaces,
        // but expands outward uniformly to recover energy on rough boundaries.
        float facingFactor = 0.5 + 2.0 * VdotH * VdotH * roughness;
        float3 hammonShape = transmission * (1.0 + (facingFactor - 1.0) * pow(1.0 - NdotV, 5.0)) 
        * (1.0 + (facingFactor - 1.0) * pow(1.0 - NdotL, 5.0));

        // 4. Force a strict 1/PI normalization floor 
        float3 diffuseBRDF = (hammonShape * albedo * (1.0 - metalness)) / PI;

        // Standard engine split-lobe normalization path
        float localDiffusePdf = max(PDF_CosineHemisphere(NdotL), 1e-4); 
        float diffProb = 1.0 - specularProbability;

        return (diffuseBRDF * NdotL) / (localDiffusePdf * max(diffProb, 1e-4)); 
    }

    float ApproxDirectionalAlbedo(float NdotV, float roughness)
    {
        float x = saturate(NdotV);

        // Your renderer uses perceptual roughness:
        // alpha = roughness^2 for GGX.
        float alpha = max(roughness * roughness, 0.001);

        float x2 = x * x;
        float y2 = alpha * alpha;
        float xy = x * alpha;

        float4 r =
        float4(0.1003, 0.9345, 1.0, 1.0)
        + float4(-0.6303, -2.323, -1.765, 0.2281) * x
        + float4(9.748, 2.229, 8.263, 15.94) * alpha
        + float4(-2.038, -3.748, 11.53, -55.83) * xy
        + float4(29.34, 1.424, 28.96, 13.08) * x2
        + float4(-8.245, -0.7684, -7.507, 41.26) * y2
        + float4(-26.44, 1.436, -36.11, 54.9) * x2 * alpha
        + float4(19.99, 0.2913, 15.86, 300.2) * x * y2
        + float4(-5.448, 0.6286, 33.37, -285.1) * x2 * y2;

        float2 AB = saturate(r.xy / max(r.zw, 1e-5));

        // F0 = F90 = 1 gives the directional albedo
        // of the fully reflective single-scattering GGX model.
        return saturate(AB.x + AB.y);
    }

    float ApproxAverageAlbedo(float roughness)
    {
        // Four-point Gauss-Legendre quadrature over mu in [0, 1].
        // E_avg = 2 * integral(E(mu) * mu, 0, 1).

        const float mu0 = 0.0694318442;
        const float mu1 = 0.3300094782;
        const float mu2 = 0.6699905218;
        const float mu3 = 0.9305681558;

        const float w0 = 0.1739274226;
        const float w1 = 0.3260725774;
        const float w2 = 0.3260725774;
        const float w3 = 0.1739274226;

        float E0 = ApproxDirectionalAlbedo(mu0, roughness);
        float E1 = ApproxDirectionalAlbedo(mu1, roughness);
        float E2 = ApproxDirectionalAlbedo(mu2, roughness);
        float E3 = ApproxDirectionalAlbedo(mu3, roughness);

        float Eavg = 2.0 * (
        w0 * E0 * mu0 +
        w1 * E1 * mu1 +
        w2 * E2 * mu2 +
        w3 * E3 * mu3
        );

        return saturate(Eavg);
    }

    float3 KullaContyMultipleScattering(
    float NdotV,
    float NdotL,
    float roughness,
    float3 F0)
    {
        float E_v = ApproxDirectionalAlbedo(NdotV, roughness);
        float E_l = ApproxDirectionalAlbedo(NdotL, roughness);
        float E_avg = ApproxAverageAlbedo(roughness);

        float3 F_avg = F0 + (1.0 - F0) / 21.0;

        float3 F_ms =
        (F_avg * F_avg * E_avg) /
        max(1.0 - F_avg * (1.0 - E_avg), 1e-5);

        float energyLossV = 1.0 - E_v;
        float energyLossL = 1.0 - E_l;

        float denominator = max(PI * (1.0 - E_avg), 1e-5);

        return F_ms * (energyLossV * energyLossL) / denominator;
    }

    // Karis' analytic fit of the split-sum specular directional albedo: F0 * A + B
    float3 SpecularDirectionalAlbedo(float3 F0, float perceptualRoughness, float NdotV)
    {
        const float4 c0 = float4(-1.0, -0.0275, -0.572, 0.022);
        const float4 c1 = float4(1.0, 0.0425, 1.04, -0.04);
        float4 r = perceptualRoughness * c0 + c1;
        float a004 = min(r.x * r.x, exp2(-9.28 * saturate(NdotV))) * r.x + r.y;
        float2 AB = float2(-1.04, 1.04) * a004 + r.zw;
        return saturate(F0 * AB.x + AB.y);
    }

    float3 specularBRDFGGX(float3 N, float3 L, float3 V, float3 F0, float3 H, float roughness,float specularProbability) 
    {
        
        float rawNdotL = dot(N, L);
        float NdotL = max(rawNdotL, 0.0001); 
        float NdotV = max(dot(N, V), 0.0001); 
        float NdotH = max(dot(N, H), 0.0001);
        float VdotH = max(dot(V, H), 0.0001); 

        if (rawNdotL <= 0.0 || dot(N, V) <= 0.0)
        {
            return float3(0.0, 0.0, 0.0);
        }

        float3 F = fresnelSchlick(VdotH, F0); 

        // With VNDF sampling, BRDF * NdotL / pdf reduces to F * G2 / G1(V); with separable Smith that is F * G1(L)
        float3 singleScatterWeight = F * G1_SmithGGX(NdotL, roughness);

        float3 multipleScatterBRDF = KullaContyMultipleScattering(NdotV, NdotL, roughness, F0);
        float pdf_r = max(PDF_GGX_Reflection(NdotV, NdotH, VdotH, roughness), 1e-6); 
        float3 multipleScatterWeight = (multipleScatterBRDF * NdotL) / pdf_r;

        return (singleScatterWeight + multipleScatterWeight) / specularProbability;
    }

    void BuildOrthonormalBasis(float3 N, out float3 T, out float3 B) {
        N = safeNormalize(N, float3(0, 1, 0));
        float3 up = abs(N.z) < 0.999 ? float3(0,0,1) : float3(1,0,0);
        T = safeNormalize(cross(up, N), float3(1, 0, 0));
        B = cross(N, T);
    }



    // the following code is taken from https://arxiv.org/pdf/2410.18026 
    // EON: A practical energy-preserving rough diffuse BRDF
    static const float rcppi = 1.0f / PI;
    static const float constant1_FON = 0.5f - 2.0f / (3.0f * PI);
    static const float constant2_FON = 2.0f / 3.0f - 28.0f / (15.0f * PI);

    float E_FON_exact(float mu, float r)
    {
        float AF = 1.0f / (1.0f + constant1_FON * r); // FON A coefficient
        float BF = r * AF; // FON B coefficient
        float Si = sqrt(1.0f - (mu * mu));
        float G = Si * (acos(mu) - Si * mu)
        + (2.0f / 3.0f) * ((Si / mu) * (1.0f - (Si * Si * Si)) - Si);
        return AF + (BF * rcppi) * G;
    }
    float E_FON_approx(float mu, float r)
    {
        float mucomp = 1.0f - mu;
        const float g1 = 0.0571085289f;
        const float g2 = 0.491881867f;
        const float g3 = -0.332181442f;
        const float g4 = 0.0714429953f;
        float GoverPi = mucomp * (g1 + mucomp * (g2 + mucomp * (g3 + mucomp * g4)));
        return (1.0f + r * GoverPi) / (1.0f + constant1_FON * r);
    }
    // Evaluates EON BRDF value, given inputs:
    // rho = single-scattering albedo parameter
    // r = roughness in [0, 1]
    // exact = flag to select exact or fast approx. version
    // Note that this implementation assumes throughout that the directions are
    // specified in a local space where the z-direction aligns with the surface normal.
    float3 f_EON(float3 rho, float r, float3 wi_local, float3 wo_local, bool exact)
    {
        float mu_i = wi_local.z; // Input angle cos
        float mu_o = wo_local.z; // Output angle cos
        float s = dot(wi_local, wo_local) - mu_i * mu_o; // QON s term
        float sovertF = s > 0.0f ? s / max(mu_i, mu_o) : s; // FON s/t
        float AF = 1.0f / (1.0f + constant1_FON * r); // FON A coefficient
        float3 f_ss = (rho * rcppi) * AF * (1.0f + r * sovertF); // Single-scatter lobe
        float EFo = exact ? E_FON_exact(mu_o, r): // FON wo albedo (exact)
        E_FON_approx(mu_o, r); // FON wo albedo (approx)
        float EFi = exact ? E_FON_exact(mu_i, r): // FON wi albedo (exact)
        E_FON_approx(mu_i, r); // FON wi albedo (approx)
        float avgEF = AF * (1.0f + constant2_FON * r); // Average albedo
        float3 rho_ms = (rho * rho) * avgEF / (float3(1.0f.xxx) - rho * (1.0f - avgEF));
        const float eps = 1.0e-7f;
        float3 f_ms = (rho_ms * rcppi) * max(eps, 1.0f - EFo) // Multi-scatter lobe
        * max(eps, 1.0f - EFi)
        / max(eps, 1.0f - avgEF);
        return f_ss + f_ms;
    }

    // Fit to the cosine-weighted hemispherical integral of Disney's subsurface
    // shape. Its coefficients are quadratic in roughness; the view fit keeps
    // the local lobe's white-environment response close to one.
    float DisneySSSNormalization(float NdotV, float roughness)
    {
        float x = 2.0 * sqrt(saturate(NdotV)) - 1.0;
        float3 c = float3(-0.028012032, 0.005909632, -0.027594240);
        c = c * x + float3(0.163334848, -0.063104832, 0.029042432);
        c = c * x + float3(-0.056937088, 0.062575616, 0.018382848);
        c = c * x + float3(-0.574009920, 0.216889216, -0.005259136);
        c = c * x + float3(0.611401080, -0.381703176, -0.008667920);
        c = c * x + float3(0.519630740, -0.067227836, -0.051431532);
        c = c * x + float3(-1.051852418, 0.546703438, 0.080640578);
        c = c * x + float3(-0.047039546, -0.453009129, -0.044237040);
        c = c * x + float3(1.212213354, 0.144122503, 0.009051981);
        float r = saturate(roughness);
        return c.x + r * (c.y + r * c.z);
    }

    float3 DisneySSSBRDF(float NdotL, float NdotV, float LdotH, float3 rho,
        float roughness, float3 F, float normalization)
    {
        float Fss90 = LdotH * LdotH * saturate(roughness);
        float lightScatter = 1.0 + (Fss90 - 1.0) * pow(1.0 - saturate(NdotL), 5.0);
        float viewScatter = 1.0 + (Fss90 - 1.0) * pow(1.0 - saturate(NdotV), 5.0);
        float shape = 1.25 * (lightScatter * viewScatter *
            (1.0 / max(NdotL + NdotV, 1e-4) - 0.5) + 0.5);
        return (1.0 - F) * rho * (shape / (PI * normalization));
    }

    float3 EvaluateRRSSSDiffuse(float3 N, float3 L, float3 V, float3 rho, float roughness,
        float3 F0, float amount, float normalization)
    {
        float NdotL = dot(N, L);
        float NdotV = dot(N, V);
        if (NdotL <= 0.0 || NdotV <= 0.0) return 0.0;
        float3 H = normalize(L + V);
        float LdotH = saturate(dot(L, H));
        float3 F = fresnelSchlick(LdotH, F0);
        float3 baseDiffuse;
        #if DIFFUSE_METHOD == 1
            float3 T, B;
            BuildOrthonormalBasis(N, T, B);
            float3 wi = float3(dot(L, T), dot(L, B), NdotL);
            float3 wo = float3(dot(V, T), dot(V, B), NdotV);
            baseDiffuse = (1.0 - F) * f_EON(rho, roughness, wi, wo, USE_ACCURATE_DIFFUSE_BRDF);
        #elif DIFFUSE_METHOD == 2
            float3 FV = fresnelSchlick(NdotV, F0);
            float3 FL = fresnelSchlick(NdotL, F0);
            float facing = 0.5 + 2.0 * LdotH * LdotH * roughness;
            baseDiffuse = (1.0 - FV) * (1.0 - FL) * rho / PI *
                (1.0 + (facing - 1.0) * pow(1.0 - NdotV, 5.0)) *
                (1.0 + (facing - 1.0) * pow(1.0 - NdotL, 5.0));
        #else
            baseDiffuse = (1.0 - F) * rho / PI;
        #endif
        float3 subsurface = DisneySSSBRDF(NdotL, NdotV, LdotH, rho, roughness, F, normalization);
        return lerp(baseDiffuse, subsurface, amount);
    }

    // Computes EON directional albedo:
    float3 E_EON(float3 rho, float r, float3 wi_local, bool exact)
    {
        float mu_i = wi_local.z; // Input angle cos
        float AF = 1.0f / (1.0f + constant1_FON * r); // FON A coefficient
        float EF = exact ? E_FON_exact(mu_i, r): // FON wi albedo (exact)
        E_FON_approx(mu_i, r); // FON wi albedo (approx)
        float avgEF = AF * (1.0f + constant2_FON * r); // Average albedo
        float3 rho_ms = (rho * rho) * avgEF / (float3(1.0f.xxx) - rho * (1.0f - avgEF));
        return rho * EF + rho_ms * (1.0f - EF);
    }

    void ltc_coeffs(float mu, float r,
    out float a, out float b, out float c, out float d)
    {
        a = 1.0f + r*(0.303392f + (-0.518982f + 0.111709f*mu)*mu + (-0.276266f + 0.335918f*mu)*r);
        b = r*(-1.16407f + 1.15859f*mu + (0.150815f - 0.150105f*mu)*r)/(mu*mu*mu - 1.43545f);
        c = 1.0f + r*(0.20013f + (-0.506373f + 0.261777f*mu)*mu);
        d = r*(0.540852f + (-1.01625f + 0.475392f*mu)*mu)/(-1.0743f + (0.0725628f + mu)*mu);
    }
    float3x3 orthonormal_basis_ltc(float3 w)
    {
        float lenSqr = dot(w.xy, w.xy);

        float3 X = lenSqr > 0.0f ? float3(w.x, w.y, 0.0f) * rsqrt(lenSqr) : float3(1.0f, 0.0f, 0.0f);

        float3 Y = float3(-X.y, X.x, 0.0f);

        return float3x3(X, Y, float3(0.0f, 0.0f, 1.0f));
    }
    float4 cltc_sample(float3 wo_local, float r, float u1, float u2)
    {
        float a, b, c, d;
        ltc_coeffs(wo_local.z, r, a, b, c, d);

        float R = sqrt(u1);
        float phi = 2.0f * PI * u2;

        float x = R * cos(phi);
        float y = R * sin(phi);

        float vz = 1.0f / sqrt(d * d + 1.0f);
        float s = 0.5f * (1.0f + vz);

        x = -lerp(sqrt(1.0f - y * y), x, s);

        float3 wh = float3(x, y, sqrt(max(1.0f - (x * x + y * y), 0.0f)));

        float pdf_wh = wh.z / (PI * s);

        float3 wi = float3(a * wh.x + b * wh.z, c * wh.y, d * wh.x + wh.z);

        float len = length(wi);
        float detM = c * (a - b * d);

        float pdf_wi = pdf_wh * len * len * len / detM;

        float3x3 fromLTC = orthonormal_basis_ltc(wo_local);

        // Matches: fromLTC * wi
        wi = normalize(mul(fromLTC, wi));

        return float4(wi, pdf_wi);
    }
    float cltc_pdf(float3 wo_local,float3 wi_local, float r)
    {
        float3x3 toLTC = transpose(orthonormal_basis_ltc(wo_local));

        // Matches: toLTC * wi_local
        float3 wi = mul(toLTC, wi_local);

        float a, b, c, d;
        ltc_coeffs(wo_local.z, r, a, b, c, d);

        float detM = c * (a - b * d);

        float3 wh = float3(c * (wi.x - b * wi.z), (a - b * d) * wi.y, -c * (d * wi.x - a * wi.z));

        float lenSqr = dot(wh, wh);

        float vz = 1.0f / sqrt(d * d + 1.0f);
        float s = 0.5f * (1.0f + vz);

        float pdf = detM * detM /(lenSqr * lenSqr) *max(wh.z, 0.0f) /(PI * s);

        return pdf;
    }

    float3 uniform_lobe_sample(float u1, float u2)
    {
        float sinTheta = sqrt(1.0f - u1*u1); float phi = 2.0f * PI * u2;
        return float3(sinTheta * cos(phi), sinTheta * sin(phi), u1);
    }
    // Samples (via CLTC) from EON BRDF, given inputs:
    // rho = single-scattering albedo parameter
    // wo_local = direction of outgoing ray (directed away from vertex)
    // r = roughness in [0, 1]
    // u1, u2 = IID uniform random numbers in [0,1]
    // Returns vec4(vec3(wi_local), pdf)
    float4 sample_EON(float3 wo_local, float r, float u1, float u2)
    {
        float mu = wo_local.z;
        float P_u = pow(r, 0.1f) * (0.162925f + (-0.372058f + (0.538233f - 0.290822f*mu)*mu)*mu);
        float P_c = 1.0f - P_u; // Probability of CLTC sample
        float4 wi; float pdf_c;
        if (u1 <= P_u) {
            u1 = u1 / P_u;
            wi.rgb = uniform_lobe_sample(u1, u2); // Sample wi from uniform lobe
        pdf_c = cltc_pdf(wo_local, wi.xyz, r); } // Evaluate CLTC PDF at wi
        else {
            u1 = (u1 - P_u) / P_c;
            wi = cltc_sample(wo_local, r, u1, u2); // Sample wi from CLTC lobe
        pdf_c = wi.w; }
        const float pdf_u = 1.0f / (2.0f * PI);
        wi.w = P_u*pdf_u + P_c*pdf_c; // MIS PDF of wi
        return wi;
    }
    // PDF corresponding to the above sampling routine
    float pdf_EON(float3 wo_local, float3 wi_local, float r)
    {
        float mu = wo_local.z;
        float P_u = pow(r, 0.1f) * (0.162925f + (-0.372058f + (0.538233f - 0.290822f*mu)*mu)*mu);
        float P_c = 1.0f - P_u;
        float pdf_c = cltc_pdf(wo_local, wi_local, r);
        const float pdf_u = 1.0f / (2.0f * PI);
        return P_u*pdf_u + P_c*pdf_c;
    }


    

#endif //BRDF_HLSL