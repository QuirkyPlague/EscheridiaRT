#ifndef SETTINGS_HLSL
#define SETTINGS_HLSL



// 0 = Lambert
// 1 = EON
// 2 = Hammon diffuse

#define DIFFUSE_METHOD 1

#define USE_SPECTRAL 0

#define DO_SAMPLE_LIMITS 0
#define MAX_ACCUMULATED_SAMPLES 256
#define MAX_BOUNCES 4

// Maximum medium segments per subsurface entry, independent of surface bounces.
#ifndef MAX_SSS_STEPS
#define MAX_SSS_STEPS 2
#endif

// Disable random-walk subsurface transport; the RR approximation remains separate.
#ifndef DISABLE_SSS_RANDOM_WALK
#define DISABLE_SSS_RANDOM_WALK 1
#endif

// White furnace test
#define WHITE_FURNACE 0

// If enabled, water will have its alpha channel enabled allowing diffuse contribution, otherwise alpha will be 0.
#define ENABLE_WATER_DIFFUSE 0

// This will enable an HDR color space to use with your HDR monitor
// This WILL require an external plugin like Reshade or Special K
// Nonfunctional for the time being
#define ENABLE_HDR 0

//Tune to your monitor
#define HDR_PEAK_LUMINANCE 750

// What color space your output will use
// 0 SRGB 
// 1 Rec 709
// 2 Rec 2020
// 3 Display P3
// IT IS HIGHLY RECOMMENDED YOU USE Rec 2020 OR Display P3 IF HDR IS ENABLED
#define COLOR_SPACE 2

// 0 = AgX, 1 = ACES 1.3-style SDR output
#ifndef TONEMAP_MODE
#define TONEMAP_MODE 1
#endif

// Artistic peak-channel ACES contrast around middle gray: 1.0 disables the grade; lower values compress the range.
// Must be positive.
#ifndef ACES_CONTRAST
#define ACES_CONTRAST 0.81
#endif

// Softly compress saturated ACES display colors toward gray instead of clipping each channel.
#ifndef ACES_DISPLAY_GAMUT_COMPRESSION
#define ACES_DISPLAY_GAMUT_COMPRESSION 1
#endif

// Display-space dither strength for 8-bit output. 0 disables it.
#ifndef OUTPUT_DITHER_STRENGTH
#define OUTPUT_DITHER_STRENGTH 1.0
#endif

// This disables objects that are not raytraced (sign text, particles stars). This will disable the menu panorama 
// Use this if you want those to not appear in front of DOF for renders
#define DISABLE_RASTER_OBJECTS 0

// Lighting Parameters
#define SUN_AZIMUTH                (0.7)                   // Vanilla: 0.0

// The sun's zenith angle in radians
#define SUN_ZENITH                (PI / 4)                   // Vanilla: 0.0, BetterRTX: PI / 4


#define CHROMATIC_ABERRATION_INTENSITY 0.01

#define ENABLE_DOF 0
// Approximate distances for the type of shot you want
// 0.0-5.0 = close range shots
// 6.0 - 15.0 midrange shot
// 16.0+ = long range shot
#define DOF_FOCAL_DISTANCE 12.25f


// Blur does not scale with focal distance
// Longer focal distance needs more blur if you want a very focused shot
#define DOF_BLUR_STRENGTH 140.725f 


// 0 = circular 
// 1 = polygonal
// with polygonal the shape is dependent on the blade count
#define DOF_APERTURE_SHAPE 1
#define DOF_BLADES 8

#define DOF_APERTURE_ROTATION 180.0


// Increasing this will make shadows softer
// Also makes sunlight brighter or darker
// If radius is made larger sun is more intense
// Recommended to reduce sunlight intensity if increased
#define SUN_RADIUS   0.00465f * 2.5
#define SUN_DISC_RADIUS 0.00465f * 2.5
// Experimental finite-sun visibility against the analytic atmosphere's ground.
#ifndef SUN_DISC_GROUND_VISIBILITY
#define SUN_DISC_GROUND_VISIBILITY 0
#endif
#define SUN_DISC_EDGE_SOFTNESS 0.08f
#define SUN_DISC_LIMB_DARKENING 0.6f
#define SUN_DISC_INTENSITY 25.0f
#define SUN_INTENSITY 12.75
#define RAIN_SUN_INTENSITY_MULTIPLIER 0.045
#define RAIN_BLOOM_BOOST 1.6
#define COMPUTE_BLOOM_STRENGTH 0.175f
#define CLOUD_SHADOW_OPACITY 0.616
#define ENABLE_SUNLIGHT 1

