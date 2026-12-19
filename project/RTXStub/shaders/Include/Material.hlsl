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

#ifndef __MATERIAL_HLSL__
    #define __MATERIAL_HLSL__

    #include "Generated/Signature.hlsl"
    #include "Constants.hlsl"
    #include "Util.hlsl"
    #include "Water.hlsl"
    #include "colors.hlsl"
    #include "Tonemapping.hlsl"

    

    struct HitInfo
    {
        float rayT;
        bool frontFacing;
        float2 barycentric2;
        uint materialType; // See MATERIAL_TYPE macros in Constants.hlsl
        uint objectInstanceIndex;
        uint primitiveId;
    };

    HitInfo GetCommittedHitInfo(RayQuery<RAY_FLAG_NONE> q)
    {
        HitInfo hitInfo;
        hitInfo.rayT = q.CommittedRayT();
        hitInfo.frontFacing = q.CommittedTriangleFrontFace();
        hitInfo.barycentric2 = q.CommittedTriangleBarycentrics();
        hitInfo.materialType = q.CommittedInstanceID();
        hitInfo.objectInstanceIndex = q.CommittedInstanceIndex();
        hitInfo.primitiveId = q.CommittedPrimitiveIndex();
        return hitInfo;
    };

    HitInfo GetCandidateHitInfo(RayQuery<RAY_FLAG_NONE> q)
    {
        HitInfo hitInfo;
        hitInfo.rayT = q.CandidateTriangleRayT();
        hitInfo.frontFacing = q.CandidateTriangleFrontFace();
        hitInfo.barycentric2 = q.CandidateTriangleBarycentrics();
        hitInfo.materialType = q.CandidateInstanceID();
        hitInfo.objectInstanceIndex = q.CandidateInstanceIndex();
        hitInfo.primitiveId = q.CandidatePrimitiveIndex();
        return hitInfo;
    };

    struct GeometryInfo
    {
        float3 barycentric;

        // TBN
        float3 modelSpaceGeometryTangent;
        float3 modelSpaceGeometryBitangent;
        float3 modelSpaceGeometryNormal;

        // Vertex attributes
        float3 modelSpacePosition;
        float3 modelSpaceVertexNormal; // May be invalid for certain objects, check if normalByteOffset is not 0
        float4 color;
        float2 uv0;
        // float2 uv1;
        // float2 uv2;
        // float2 uv3;
        uint pbrTextureDataIndex; // Optional, equals to kInvalidPBRTextureHandle if inapplicable.
        float3 modelSpacePreviousPosition; // Optional, equals to 0 by default. Check for kObjectInstanceFlagHasMotionVectors flag to see if it's applicable.
    };

    GeometryInfo GetGeometryInfo(HitInfo hitInfo, ObjectInstance objectInstance) {
        GeometryInfo geometryInfo;

        uint positionByteOffset = objectInstance.offsetPack1 & 0xff;
        uint normalByteOffset = objectInstance.offsetPack1 >> 8;
        uint colorByteOffset = objectInstance.offsetPack2 & 0xff;
        uint uv0ByteOffset = objectInstance.offsetPack2 >> 8;
        uint uv1ByteOffset = objectInstance.offsetPack3 & 0xff;
        uint uv2ByteOffset = objectInstance.offsetPack3 >> 8;
        uint uv3ByteOffset = objectInstance.offsetPack4 & 0xff;
        uint PBRTextureIdByteOffset = objectInstance.offsetPack4 >> 8;
        uint previousPositionOffset = objectInstance.offsetPack5 & 0xff;
        uint mediaType = objectInstance.offsetPack5 >> 8; // See MEDIA_TYPE macros in Constants.hlsl

        ByteAddressBuffer vertexBuffer = vertexBuffers[objectInstance.vbIdx];

        uint firstVertexOffsetInQuad = (hitInfo.primitiveId / 2) * 4;
        uint3 vertices = firstVertexOffsetInQuad + (hitInfo.primitiveId & 1 ? uint3(2, 3, 0) : uint3(0, 1, 2)); // Choose 3 vertices based on whether this is the first or second triangle in the quad.
        geometryInfo.barycentric = float3(1 - hitInfo.barycentric2.x - hitInfo.barycentric2.y, hitInfo.barycentric2.xy);

        float2 uvs[3];
        float3 positions[3];
        geometryInfo.uv0 = 0..xx;
        geometryInfo.color = 0..xxxx;
        geometryInfo.modelSpacePosition = 0..xxx;
        geometryInfo.modelSpacePreviousPosition = 0..xxx;
        geometryInfo.modelSpaceVertexNormal = 0..xxx;

        [unroll]
        for (uint i = 0; i < 3; ++i)
        {
            // Note: use vertexOffsetInBaseVertices for vanilla vertexBuffers and vertexOffsetInParallelVertices for custom buffers (face buffers and irradiance cache)
            uint address = (vertices[i] + objectInstance.vertexOffsetInBaseVertices) * objectInstance.vertexStride;

            positions[i] = vertexBuffer.Load<float16_t3>(address + positionByteOffset);
            geometryInfo.modelSpacePosition += geometryInfo.barycentric[i] * positions[i];

            // TODO: sometimes the game may not supply motion vector offset, in that case do we also check for `previousPositionOffset != 0`
            // or should this be left as is, since in that case it will use offset of 0 which is a curent frame position?
            if (objectInstance.flags & kObjectInstanceFlagHasMotionVectors)
            {
                geometryInfo.modelSpacePreviousPosition += geometryInfo.barycentric[i] * vertexBuffer.Load<float16_t3>(address + previousPositionOffset);
            }

            geometryInfo.color += geometryInfo.barycentric[i] * unpackVertexColor(vertexBuffer.Load(address + colorByteOffset));
            geometryInfo.modelSpaceVertexNormal += geometryInfo.barycentric[i] * unpackNormal(vertexBuffer.Load(address + normalByteOffset)).xyz;
            uvs[i] = unpackVertexUV(vertexBuffer.Load(address + uv0ByteOffset), objectInstance.flags & kObjectInstanceFlagUsesUvBiasPacking);
            geometryInfo.uv0 += geometryInfo.barycentric[i] * uvs[i];
        }

        // Catch cases where vertex color is not provided (block breaking overlay).
        if (!colorByteOffset) geometryInfo.color = 1;

        // Block breaking overlay has a different vertex format which uses full float32 instead of float16 for geometry position, so we have to read position for it here, as a special case.
        const bool isBlockBreakingOverlay = objectInstance.flags == (kObjectInstanceFlagAlphaTestThresholdHalf | kObjectInstanceFlagTextureAlphaControlsVertexColor);
        if (isBlockBreakingOverlay) {
            geometryInfo.modelSpacePosition = 0..xxx;
            [unroll]
            for (uint i = 0; i < 3; ++i)
            {
                uint address = (vertices[i] + objectInstance.vertexOffsetInBaseVertices) * objectInstance.vertexStride;

                positions[i] = vertexBuffer.Load<float3>(address + positionByteOffset);
                geometryInfo.modelSpacePosition += geometryInfo.barycentric[i] * positions[i];
            }
        }

        geometryInfo.modelSpaceGeometryNormal = normalize(cross((positions[1] - positions[0]), (positions[2] - positions[0])));
        // vertexNormal = normalize(vertexNormal); // Vertex normal is not normalized as GeometryInfo is meant to pass raw attribute values.

        // To compute tangent and bitangent (aligned to UV), we have to solve for T and B from:

        // |T.x, B.x|                                |v1.x-v0.x, v2.x-v0.x|
        // |T.y, B.y| * |uv1.x-uv0.x, uv2.x-uv0.x| = |v1.y-v0.y, v2.y-v0.y|
        // |T.z, B.z|   |uv1.y-uv0.y, uv2.y-uv0.y|   |v1.z-v0.z, v2.z-v0.z|

        // In general form: A * B = C
        // Solution: A = C * transpose(inverse(transpose(B)))

        float2 dUV1 = uvs[1] - uvs[0];
        float2 dUV2 = uvs[2] - uvs[0];

        float det = determinant(float2x2(dUV1, dUV2));

        if (det == 0.0)
        {
            // If UV change is not sufficient enough to find T and B, use arbitrary vectors instead.
            // Fixes NANs in end portal.

            float3 helperVec = abs(dot(float3(0, 1, 0), geometryInfo.modelSpaceGeometryNormal)) > 0.99 ? float3(1, 0, 0) : float3(0, 1, 0);

            geometryInfo.modelSpaceGeometryTangent = cross(geometryInfo.modelSpaceGeometryNormal, helperVec);
            geometryInfo.modelSpaceGeometryBitangent = cross(geometryInfo.modelSpaceGeometryNormal, geometryInfo.modelSpaceGeometryTangent);
        }
        else
        {
            // No need to divide by determinant since vectors will be normalized and we only need the sign.
            det = det < 0 ? -1 : 1;

            // Eliminate 2 multiplications by multiplying float2 instead of float3.
            dUV1 *= det;
            dUV2 *= det;

            float3 dPos1 = positions[1] - positions[0];
            float3 dPos2 = positions[2] - positions[0];

            geometryInfo.modelSpaceGeometryTangent = dUV2.y * dPos1 - dUV1.y * dPos2;
            geometryInfo.modelSpaceGeometryBitangent = dUV1.x * dPos2 - dUV2.x * dPos1;
        }
        // Tip: tangent and bitangent can be pre-calculated from CalculateFaceData pass and stored in faceDataBuffers.
        geometryInfo.modelSpaceGeometryTangent = normalize(geometryInfo.modelSpaceGeometryTangent);
        geometryInfo.modelSpaceGeometryBitangent = normalize(geometryInfo.modelSpaceGeometryBitangent);

        geometryInfo.pbrTextureDataIndex = PBRTextureIdByteOffset ? 
        vertexBuffer.Load<uint>((vertices[0] + objectInstance.vertexOffsetInBaseVertices) * objectInstance.vertexStride + PBRTextureIdByteOffset) // TODO: is `& 0xffff` needed?
        : kInvalidPBRTextureHandle;

        return geometryInfo;
    }

    struct SurfaceInfo
    {
        float3 color;
        float alpha;
        bool shouldDiscard;

        float3 position;
        float3 prevPosition;

        float metalness;
        float emissive;
        float roughness;
        float subsurface;

        float3 normal;
        float3 F0;

        void Init()
        {
            color = 0;
            alpha = 0;
            shouldDiscard = false;

            position = 0;
            prevPosition = 0;

            metalness = 0;
            emissive = 0;
            roughness = 1;
            subsurface = 0;

            normal = 0;
            // general F0 for a dielectric surface
            F0 = 0.04;
        }
    };

    // Shared opacity remap for alpha-blended material transport and shadow rays.
    float RemapAlphaBlendOpacity(float alpha)
    {
        alpha = saturate(alpha);
        return alpha <= 0.50f 
        ? alpha * (MINIMUM_ALPHA_BLEND_OPACITY / 0.50f)
        : lerp(MINIMUM_ALPHA_BLEND_OPACITY, 1.0f,
        pow(saturate((alpha - 0.50f) / 0.50f), ALPHA_BLEND_OPACITY_CURVE));
    }

    // Preserve the vanilla alpha value, but use alpha 0.5 as the boundary where
    // the alpha-blend surface begins contributing diffuse reflection.
    float GetAlphaBlendDiffuseWeight(float alpha)
    {
        return saturate((saturate(alpha) - 0.5f) * 2.0f);
    }

    float3 GetAlphaBlendTransmissionTint(float3 surfaceColor)
    {
        // A ray usually crosses both entry and exit interfaces. Split the material
        // tint across those interfaces so the pair applies the original tint once,
        // rather than squaring it and making colored glass too dark.
        return sqrt(saturate(ACEScgToLinearSRGB(surfaceColor)));
    }

    // The following material code was created by combining shading logic from Actor, ActorGlint, ActorTint, and ActorMultiTexture materials
    void EvaluateActorMaterial(ObjectInstance objectInstance, HitInfo hitInfo, float2 uv, float4 tintColor0, float4 tintColor1, inout float4 color, inout bool shouldDiscard) {
        // List of materials, in priority order
        const uint kMaterialActorGlint        = (1 << 0);
        const uint kMaterialActorMultiTexture = (1 << 1);
        const uint kMaterialActorTint         = (1 << 2);
        const uint kMaterialActor             = (1 << 3);

        uint actorMaterial;
        if (objectInstance.flags & kObjectInstanceFlagGlint) {
            actorMaterial = kMaterialActorGlint;
            } else if (objectInstance.flags & kObjectInstanceFlagMultiTexture) {
            actorMaterial = kMaterialActorMultiTexture;
            } else if ((objectInstance.flags & kObjectInstanceFlagMultiplicativeTint) && !(objectInstance.flags & kObjectInstanceFlagUsesOverlayColor)) {
            // When both OverlayColor and MultiplicativeTintColor are present, overlay takes priority
            // and overwrites tintColor1, so we cannot properly support ActorTint while overlay is used.
            actorMaterial = kMaterialActorTint;
            } else {
            actorMaterial = kMaterialActor;
        }

        float4 tex1;
        if (objectInstance.secondaryTextureIdx != 0xffff)
        {
            tex1 = textures[objectInstance.secondaryTextureIdx].SampleLevel(defaultSampler, uv, 0);

            // MASKED_MULTITEXTURE
            if (objectInstance.flags & kObjectInstanceFlagMaskedMultiTexture)
            {
                bool maskedTexture = (tex1.r + tex1.g + tex1.b) * (1.0 - tex1.a) > 0.0;
                color = maskedTexture ? color : tex1;
            }
        }

        // applyChangeColor()
        if (hitInfo.materialType != MATERIAL_TYPE_ALPHA_TEST || (actorMaterial & (kMaterialActorMultiTexture | kMaterialActorTint)))
        {
            // Since it's not currently possible to reliably detect CHANGE_COLOR__MULTI or CHANGE_COLOR__ON
            // assume that CHANGE_COLOR__ON is always on. CHANGE_COLOR__MULTI is never used in vanilla game so we ignore it here
            color.rgb *= lerp(1..xxx, tintColor0.rgb, color.a);
            color.a *= tintColor0.a; // This should be safe as long as tintColor0.a is always 1 by default for actors
        }
        
        
        float alpha = color.a;
        if (objectInstance.secondaryTextureIdx != 0xffff)
        {
            // applySecondColorTint()
            if ((actorMaterial & kMaterialActorTint) && hitInfo.materialType != MATERIAL_TYPE_ALPHA_BLEND)
            {
                alpha = tex1.a;
                color.rgb = lerp(color.rgb, tintColor1.rgb * tex1.rgb, tex1.a);
            }

            // MULTI_TEXTURE
            if (objectInstance.tertiaryTextureIdx != 0xffff && (actorMaterial & kMaterialActorMultiTexture))
            {
                // applyMultitextureAlbedo()
                float4 tex2 = textures[objectInstance.tertiaryTextureIdx].SampleLevel(defaultSampler, uv, 0);

                alpha = tex1.a;
                color.rgb = lerp(color.rgb, tex1.rgb, tex1.a);

                // applySecondTextureColor()
                #if 0
                    // No way to know whether COLOR_SECOND_TEXTURE is set or not.
                    if (true)
                    {
                        // COLOR_SECOND_TEXTURE
                        if (tex2.a > 0.0)
                        {
                            color.rgb = lerp(tex2.rgb, tex2.rgb * tintColor0.rgb, tex2.a);
                        }
                    }
                    else
                    {
                        // !COLOR_SECOND_TEXTURE
                        color.rgb = lerp(color.rgb, tex2.rgb, tex2.a);
                    }
                #else
                    // Combination of the two vanilla approaches above, tho it's technically different from vanilla graphics rendering logic.
                    color.rgb = lerp(color.rgb, tex2.rgb * tintColor0.rgb, tex2.a);
                #endif
            }
        }

        // ALPHA_TEST
        const float ActorFPEpsilon = 1e-5;
        if (hitInfo.materialType == MATERIAL_TYPE_ALPHA_TEST)
        {
            if (actorMaterial & kMaterialActorTint)
            {
                shouldDiscard = (color.a + alpha) < ActorFPEpsilon;
            }
            else if (actorMaterial & kMaterialActorMultiTexture)
            {
                shouldDiscard = color.a < 0.5 && alpha <= ActorFPEpsilon;
            }
            else
            {
                // No way to reliably detect CHANGE_COLOR macros, so pick your default logic here.
                if (true) {
                    // CHANGE_COLOR__ON || CHANGE_COLOR__MULTI 
                    shouldDiscard = alpha < ActorFPEpsilon;
                    } else {
                    // CHANGE_COLOR__OFF
                    shouldDiscard = alpha < 0.5; // Note that this breaks leather armor.
                }
            }

            // applyChangeColor()
            if (actorMaterial & (kMaterialActorGlint | kMaterialActor))
            {
                // Since it's not currently possible to reliably detect CHANGE_COLOR__MULTI or CHANGE_COLOR__ON
                // assume that CHANGE_COLOR__ON is always on. CHANGE_COLOR__MULTI is never used in vanilla game so we ignore it here.
                color.rgb *= lerp(1..xxx, tintColor0.rgb, color.a);
                color.a *= tintColor0.a; // No way to detect shouldChangeAlpha so assume that most actors modify alpha.
            }
        }
    }

    // Flipbook textures still get the packed height normals flag, but every animation
    // tick the game copies the raw heightmap frame into the packed tile, so the texel
    // is just a grey height (r = g = b, a = 1). Decoding that as edge steps gives the
    // same step on all four sides and every pixel gets its own bevel.
    // Real packed data is never grey with alpha 1 (it would need three equal steps
    // and a fourth of exactly +1), so in that case rebuild the steps from the
    // neighbouring heights, kept inside this face's tile.
    // Single-channel heightmaps come through with the height copied into all four
    // channels, so alpha equal to red counts too (and alpha 0, just in case).
    bool IsGrayscaleHeightSample(float4 sampleValue)
    {
        bool rgbIsGreyscale = sampleValue.r == sampleValue.g && sampleValue.g == sampleValue.b;
        bool alphaIsHeightChannel = sampleValue.a == sampleValue.r || sampleValue.a == 0.0 || sampleValue.a == 1.0;
        return rgbIsGreyscale && alphaIsHeightChannel;
    }

    float4 SamplePixelEdgeNormals(
    Texture2D heightAtlas,
    float2 uv,
    float2 tileMin,
    float2 tileMax,
    float2 texelSize){
        float4 packed = heightAtlas.SampleLevel(pointSampler, uv, 0);

        if (!IsGrayscaleHeightSample(packed))
            return mad(packed, 2.0, -1.0);

        float2 minUv = tileMin + texelSize * 0.5;
        float2 maxUv = max(tileMax - texelSize * 0.5, minUv);

        float2 dx = float2(texelSize.x, 0.0);
        float2 dy = float2(0.0, texelSize.y);

        float4 leftTexel = heightAtlas.SampleLevel(pointSampler, clamp(uv - dx, minUv, maxUv), 0);
        float4 rightTexel = heightAtlas.SampleLevel(pointSampler, clamp(uv + dx, minUv, maxUv), 0);
        float4 upTexel = heightAtlas.SampleLevel(pointSampler, clamp(uv - dy, minUv, maxUv), 0);
        float4 downTexel = heightAtlas.SampleLevel(pointSampler, clamp(uv + dy, minUv, maxUv), 0);

        bool neighboursAreGrayscale =
            IsGrayscaleHeightSample(leftTexel) &&
            IsGrayscaleHeightSample(rightTexel) &&
            IsGrayscaleHeightSample(upTexel) &&
            IsGrayscaleHeightSample(downTexel);
        if (!neighboursAreGrayscale)
            return mad(packed, 2.0, -1.0);

        // A flat texel of real packed data is four equal values as well. Packed
        // neighbours agree on the edge they share (both steps add up to 1 once
        // encoded), raw heights almost never do, so keep those as packed.
        const float edgeAgreementTolerance = 2.0 / 255.0;
        bool isFlatPackedData =
        packed.a > 0.0 && packed.a < 1.0 &&
        abs(leftTexel.g + packed.a - 1.0) < edgeAgreementTolerance &&
        abs(rightTexel.a + packed.g - 1.0) < edgeAgreementTolerance &&
        abs(upTexel.b + packed.r - 1.0) < edgeAgreementTolerance &&
        abs(downTexel.r + packed.b - 1.0) < edgeAgreementTolerance;
        if (isFlatPackedData)
        return mad(packed, 2.0, -1.0);

        return packed.r - float4(upTexel.r, rightTexel.r, downTexel.r, leftTexel.r);

    }

    SurfaceInfo MaterialVanilla(HitInfo hitInfo, GeometryInfo geometryInfo, ObjectInstance objectInstance)
    {
        SurfaceInfo surfaceInfo;
        surfaceInfo.Init();

        uint normalByteOffset = objectInstance.offsetPack1 >> 8;
        float3 modelSpaceNormal = normalByteOffset ? geometryInfo.modelSpaceVertexNormal : geometryInfo.modelSpaceGeometryNormal;
        float3 worldGeometryNormal = normalize(mul(geometryInfo.modelSpaceGeometryNormal, (float3x3)objectInstance.modelToWorld));
        surfaceInfo.normal = safeNormalize(mul(modelSpaceNormal, (float3x3)objectInstance.modelToWorld), worldGeometryNormal);

        surfaceInfo.position = mul(float4(geometryInfo.modelSpacePosition, 1), objectInstance.modelToWorld);
        surfaceInfo.prevPosition = mul(float4((objectInstance.flags & kObjectInstanceFlagHasMotionVectors) ? geometryInfo.modelSpacePreviousPosition : geometryInfo.modelSpacePosition, 1), objectInstance.prevModelToWorld);

        float4 color = 1..xxxx;
        float4 vertColor = geometryInfo.color;
        float2 uv = geometryInfo.uv0;
        float3 F0 = surfaceInfo.F0;


        bool isBanner = objectInstance.flags & kObjectInstanceFlagTextureAlphaControlsVertexColor && hitInfo.materialType == MATERIAL_TYPE_OPAQUE;

        Texture2D colorTex = textures[objectInstance.colourTextureIdx != 0xffff ? objectInstance.colourTextureIdx : g_view.missingTextureIndex];
        if (objectInstance.colourTextureIdx != 0xffff)
        {
            // Banner UV fix
            if (isBanner)
            {
                float2 size;
                colorTex.GetDimensions(size.x, size.y);
                uv += 1.0 / size;
            }
            color = colorTex.SampleLevel(defaultSampler, uv, 0);
        }
        bool discardAlphaBlend;
        if(hitInfo.materialType == MATERIAL_TYPE_ALPHA_BLEND)
        {
            discardAlphaBlend = color.a == 0.0;
        }
        
        // For some reason terrain is not treated as having 0.5 threshold so we have to also explicitly test for it, hence the `kObjectInstanceFlagChunk` part in below code.
        // Filled maps in first person or in item frames should also be treated as having 0.5 treshold, so we check for them here, with `!objectInstance.flags`.
        surfaceInfo.shouldDiscard = hitInfo.materialType == MATERIAL_TYPE_ALPHA_TEST 
        && (objectInstance.flags & (kObjectInstanceFlagAlphaTestThresholdHalf | kObjectInstanceFlagChunk) || !objectInstance.flags ? color.a < 0.5 : color.a == 0.0);
        
        

        if (objectInstance.flags & kObjectInstanceFlagHasSeasonsTexture)
        {
            Texture2D seasonsTexture = textures[objectInstance.secondaryTextureIdx];

            vertColor.rgb = lerp(1..xxx, seasonsTexture.SampleLevel(defaultSampler, vertColor.xy, 0).rgb * 2.0, vertColor.z);
            vertColor.rgb *= vertColor.a;
            color.a = 1.0; // In vanilla RenderChunk this only applies to opaque and alpha test passes
        }
        else
        {
            // Some held items (bow, crossbow) have identical texture and vertex colors.
            // Reset vertex color if that's the case, to avoid accidentally squaring albedo.
            if (all(abs(color - vertColor) < 0.001)) vertColor = 1;
        }

        if (isBanner)
        {
            // This logic is used for banners in vanilla MCRTX, to work around the issue of their provided vertex color being 0.
            // This flag is also true for water and block breaking overlay, but it doesn't represent how they are rendered 
            // in vanilla graphics so here we only apply it to banners.
            vertColor.rgb = lerp(vertColor.rgb, 1.xxx, color.a);
        }

        float emissive = 0.0;

        

        
        
        if (objectInstance.flags & kObjectInstanceFlagRemapTransparencyAlpha)
        {
            color.a = saturatedLinearRemapZeroToOne(color.a, 0.5, 1.0f);
        }

        
        // Some surfaces (doors, clouds) have baked-in vanilla shading in vertex color. This code detects and removes this shading, leaving pure unshaded albedo.
        bool isTintShadedSurface = objectInstance.flags & (kObjectInstanceFlagChunk | kObjectInstanceFlagClouds) 
        && !(objectInstance.flags & kObjectInstanceFlagHasSeasonsTexture) 
        && vertColor.r == vertColor.g 
        && vertColor.g == vertColor.b  
        // && vertColor.r <= 0.999 // Doesn't make sense to check if we reset color to 1 anyways.
        && vertColor.a >= 0.999;

        if (isTintShadedSurface) vertColor.rgb = 1;

        color.rgb *= vertColor.rgb;
        if (objectInstance.flags & kObjectInstanceFlagChunk) color.a *= vertColor.a;

        

        // ChangeColor
        float4 tintColor0 = unpackObjectInstanceTintColor(objectInstance.tintColour0);
        // OverlayColor or MultiplicativeTintColor
        float4 tintColor1 = unpackObjectInstanceTintColor(objectInstance.tintColour1);

        const bool isActor = (
        objectInstance.flags & 
        (
        kObjectInstanceFlagHasMotionVectors | 
        kObjectInstanceFlagMaskedMultiTexture | 
        kObjectInstanceFlagMultiTexture | 
        kObjectInstanceFlagMultiplicativeTint | 
        kObjectInstanceFlagUsesOverlayColor | 
        kObjectInstanceFlagGlint
        ) && !(objectInstance.flags & (
        kObjectInstanceFlagHasSeasonsTexture | 
        kObjectInstanceFlagClouds | 
        kObjectInstanceFlagChunk | 
        kObjectInstanceFlagSun | 
        kObjectInstanceFlagMoon
        )
        )
        );

        if (isActor) {
            EvaluateActorMaterial(objectInstance, hitInfo, uv, tintColor0, tintColor1, color, surfaceInfo.shouldDiscard);
        }
        if (hitInfo.materialType == MATERIAL_TYPE_ALPHA_BLEND)
        surfaceInfo.shouldDiscard = discardAlphaBlend;
        
        // Filter for entity_alphatest materials
        if (!(objectInstance.flags & kObjectInstanceFlagChunk) &&
        objectInstance.objectCategory != MATERIAL_TYPE_ALPHA_BLEND &&
        !(objectInstance.flags & kObjectInstanceFlagMultiplicativeTint) &&
        color.a > 0.02)
        {
            // Inverse relationship with alpha to match vanilla renderer behaviour
            float entityEmissive = 1 - color.a;
            if (objectInstance.flags & kObjectInstanceFlagUsesOverlayColor) {
                float4 overlayColour = tintColor1;
                entityEmissive *= lerp(1.0, luminance(overlayColour.rgb), overlayColour.a);
            }
            surfaceInfo.emissive = mad(entityEmissive, entityEmissive, emissive); // Gamma 2 conversion from previous code
        }

        // applyActorDiffuse()
        // applyOverlayColor()
        if (objectInstance.flags & kObjectInstanceFlagUsesOverlayColor)
        {
            color.rgb = lerp(color.rgb, tintColor1.rgb, tintColor1.a);
        }
        // textures are in srgb
        // the render target needs to be linear
        
        // Gather PBR data
        if (geometryInfo.pbrTextureDataIndex != kInvalidPBRTextureHandle)
        {
            PBRTextureData pbr = pbrTextureDataBuffer[geometryInfo.pbrTextureDataIndex];

            // TODO: should we also check for `pbr.flags != kInvalidPBRTextureHandle` ?
            float4 mers = float4(pbr.uniformMetalness, pbr.uniformEmissive, pbr.uniformRoughness, pbr.uniformSubsurface);

            

            if (pbr.flags & kPBRTextureDataFlagHasMaterialTexture)
            {
                float4 texel = colorTex.SampleLevel(defaultSampler, uv * pbr.colourToMaterialUvScale + pbr.colourToMaterialUvBias, 0);
                mers.rgb = texel.rgb;
                if (pbr.flags & kPBRTextureDataFlagHasSubsurfaceChannel)
                mers.a = texel.a;
            }
            
            // encode in gamma 2 to match mcrtx
            emissive = mad(mers.g, mers.g, emissive); 
            surfaceInfo.metalness = mers.r;
            surfaceInfo.metalness = mers.a > mers.r ? 0.0 : mers.r;
            surfaceInfo.emissive = emissive;
            surfaceInfo.roughness = mers.b;
            surfaceInfo.subsurface = mers.a;
            surfaceInfo.subsurface = mers.r > mers.a ? 0.0 : mers.a;

            // Fix the end portal material
            // By default the portal renders as a black surface
            // The original functionality needs to be recreated
            // Thanks Sleepi
            
            if (isEndPortal(objectInstance))
            {
                emissive = 0.0;

                // Colors of the portal layers
                static const float3 COLORS[16] = {
                    float3(0.423529, 0.829411, 0.923529),
                    float3(0.411765, 0.800000, 0.623529),
                    float3(0.290196, 0.419608, 0.835294),
                    float3(0.145098, 0.768627, 0.721569),
                    float3(0.588235, 0.560784, 0.721569),
                    float3(0.478431, 0.858824, 0.654902),
                    float3(0.564706, 0.858824, 0.847059),
                    float3(0.243137, 0.866667, 0.545098),
                    float3(0.125490, 0.545098, 0.521569),
                    float3(0.521569, 0.517647, 0.713725),
                    float3(0.411765, 0.549020, 0.517647),
                    float3(0.164706, 0.705882, 0.709804),
                    float3(0.231373, 0.796078, 0.658824),
                    float3(0.168627, 0.545098, 0.847059),
                    float3(0.325490, 0.721569, 0.517647),
                    float3(0.282353, 0.552941, 0.615686)
                };

                float3 portalColour = float3(0, 0, 0);
                float3 rayDir = normalize(surfaceInfo.position - g_view.viewOriginSteveSpace);

                // Axis-aligned TBN basis
                float3 normal = surfaceInfo.normal;
                float3 tangent = abs(normal.y) > 0.95f ? float3(0, 0, 1) :
                normalize(cross(normal, float3(0, 1, 0)));
                float3 bitanget = cross(tangent, normal);

                for (int layer = 0; layer < 16; layer++)
                {
                    #if END_PORTAL_WORLD_SPACE
                        // World space portal
                        float3 worldPos = surfaceInfo.position - g_view.waveWorksOriginInSteveSpace + (-1 / dot(rayDir, normal)) * rayDir * (layer + 1) * 0.8;
                    #else
                        // Local space portal
                        float3 worldPos = surfaceInfo.position + (-1 / dot(rayDir, normal)) * rayDir * (layer + 1) * 0.8;
                    #endif

                    float2 uv;
                    uv.x = dot(worldPos, tangent);
                    uv.y = dot(worldPos, bitanget);

                    float rotation = layer * layer;
                    float sinr, cosr;
                    sincos(rotation, sinr, cosr);
                    uv = float2(uv.x * cosr - uv.y * sinr,
                    uv.x * sinr + uv.y * cosr);

                    uv.y += g_view.time * 0.1; // Scrolling texture
                    float scale = 22.5 / (0.125 * layer + 1.0);
                    uv = frac(uv / scale);

                    float4 sample = colorTex.SampleLevel(defaultSampler, uv, 0);
                    portalColour += SRGBToLinear(sample.rgb) * COLORS[layer] / (0.125 * layer * layer + 1.0);

                    if (emissive == 0.0)
                    emissive = (sample.a * sample.a) * 0.0125;
                }
                surfaceInfo.emissive = emissive;
                surfaceInfo.color.rgb = LinearSRGBToACEScg(portalColour);
                surfaceInfo.metalness = 1.0;
                surfaceInfo.roughness = 1.0;
                surfaceInfo.subsurface = 0.0;
            }

           if (pbr.flags & (kPBRTextureDataFlagHasNormalTexture | kPBRTextureDataFlagHasHeightMapTexture | kPBRTextureDataFlagHasPackedHeightNormalsTexture))
            {
                float2 normalUV = uv * pbr.colourToNormalUvScale + pbr.colourToNormalUvBias;
                float2 widthHeight;
                colorTex.GetDimensions(widthHeight.x, widthHeight.y);
                float2 texelSize = 1.0 / widthHeight;
                float2 tileMin = min(pbr.colourToNormalUvBias, pbr.colourToNormalUvBias + pbr.colourToNormalUvScale);
                float2 tileMax = max(pbr.colourToNormalUvBias, pbr.colourToNormalUvBias + pbr.colourToNormalUvScale);

                float3 texNormal = float3(0, 0, 1);
                if (pbr.flags & kPBRTextureDataFlagHasNormalTexture)
                {
                    float2 filteredNormalUV = clamp(normalUV, tileMin + texelSize, tileMax - texelSize);
                    float2 texel = colorTex.SampleLevel(defaultSampler, filteredNormalUV, 0).rg;
                    texel = 2 * texel - 1;
                    texNormal = normalize(float3(texel, sqrt(max(0, 1 - dot(texel, texel)))));
                }
                else {
                    bool isPackedHeightmap = pbr.flags & kPBRTextureDataFlagHasPackedHeightNormalsTexture;
                    if (isPackedHeightmap)
                    {
                        // This code is based on the Vibrant Visuals implementation of heightmaps, with packed egde normals.

                        // g_view.heightMapPixelEdgeWidth = 1/12
                        // g_view.recipHeightMapDepth = 1/4
                        const float kHeightMapFlattenEpsilon = 0.005;
                        float4 pixelEgdeNormals = SamplePixelEdgeNormals(colorTex, normalUV, tileMin, tileMax, texelSize);
                        float2 nudgeSampleCoord = frac(normalUV * widthHeight);
                        float2 upperEdgeWeight = smoothstep(
                            1.0 - g_view.heightMapPixelEdgeWidth,
                            1.0,
                            nudgeSampleCoord);
                        float2 lowerEdgeWeight = 1.0 - smoothstep(
                            0.0,
                            g_view.heightMapPixelEdgeWidth,
                            nudgeSampleCoord);
                        texNormal.xy = pixelEgdeNormals.yz * upperEdgeWeight -
                            pixelEgdeNormals.wx * lowerEdgeWeight;
                        texNormal.xy *= step(kHeightMapFlattenEpsilon, abs(texNormal.xy));
                        texNormal.z = g_view.recipHeightMapDepth;
                    }
                    else
                    {
                        // This code is based on the Vibrant Visuals implementation of traditional grayscale heightmaps.

                        float2 pixelCoord = normalUV * widthHeight;
                        {
                            const float kNudgePixelCentreDistEpsilon = 0.0625;
                            const float kNudgeUvEpsilon = 0.25 / 65536.;
                            float2 nudgeSampleCoord = frac(pixelCoord);
                            if (abs(nudgeSampleCoord.x - 0.5) < kNudgePixelCentreDistEpsilon)
                            {
                                normalUV.x += (nudgeSampleCoord.x > 0.5f) ? kNudgeUvEpsilon : -kNudgeUvEpsilon;
                            }
                            if (abs(nudgeSampleCoord.y - 0.5) < kNudgePixelCentreDistEpsilon)
                            {
                                normalUV.y += (nudgeSampleCoord.y > 0.5f) ? kNudgeUvEpsilon : -kNudgeUvEpsilon;
                            }
                        }
                        float4 heightSamples = colorTex.Gather(pointSampler, normalUV, 0);
                        float2 subPixelCoord = frac(pixelCoord + 0.5);
                        const float kBevelMode = 0.0;
                        float2 axisSamplePair = (subPixelCoord.y > 0.5) ? heightSamples.xy : heightSamples.wz;
                        float axisBevelCentreSampleCoord = subPixelCoord.x;
                        axisBevelCentreSampleCoord += ((axisSamplePair.x > axisSamplePair.y) ? g_view.heightMapPixelEdgeWidth : -g_view.heightMapPixelEdgeWidth) * kBevelMode;
                        int2 axisSampleIndices = int2(clamp(float2(axisBevelCentreSampleCoord - g_view.heightMapPixelEdgeWidth, axisBevelCentreSampleCoord + g_view.heightMapPixelEdgeWidth) * 2.f, 0.0, 1.0));
                        texNormal.x = (axisSamplePair[axisSampleIndices.x] - axisSamplePair[axisSampleIndices.y]);
                        axisSamplePair = (subPixelCoord.x > 0.5f) ? heightSamples.zy : heightSamples.wx;
                        axisBevelCentreSampleCoord = subPixelCoord.y;
                        axisBevelCentreSampleCoord += ((axisSamplePair.x > axisSamplePair.y) ? g_view.heightMapPixelEdgeWidth : -g_view.heightMapPixelEdgeWidth) * kBevelMode;
                        axisSampleIndices = int2(clamp(float2(axisBevelCentreSampleCoord - g_view.heightMapPixelEdgeWidth, axisBevelCentreSampleCoord + g_view.heightMapPixelEdgeWidth) * 2.f, 0.0, 1.0));
                        texNormal.y = (axisSamplePair[axisSampleIndices.x] - axisSamplePair[axisSampleIndices.y]);
                        texNormal.z = g_view.recipHeightMapDepth;
                    }
                }

                texNormal.xy *= saturate(NORMAL_MAP_STRENGTH);
                float normalSlope = length(texNormal.xy) / max(texNormal.z, 1e-3);
                float slopeRoughness = normalSlope * NORMAL_MAP_ROUGHNESS_SCALE;
                surfaceInfo.roughness = saturate(max(surfaceInfo.roughness, sqrt(slopeRoughness / (1.0 + slopeRoughness))));

                // TODO: in the future make normal computations relative to vertex normal (doesn't make sense to do it now since entities have no PBR textures and blocks have no vertex normals).
                float3x3 TBN = float3x3(
                geometryInfo.modelSpaceGeometryTangent,
                geometryInfo.modelSpaceGeometryBitangent,
                geometryInfo.modelSpaceGeometryNormal
                );
                surfaceInfo.normal = normalize(mul(mul(texNormal, TBN), (float3x3)objectInstance.modelToWorld));
            }
        }
        

        // Invert back facing normals.
        if (!hitInfo.frontFacing) surfaceInfo.normal = -surfaceInfo.normal;
        // small albedo reduction to avoid overly bright surfaces
        if (!isEndPortal(objectInstance))
        {
            surfaceInfo.color = color.rgb;
            surfaceInfo.color = LinearSRGBToACEScg(SRGBToLinear(surfaceInfo.color));
        }
        #if WHITE_FURNACE == 1
            surfaceInfo.color = 1.0.xxx;
            surfaceInfo.metalness = 0.0;
        #endif
        F0 = lerp(F0, surfaceInfo.color, surfaceInfo.metalness);
        surfaceInfo.F0 = F0;
        surfaceInfo.alpha = color.a;

        

        return surfaceInfo;
    }

    // creating a struct for the water material set up since it has more going on
    struct WaterMaterial
    {
        float3 color;
        float roughness;
        float metalness;
        float alpha;
        float3 normal;
        float3 F0;
        float3 IOR;
        
        void SetUp(inout SurfaceInfo surface, in GeometryInfo geom, in ObjectInstance objectInstance, in float3 direction, in int bounceCount, out float parallaxHeight)
        {
            parallaxHeight = 0.0f;
            IOR = float3(1.333, 1.333, 1.333); // Default IOR for water
            color = 1.0;
            roughness = 0.00;
            metalness = 0.0;
            alpha = surface.alpha ;
            F0 = 0.02.xxx;
            // Initialize normal to the surface normal as a fallback just in case
            normal = surface.normal;
            #if ENABLE_WATER_DIFFUSE
                alpha = surface.alpha;
            #else
                alpha = 0.0;
            #endif

            float2 playerXZ = g_view.viewOriginSteveSpace.xz;
            float2 waterXZ = surface.position.xz;
            float distanceFromPlayer = length(waterXZ - playerXZ);

            float waveFade = 1.0 - smoothstep(WAVE_FADE_START, WAVE_FADE_END, distanceFromPlayer);

            float3 flatNormal = normalize(mul(geom.modelSpaceGeometryNormal, (float3x3)objectInstance.modelToWorld));
            
            
            
            GerstnerSample wave;
            
            #if ENABLE_WATER_PARALLAX
                const float waveTimeScale = 0.93f;
                float3 flatPos = surface.position;
                float3 displacedPos = surface.position;
                parallaxHeight = EvaluateWaterParallax(
                surface.position,
                direction,
                flatNormal,
                g_view.waveWorksOriginInSteveSpace.xz,
                g_view.time * waveTimeScale,
                waveFade,
                displacedPos,
                wave
                );
                surface.position = displacedPos;

                if (bounceCount == 0 && abs(flatNormal.y) >= 0.5f && waveFade > 0.01f)
                {
                    float4 previousFrame = getPreviousWaterFrame();
                    float2 currentXZ = flatPos.xz - g_view.waveWorksOriginInSteveSpace.xz;
                    currentXZ -= floor(currentXZ / 1024.0f) * 1024.0f;
                    currentXZ += displacedPos.xz - flatPos.xz;
                    GerstnerSample currentWave = SampleGerstner(currentXZ, g_view.time * waveTimeScale);
                    float2 previousXZ = surface.prevPosition.xz - previousFrame.yz;
                    previousXZ -= floor(previousXZ / 1024.0f) * 1024.0f;
                    previousXZ += displacedPos.xz - flatPos.xz;
                    GerstnerSample previousWave = SampleGerstner(previousXZ, previousFrame.x * waveTimeScale);
                    float2 previousPosXZ = surface.prevPosition.xz + (displacedPos.xz - flatPos.xz);
                    float previousFade = 1.0f - smoothstep(WAVE_FADE_START, WAVE_FADE_END,
                    length(surface.prevPosition.xz - g_view.previousViewOriginSteveSpace.xz));

                    // Track a Gerstner material point; multiple wave directions cannot
                    // be represented exactly by a single motion vector.
                    float2 horizontalMotion = currentWave.horizontalOffset * waveFade -
                    previousWave.horizontalOffset * previousFade;
                    previousXZ -= horizontalMotion;
                    previousWave = SampleGerstner(previousXZ, previousFrame.x * waveTimeScale);
                    previousPosXZ -= horizontalMotion;
                    surface.prevPosition.xz = previousPosXZ;
                    surface.prevPosition.y += (displacedPos.y - flatPos.y) +
                    previousWave.height * previousFade - currentWave.height * waveFade;
                }
                
            #else
                float3 worldPos = surface.position - g_view.waveWorksOriginInSteveSpace;
                worldPos = worldPos - floor(worldPos / 1024.0) * 1024.0;
                wave = SampleGerstner(worldPos.xz, 0.0f);
            #endif

            float3 waveNormal = normalize(cross(wave.dPdz, wave.dPdx));
            float ndotv = max(dot(waveNormal, -direction), 0.0001);
            bool inWater = g_view.cameraIsUnderWater;
            if(!inWater)
            {
                waveNormal = lerp(flatNormal, waveNormal, min(ndotv, 0.5));
            }
            
            normal = normalize(lerp(flatNormal, waveNormal, waveFade));

            // Fade waves out with distance
            float fade = 1.15 - exp(-distanceFromPlayer / 32);

            normal = normalize(lerp(normal, flatNormal, fade));
            
            // roughness = lerp(0.235, roughness, waveFade);
            

            
            
            
            surface.roughness = roughness;
            surface.metalness = metalness;
            surface.alpha = alpha;
            surface.normal = normal;
            surface.F0 = F0;
        }
    };



#endif