//Allows reading of resource pack fog values to determine shadow opacity
#define DO_RP_CLOUD_OPACITY 0


#define POINT_LIGHT_SHADOW_SAMPLES 1
#define POINT_LIGHT_SHADOW_RADIUS 0.0325
#define EMISSION_STENGTH  3.35

#define POINT_LIGHT_INTENSITY 50.0
// Integer distances in blocks: inverse-square falloff is unchanged until the fade starts.
#define POINT_LIGHT_FADE_START 32
#define POINT_LIGHT_FADE_END 64

// 0 = surface BRDF-aware candidate weights; 1 = cheaper scene-brightness weights.
// Both modes sample a random candidate pool; mode 1 does not build a scene-wide distribution.

#define RIS_LIGHT_SELECTION_MODE 0


// Maximum candidates streamed through the RIS reservoir before tracing the selected light's shadow rays.
// Only applied on the primary (bounceCount == 0) hit -- see RIS_LIGHT_CANDIDATE_COUNT_INDIRECT below.
#define RIS_LIGHT_CANDIDATE_COUNT 6
// Candidate count used on indirect bounces instead, where the noise reduction matters far less
// (throughput has already attenuated the contribution) but the cost is paid on every bounce/pixel.
#define RIS_LIGHT_CANDIDATE_COUNT_INDIRECT 4

// Number of candidate diffuse GI bounce directions resampled via RIS before continuing the path.
// Also primary-hit only; indirect bounces fall back to a single BRDF sample (no resampling).
#define RIS_GI_CANDIDATE_COUNT 12
#define DRAINE_ALPHA 1.05

// Deterimines whether or not the diffuse BRDF should use the accurate or fast calutlation
// 0 = fast     (Less accurate but higher performing)
// 1 = accurate (The correct shading model but slower)
#define USE_ACCURATE_DIFFUSE_BRDF 0
static const bool useFastBRDFApprox =  USE_ACCURATE_DIFFUSE_BRDF;
#define VL_FOG_STEPS 6
#define MAX_FOG_DISTANCE  128

#define DO_RAIN_WETNESS 1
#define RAIN_NORMAL_REDUCTION 0.45

//Sun colors alpha stores intensity
#define DAY_SUN_COLOR float4(1.0,0.95,0.925, 1.05)
#define NOON_SUN_COLOR float4(1.0,0.95,0.925, 1.0)
#define SUNRISE_SUN_COLOR float4(1.0,0.95,0.925, 1.05)
#define MOON_COLOR float4(0.0624, 0.1196, 0.2745, 0.49)

// Half-width of the sun/moon crossfade, expressed as the sun direction's vertical component.
// Must be positive; 0.05 corresponds to approximately 2.9 degrees on either side of the horizon.
#ifndef DAY_NIGHT_BLEND_HEIGHT
#define DAY_NIGHT_BLEND_HEIGHT 0.05
#endif

// End dimension settings
#define ENABLE_END_SUNLIGHT 1
#define END_SUN_COLOR float3(0.738,0.081,0.473)
#define END_SUN_RADIUS 0.135f
#define END_SUN_DIRECTION normalize(float3(0.85, .48, 1.515))
#define END_SUN_INTENSITY 2.165
#define END_SUN_DISC_SIZE 0.091f // Size of the celestiabl body in the end
#define END_SUN_DISC_INTENSITY 82.0 // Recommended you keep this low as it can screw with indirect lighting 
#define USE_ALTERNATE_END_SUN_DISC_COLOR 0
#define END_SUN_DISC_COLOR float3(1.08,0.421,0.04)

#define USE_END_TWIN_SUNS 1
#define END_TWIN_SUN_RADIUS 0.0165f
#define END_TWIN_SUN_DIRECTION normalize(float3(-0.35, 1.68, 4.4715))
#define END_TWIN_SUN_INTENSITY 14
#define END_TWIN_SUN_DISC_SIZE 0.021f
#define END_TWIN_SUN_DISC_INTENSITY 21.0
#define END_TWIN_SUN_COLOR float3(0.258,0.521,0.973)
#define DRAW_END_SUN_DISCS 1

#define END_RAYLEIGH_MULT 1.55
#define END_ZENITH_COLOR float3(0.112, 0.0644, 0.215)
#define END_HORIZON_COLOR float3(0.432, 0.2244, 0.515)
#define END_GROUND_COLOR float3(0.052, 0.00144, 0.0115)
#define END_MIE_COLOR float4(0.311, 0.1437, 0.2775, 0.68)
#define ORIGINAL_END_SKY_INTENSITY 0.035

// End fog
#define OVERRIDE_RP_END_SCATTERING 0
#define END_FOG_ANISOTROPY 0.665
#define END_FOG_INDIRECT_ANISOTROPY 0.65
#define END_FOG_SCATTERING_INTENSITY 1.25
#define END_FOG_DIRECT_SCATTER_BOOST 2.0f
#define END_FOG_SCATTERING_COLOR float3(0.0321, 0.0208, 0.0361)
#define END_FOG_EXTINCTION_INTENSITY 1.0


#define END_ZENITH_BLEND 0.67
#define END_HORIZON_BLEND 11.5
#define END_GROUND_BLEND 0.85

#define FOG_FADE_START 32
#define FOG_FADE_END 286

// Set to 1 to disable indirect fog scattering (fog bounces), keeping only direct fog scattering
#define DISABLE_INDIRECT_FOG_SCATTERING 0

// Set to 1 to disable all path traced fog except water (underwater fog remains enabled)
#define DISABLE_PATH_TRACED_FOG_EXCEPT_WATER 0

// Disable all path-traced fog, including underwater scattering and local sunlight fog attenuation.
#ifndef DISABLE_PATH_TRACED_FOG
#define DISABLE_PATH_TRACED_FOG 1
#endif

// Apply the same full fog bypass only while ray reconstruction is active.
#ifndef RR_DISABLE_PATH_TRACED_FOG
#define RR_DISABLE_PATH_TRACED_FOG 1
#endif

// Cheap aerial perspective, independent of the path-traced participating medium.
#ifndef ENABLE_AERIAL_PERSPECTIVE
#define ENABLE_AERIAL_PERSPECTIVE 1
#endif

// Distance in blocks before haze begins.
#define AERIAL_PERSPECTIVE_START_DISTANCE 8.0f
// Extinction per block at full density.
#define AERIAL_PERSPECTIVE_DENSITY 0.0045f
// Prevent unbounded fog integration and keep a little distant contrast.
#define AERIAL_PERSPECTIVE_MAX_DISTANCE 512.0f
#define AERIAL_PERSPECTIVE_MAX_OPACITY 0.85f
// 0 ignores resource-pack height fog; 1 uses it exclusively.
#define AERIAL_PERSPECTIVE_HEIGHT_FOG_WEIGHT 0.5f
// Artistic brightness for the sky radiance used as haze inscatter.
#define AERIAL_PERSPECTIVE_SKY_INTENSITY 0.8f

// DLSS Ray Reconstruction Tuning

#define RR_MIRROR_ROUGHNESS        0.1f   // Surfaces smoother than this are tracked as mirror-like (0.0-1.0)
#define RR_MIRROR_MIN_SHARE         0.15f   // Minimum fraction of surface albedo that must be specular (0.0-1.0)
#define RR_MAX_MIRROR_VERTICES      4u     // Maximum depth of mirror-chain tracking (1-6 recommended)

//sky intensity multipliers
#define RAYLEIGH_MULT                  1.0 //brightness of the sky
#define SKY_MIE_SCATTERING_STRENGTH    0.15   // atmospheric Mie brightness multiplier
#define SKY_MIE_FORWARD_G              0.82  // higher values make the Mie lobe more forward-scattering

// 0 = existing heuristic, 1 = experimental LUT-free multiple scattering.
#ifndef SKY_MULTISCATTER_MODE
#define SKY_MULTISCATTER_MODE 1
#endif

#define MARS_ATMOSPHERE 0

// Artistic multiplier for moonlight scattered through the experimental atmosphere.
#define MOON_SKY_SCATTERING_BOOST 0.3

#define NIGHT_INTENSITY                0.02 //brightness of the night sky
#define NIGHT_INDIRECT_INTENSITY       0.35  //brightness of the night sky light without affecting actual intensity
#define ATMOSPHERE_TURBIDITY           1.2f
    

//sky zenith colors
#define DAY_SKY_COL                    float3(0.225, 0.512, 1.185)
#define NOON_SKY_COL                   float3(0.225, 0.512, 1.185)
#define SUNRISE_SKY_COL                float3(0.3292, 0.6353, 1.0)
#define SUNSET_SKY_COL                 float3(0.2322, 0.4529, 0.8265)
#define NIGHT_SKY_COL                  float3(0.065, 0.1245, 0.2724)

//sky horizon colors
#define DAY_HORIZON_COL                float3(0.4753, 0.8176, 1.0)
#define NOON_HORIZON_COL               float3(0.4753, 0.8176, 1.0)
#define SUNRISE_HORIZON_COL            float3(1.1827, 0.5302, 0.2541)
#define SUNSET_HORIZON_COL             float3(1.1784, 0.5451, 0.1359)
#define NIGHT_HORIZON_COL              float3(0.0559, 0.1169, 0.2114)

//sky ground colors
#define DAY_GROUND_COL                 float3(0.2147, 0.3451, 0.6353)
#define NOON_GROUND_COL                float3(0.2147, 0.3451, 0.6353)
#define SUNRISE_GROUND_COL             float3(0.2549, 0.3922, 0.6118)
#define SUNSET_GROUND_COL              float3(0.2118, 0.2706, 0.6118)
#define NIGHT_GROUND_COL               float3(0.0196, 0.0275, 0.1294)

//MIE Scattering Values
//Alpha value determines the lobe shape 
//Larger == more tightly packed
#define DAY_MIE_COL                    float4(0.8333, 0.5922, 0.3922, 0.735)         
#define NOON_MIE_COL                   float4(0.7569, 0.6588, 0.5255, 0.845)
#define SUNRISE_MIE_COL                float4(1.0, 0.7137, 0.4275, 0.763)
#define SUNSET_MIE_COL                 float4(0.811, 0.4437, 0.2775, 0.78)
#define NIGHT_MIE_COL                  float4(0.2824, 0.1196, 0.0745, 0.75)

//Sky blending points
#define ZENITH_BLEND                    0.47             
#define HORIZON_BLEND                   9.5  
#define GROUND_BLEND                    0.55


#define WAVE_FADE_START 64.0
#define WAVE_FADE_END   315.0

#define WAVE_SMOOTHING                                      (0.0513)
#define WAVE_INTENSITY                                      (0.0652)
#define WAVE_FREQUENCY                                      (1.24)
#define WAVE_OCTAVES                                        (21)
#define WAVE_SPEED                                          (3.0)
#define WAVE_RANDOMNESS                                     (0.15)
#define WAVE_OCTAVE_FREQUENCY                               (1.24)
#define WAVE_OCTAVE_SPEED                                   (1.13)
#define WAVE_OCTAVE_MIX_WEIGHT                              (0.326)
#define WAVE_PULL                                           (0.34235)

#define WAVE_STEEPNESS 0.01
#define WAVE_HEIGHT  0.075
#define WAVE_BASE_WAVELENGTH 5.8f
#define WAVE_COUNT 7

// Gerstner Micro Wave Details (Inter-octave ripples and high-frequency capillary texture)
#define ENABLE_MICRO_WAVES          1       // 1 = Enable micro wave details between octaves, 0 = base octaves only
#define WAVE_MICRO_WAVES_PER_OCTAVE 2       // Number of intermediate micro waves between each octave (1 or 2)
#define WAVE_MICRO_AMPLITUDE_MULT   0.30f   // Amplitude scale of micro waves relative to parent octave
#define WAVE_MICRO_FREQUENCY_MULT   1.65f   // Frequency multiplier for the in-between micro waves
#define WAVE_MICRO_STEEPNESS        0.015f   // Sharpness / steepness factor for micro wave crests
#define WAVE_MICRO_CHOP_ANGLE       65.15f   // Directional cross-angle offset (radians) creating 2D surface chop
#define WAVE_MICRO_SPEED_MULT       1.90f   // Capillary phase velocity multiplier

// Water Parallax (POM)
#define ENABLE_WATER_PARALLAX 1
#define WATER_PARALLAX_STEPS 6
#define WATER_PARALLAX_MAX_DIST 24.5f

// if disabled, only the primary ray will get normals
#define NORMALS_IN_REFLECTION 1
#define NORMAL_MAP_STRENGTH 1.0f       // Keep source detail; lighting is compensated with the geometry/shading-normal correction.
#define NORMAL_MAP_ROUGHNESS_SCALE 0.25f // Converts normal/height-map slope into microfacet roughness.

#define AGX_MIN_EV -17.645
#define AGX_MAX_EV 5.0

#define AUTO_EXPOSURE_MIN -16.0
#define AUTO_EXPOSURE_MAX 6.0

#define EXPOSURE_MIN -12.0
#define EXPOSURE_MAX 6.0
#define EXPOSURE_MAX_DAY 6.0
#define EXPOSURE_MAX_NIGHT 6.0

// Target scene-linear gray and additional exposure in stops, for both tonemappers.
#define TARGET_EXPOSURE_EV 0.18
#define EXPOSURE_COMPENSATION_EV 0.45

// Fraction of histogram tiles included, from darkest to brightest.
#define EXPOSURE_PERCENTILE 0.65

// Blend toward the full arithmetic mean to make bright areas affect exposure more.
// 0 restores percentile-only metering; 1 uses the full mean.
#define EXPOSURE_HIGHLIGHT_METERING 0.65

// Minimum scene luminance that auto-exposure will adapt down to.
// Raise to keep dark scenes darker; lower to allow more adaptation. Must be positive.
#define MIN_ADAPTATION_LUMINANCE 0.005

// Exposure adaptation time constants in seconds. Both must be positive.
#define EXPOSURE_ADAPT_BRIGHT_SECONDS 0.7
#define EXPOSURE_ADAPT_DARK_SECONDS 1.1

// Center-weighted metering bias: increases the importance of tiles near the screen center (player gaze).
#define CENTER_METERING_STRENGTH 4.0

// Minimum tile average luminance to be counted in the histogram. Pitch black tiles are clipped out.
#define BLACK_CLIP_LUMINANCE 0.0005

#define ENABLE_POM 1

#define MINIMUM_ALPHA_BLEND_OPACITY 0.05f
#define ALPHA_BLEND_OPACITY_CURVE 3.0f

// size of water droplets in micron diameters for mie phase 
#define WATER_DROPLET_SIZE  34

// Glossy and diffuse bounces see the mean of the star field and no moon disc (the moon still lights
// them through its direct light sample). Removes the glitter of metals and rough surfaces at night;
// mirror-like surfaces keep every star. 0 = stars and moon on every bounce, as before.
#define PREFILTER_SKY_ON_ROUGH_BOUNCES 0

// DLSS Ray Reconstruction through the RTXBoost mod (see RR-SUPPORT.md).
// Only active while RTXBoost has RR turned on, otherwise the pack renders as usual.
// 0 removes the RR code from the build entirely.
#define ENABLE_RAY_RECONSTRUCTION 1

// Replace subsurface random walks with a local BRDF only while RR is active.
#ifndef RR_APPROXIMATE_SSS
#define RR_APPROXIMATE_SSS 1
#endif

// Experimental RR comparison: keep the radiance and albedo guides in ACEScg.
// 0 retains the linear Rec.709 RR interface.
#ifndef RR_ACESCG_INPUT
#define RR_ACESCG_INPUT 1
#endif

// Experiment with blue-noise diffuse directions at every bounce while RR is active.
// 0 restores PCG sampling for comparison.
#ifndef RR_BLUE_NOISE_DIFFUSE
#define RR_BLUE_NOISE_DIFFUSE 1
#endif
// Blue-noise specular directions and selected fog samples in RR mode.
#ifndef RR_BLUE_NOISE_SPECULAR
#define RR_BLUE_NOISE_SPECULAR 1
#endif
#ifndef RR_BLUE_NOISE_FOG
#define RR_BLUE_NOISE_FOG 1
#endif

// Blue noise for the sun-disk and point-light shadow jitter (soft shadow penumbra) while RR is active.
#ifndef RR_BLUE_NOISE_SUN
#define RR_BLUE_NOISE_SUN 1
#endif

// Comparison test: with RR active, the left half of the screen uses the blue-noise options above and
// the right half uses PCG. 0 = blue noise across the whole screen.
#ifndef RR_BLUE_NOISE_SPLIT_TEST
#define RR_BLUE_NOISE_SPLIT_TEST 0
#endif

// Specular vs diffuse lobe probability. 0 = Fresnel at the sampled half vector (exact Fresnel for the
// chosen microfacet). 1 = view-dependent specular directional albedo (Karis fit), which is independent of
// the sampled microfacet and keeps the diffuse weight 1/(1-p) from swinging at grazing angles.
#ifndef SPECULAR_PROBABILITY_MODE
#define SPECULAR_PROBABILITY_MODE 0
#endif

// Secondary bounces: minimum roughness as a fraction of the previous lobe's roughness (diffuse = 1).
// Cuts glossy-to-glossy fireflies. 0 = off.
#ifndef ROUGHNESS_REGULARIZATION
#define ROUGHNESS_REGULARIZATION 0.0
#endif

// Water and glass: RR's albedo guide describes what is seen through the surface, using a
// probe that can trace through multiple interfaces. 0 = the surface's own colour, as before.
#ifndef RR_TRANSPARENT_GUIDES
#define RR_TRANSPARENT_GUIDES 1
#endif

// Use background surface depth and motion for primary fog-scattered rays in RR mode.
#define RR_FOG_BACKGROUND_MOTION 0

// Reduce primary air-fog direct-light noise in RR mode at the cost of an extra shadow ray.
#define RR_FOG_DIRECT_SAMPLING 0

// Polished metal, water and glass at grazing angles in RR mode: the guides describe the first rough
// reflected surface. Water also probes its transmitted background for the diffuse albedo guide.
// 0 = guides of the mirror surface itself.
#ifndef RR_PSR
#define RR_PSR 0
#endif

// With PSR off, trace a reflected water ray for RR's version 3 specular guides.
#ifndef RR_WATER_REFLECTION_GUIDE
#define RR_WATER_REFLECTION_GUIDE 0
#endif

// With PSR off, favor primary water and glass reflections in RR mode and compensate their path weights.
#ifndef RR_WATER_REFLECTION_SAMPLING
#define RR_WATER_REFLECTION_SAMPLING 1
#endif

// In RR mode, allocate at least this much of a primary opaque surface's split to diffuse sampling.
// Diffuse paths carry contact-shadow and corner detail through RR's diffuse guides. The normal
// metalness blend still raises the specular share to 1 for fully metallic surfaces.
#ifndef RR_PRIMARY_MIN_DIFFUSE_PROBABILITY
#define RR_PRIMARY_MIN_DIFFUSE_PROBABILITY 0.95f
#endif

// Glossy surfaces in RR mode: the specular hit distance follows mirror-like bounces up to the first
// rough surface instead of ending after the first bounce.
#define RR_SPEC_CHAIN_HITDIST 1

// RR's specular albedo guide includes the multiple-scattering energy brdf.hlsl adds to rough specular.
// 0 = single scattering only.
#define RR_SPEC_ALBEDO_MULTISCATTER 1

// RR mode: the guides also carry RTXBoost's custom diffuse hit distance (how far the diffuse bounce
// off the surface travelled), meant to help RR keep contact shadows and corners. This is not a
// documented NVIDIA DLSS-RR input. Costs one probe ray on pixels whose path did not bounce diffusely
// this frame (3-7 % FPS on an RTX 3050). Off by default: with the 2026-11 driver's RR model the
// picture did not change at all, not even with the distance forced to 0 or to "far" everywhere. Needs
// RTXBoost 1.5.0 or newer; older versions ignore it.
// 0 = specular hit distance only.
#ifndef RR_DIFFUSE_HITDIST
#define RR_DIFFUSE_HITDIST 0
#endif


#define END_PORTAL_WORLD_SPACE                              1 


#endif // SETTINGS_HLSL
