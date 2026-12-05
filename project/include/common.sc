#include "../../RTXStub/shaders/Include/Settings.hlsl"

float luminance(vec3 clr){return dot(clr,vec3(.2126,.7152,.0722));}

vec3 linearToSRGB(vec3 c){
    // Full linear to sRGB function
    //return max(mix(12.92*c,1.055*pow(c,1./2.4)-.055,greaterThan(c,.0031308)),0);
    
    // Approximation
    return max(pow(c, 1.0 / 2.2), 0);
}

vec3 LinearTosRGB(in vec3 color)
{
    vec3 x = color * 12.92f;
    vec3 y = 1.055f * pow(clamp(color,0.0,1.0), vec3(1.0f / 2.4f,1.0f / 2.4f,1.0f / 2.4f)) - 0.055f;

    vec3 clr = color;
    clr.r = color.r < 0.0031308f ? x.r : y.r;
    clr.g = color.g < 0.0031308f ? x.g : y.g;
    clr.b = color.b < 0.0031308f ? x.b : y.b;

    return clr;
}

float LinearToSrgbBranchingChannel(float lin) {
    if (lin < 0.00313067)
        return lin * 12.92;
    return pow(lin, (1.0 / 2.4)) * 1.055 - 0.055;
}
vec3 LinearToSrgb(vec3 lin) {
    return vec3(LinearToSrgbBranchingChannel(lin.r),
                  LinearToSrgbBranchingChannel(lin.g),
                  LinearToSrgbBranchingChannel(lin.b));
}

// Linear sRGB (Rec.709 primaries, D65) -> ACES2065-1 (AP0 primaries, ~D60)
static const mat3 sRGB_to_AP0 = mat3(
    0.4397010, 0.3829780, 0.1773350,
    0.0897923, 0.8134230, 0.0967616,
    0.0175440, 0.1115440, 0.8707040
);

// ACES2065-1 (AP0 primaries, ~D60) -> Linear sRGB (Rec.709 primaries, D65)
static const mat3 AP0_to_sRGB = mat3(
     2.52169, -1.13413, -0.38756,
    -0.27648,  1.37272, -0.09624,
    -0.01538, -0.15298,  1.16835
);

// ACES2065-1 (AP0) -> ACEScg (AP1) [Same white point, no chromatic adaptation needed]
static const mat3 AP0_to_AP1 = mat3(
     1.4514393161, -0.2365107469, -0.2149285693,
    -0.0765537734,  1.1762296998, -0.0996759264,
     0.0083161484, -0.0060324498,  0.9977163014
);

// ACEScg (AP1) -> ACES2065-1 (AP0)
static const mat3 AP1_to_AP0 = mat3(
     0.6954522414, 0.1406786965, 0.1638690622,
     0.0447945634, 0.8596711185, 0.0955343182,
    -0.0055258826, 0.0040252103, 1.0015006723
);

// Helper functions (expects linear input/output)
vec3 LinearSRGBToACES(vec3 color)
{
    return mul(sRGB_to_AP0, color);
}

vec3 ACESToLinearSRGB(vec3 color)
{
    return mul(AP0_to_sRGB, color);
}

vec3 ACESToACEScg(vec3 color)
{
    return mul(AP0_to_AP1, color);
}

vec3 ACEScgToACES(vec3 color)
{
    return mul(AP1_to_AP0, color);
}


static const mat3 matrix_rec709_to_xyz=transpose(mat3(.412390917540,.357584357262,.180480793118,.212639078498,.715168714523,.072192311287,.019330825657,.119194783270,.950532138348));
static const mat3 matrix_xyz_to_p3d65=transpose(mat3(2.49349691194,-.931383617919,-.402710784451,-.829488969562,1.76266406032,.023624685842,.035845830244,-.076172389268,.956884524008));
static const mat3 matrix_xyz_to_rec2020=transpose(mat3(1.71665118797,-.355670783776,-.253366281374,-.666684351832,1.61648123664,.015768545814,.017639857445,-.042770613258,.942103121235));

vec3 linearToRec2020(vec3 color)
{
    return mul(mul(color,matrix_rec709_to_xyz),matrix_xyz_to_rec2020);
}

vec3 linearToRec2020OETF(vec3 color)
{
    vec3 linearColor= max(color,vec3(0.,0.,0.));
    return mix(4.5*linearColor,1.0992968268*pow(linearColor,vec3(0.45,0.45,0.45))-.0992968268,greaterThan(linearColor,vec3(0.0180539685,0.0180539685,0.0180539685)));
}

// Bloom implementation is based on: https://learnopengl.com/Guest-Articles/2022/Phys.-Based-Bloom
vec3 ACEScgToLinearSRGB(vec3 color)
{
    return vec3(
        dot(color, vec3(1.70505097, -0.62179200, -0.08325897)),
        dot(color, vec3(-0.13025637, 1.14080469, -0.01054832)),
        dot(color, vec3(-0.02400337, -0.12896901, 1.15297238)));
}

float KarisAverage(vec3 col){
    // Formula is 1 / (1 + luma)
    // luma = luminance(gamma_correct(hdr))
    
     col = max(ACEScgToLinearSRGB(col), vec3(0.0, 0.0, 0.0));
     float luma = 0.0;
     #if COLOR_SPACE == 2
         luma = luminance(linearToRec2020OETF(col))*.25;
         #else
         luma = luminance(linearToSRGB(col))*.25;;
         #endif
   
    return 1./(1.+luma);
}
vec3 upscaleBloomFiltered(vec2 texCoord,mediump sampler2D _sampler,vec2 windowRes){
    // The filter kernel is applied with a radius, specified in pixels
    // of the final game window output.
    const float filterSize=12.;
    vec2 filterOffset=filterSize/windowRes;
    
    float x=filterOffset.x;
    float y=filterOffset.y;
    
    // Take 9 samples around current texel:
    // a - b - c
    // d - e - f
    // g - h - i
    // === ('e' is the current texel) ===
    vec3 a=texture2D(_sampler,vec2(texCoord.x-x,texCoord.y+y)).rgb;
    vec3 b=texture2D(_sampler,vec2(texCoord.x,texCoord.y+y)).rgb;
    vec3 c=texture2D(_sampler,vec2(texCoord.x+x,texCoord.y+y)).rgb;
    
    vec3 d=texture2D(_sampler,vec2(texCoord.x-x,texCoord.y)).rgb;
    vec3 e=texture2D(_sampler,vec2(texCoord.x,texCoord.y)).rgb;
    vec3 f=texture2D(_sampler,vec2(texCoord.x+x,texCoord.y)).rgb;
    
    vec3 g=texture2D(_sampler,vec2(texCoord.x-x,texCoord.y-y)).rgb;
    vec3 h=texture2D(_sampler,vec2(texCoord.x,texCoord.y-y)).rgb;
    vec3 i=texture2D(_sampler,vec2(texCoord.x+x,texCoord.y-y)).rgb;
    
    // Apply weighted distribution, by using a 3x3 tent filter:
    //  1   | 1 2 1 |
    // -- * | 2 4 2 |
    // 16   | 1 2 1 |
    vec3 upsample=e*4.;
    upsample+=(b+d+f+h)*2.;
    upsample+=(a+c+g+i);
    upsample*=1./16.;
    return upsample;
}

// https://github.com/TheRealMJP/BakingLab/blob/master/BakingLab/ACES.hlsl
vec3 RRTAndODTFit(vec3 v){
    vec3 a=v*(v+.0245786)-.000090537;
    vec3 b=v*(.983729*v+.4329510)+.238081;
    return a/b;
}
vec3 ACESFittedTonemap(vec3 rgb){
    const mat3 ACESInputMat=mtxFromCols(
        vec3(.59719,.35458,.04823),
        vec3(.07600,.90834,.01566),
        vec3(.02840,.13383,.83777)
    );
    const mat3 ACESOutputMat=mtxFromCols(
        vec3(1.60475,-.53108,-.07367),
        vec3(-.10208,1.10813,-.00605),
        vec3(-.00327,-.07276,1.07602)
    );
    rgb=mul(rgb,ACESInputMat);
    rgb=RRTAndODTFit(rgb);
    rgb=mul(rgb,ACESOutputMat);
    rgb=clamp(rgb,0.,1.);
    return rgb;
}


    

vec3 LinearToPQ(vec3 L_in)
{
    const float PQ_MAX_LUMINANCE=10000.;
    const vec3 L=clamp((L_in*HDR_PEAK_LUMINANCE)/PQ_MAX_LUMINANCE,0.,1.);
    
    // PQ constants
    const float m1=2610./16384.;// ≈0.1593
    const float m2=2523./32.;// ≈78.8438
    const float c1=3424./4096.;// ≈0.83594
    const float c2=(2413.*32)/4096;// ≈18.8516
    const float c3=(2392.*32)/4096;// ≈18.6875
    
    vec3 Lm1=pow(L,vec3(m1,m1,m1));
    vec3 num=c1+c2*Lm1;
    vec3 den=1.f+c3*Lm1;
    return pow(num/den,vec3(m2,m2,m2));
}

// 0: Default, 1: Golden, 2: Punchy
#define AGX_LOOK 2

// Mean error^2: 1.85907662e-06
vec3 agxDefaultContrastApprox(vec3 x) {
  vec3 x2 = x * x;
  vec3 x4 = x2 * x2;
  vec3 x6 = x4 * x2;
  
  return - 17.86     * x6 * x
         + 78.01     * x6
         - 126.7     * x4 * x
         + 92.06     * x4
         - 28.72     * x2 * x
         + 4.361     * x2
         - 0.1718    * x
         + 0.002857;
}


vec3 agx(vec3 val){
    const mat3 agxMat=mat3(
        .842479062253094,.0784335999999992,.0792237451477643,
        .0423282422610123,.878468636469772,.0791661274605434,
        .0423756549057051,.0784336,.879142973793104
    );
    
    const float minEV= AGX_MIN_EV;
    const float maxEV= AGX_MAX_EV;
    
    // Match the original HLSL transform order exactly.
    val=mul(agxMat,val);
    
    val=clamp(log2(max(val,vec3(1e-10,1e-10,1e-10))),minEV,maxEV);
    val=(val-minEV)/(maxEV-minEV);
    
    return agxDefaultContrastApprox(val);
}

vec3 agxEotf(vec3 val){
   
    const mat3 agxMatInv=mat3(
        1.19687900512017,-.0980208811401368,-.0990297440797205,
        -.0528968517574562,1.15190312990417,-.0989611768448433,
        -.0529716355144438,-.0980434501171241,1.15107367264116
    );
    
    val=mul(agxMatInv,val);
    
     val = max(0..xxx, val);

    // Remove this conversion if NOT writing to an sRGB framebuffer.
    #if ENABLE_HDR
    val=pow(val,vec3(2.2,2.2,2.2));
    val=mul(mul(val,matrix_rec709_to_xyz),matrix_xyz_to_p3d65);
    #else
    val=pow(val,vec3(2.2,2.2,2.2));
    #endif
    //val = mul(mul(val, matrix_rec709_to_xyz), matrix_xyz_to_rec2020);
    
    return val;
}

vec3 reinhard(vec3 v)
{
    return v / (1.0f + v);
}

vec3 agxLook(vec3 val){
    vec3 offset=vec3(0.,0.,0.);
    vec3 slope=vec3(1.0.xxx);
    vec3 power=vec3(1.,1.,1.);
    float sat=1.32;
    
    #if AGX_LOOK==1
    // Golden
    slope=vec3(1.,.95,.9);
    power=vec3(.8,.8,.8);
    sat=.8;
    #elif AGX_LOOK==2
    // Punchy
    power=vec3(1.42,1.42,1.42);
    #endif
    
    val=pow(max(val*slope+offset,vec3(0.,0.,0.)),power);
    
    const vec3 lumaWeights=vec3(.2126,.7152,.0722);
    float luma=dot(val,lumaWeights);
    
    return vec3(luma.xxx)+sat*(val-vec3(luma.xxx));
}

vec3 tonemapAgX(vec3 color){
    color=agx(color);
    color=agxLook(color);
    return agxEotf(color);
}

vec3 reinhard_jodie(vec3 v){
    float l=luminance(v);
    vec3 tv=v/(1.f+v);
    return(mix(v/(1.f+l),tv,tv));
}



vec3 chromaticAberration(vec2 uv,sampler2D bufferSampler)
{
    vec2 center=vec2(.5,.5);
    vec2 offset=(uv-center)*CHROMATIC_ABERRATION_INTENSITY;
    
    // Find how much room we have before hitting the screen edge
    vec2 maxOffset=min(uv,vec2(1.,1.)-uv);
    
    // Prevent the offset from extending beyond the screen
    float scale=min(
        1.,
        min(
            abs(maxOffset.x/max(abs(offset.x),1e-6)),
            abs(maxOffset.y/max(abs(offset.y),1e-6))
        )
    );
    
    offset*=scale;
    
    float r=texture2D(bufferSampler,uv+offset).r;
    float g=texture2D(bufferSampler,uv).g;
    float b=texture2D(bufferSampler,uv-offset).b;
    
    return vec3(r,g,b);
}

float random(float x)
{
    return fract(sin(x)*43758.5453);
}
// original vhs filter https://gamedev.center/how-to-make-a-retro-vhs-effect-shader-in-unity/
// some changes were made 
vec3 vhsFilter(vec2 uv,sampler2D bufferSampler,float time,vec2 resolution)
{
    // Constants
    const float scanlineCount=256.;
    const float scanlineIntensity= 1.2;
    const float scanlineSpeed=2.;
    const float jitterSpeed=12.;
    const float segmentCount=32.;
    const float colorBleed=.86;
    const float noiseIntensty=.05;
    const float distortion=.3;
    const float wobbleFrequency=20.;
    const float wobbleSpeed=.2;
    const float chromaticIntensity=.6;
    
    const float PI=3.14159265;
    
    vec2 distortedUV=uv;
    vec3 color=texture2D(bufferSampler,distortedUV).rgb;
    
    // Add VHS scanlines
    float lineIndex=floor(uv.y*scanlineCount);
    float lineJitter=random(lineIndex+floor(time*jitterSpeed));
    lineJitter=(lineJitter-.5)*.15;
    float scanline=sin((uv.y*scanlineCount+time*scanlineSpeed+lineJitter)*2.*PI);
    float scanlineMask=mix(1.,1.-scanlineIntensity,scanline*.5+.5);
    //Break up scanlines
    float segmentIndex=floor(uv.x*segmentCount);
    float segmentNoise=random(lineIndex*17.+segmentIndex*31.+floor(time*8.)*43.);
    float breakup=step(.85,segmentNoise);
    
    scanlineMask=mix(scanlineMask,1.,breakup*.7);
    color*=scanlineMask;
    
    // Apply a simple color grade
    float gray=dot(color,vec3(.3,.59,.11));
    color=mix(color,vec3(gray.xxx),.15);
    color=mix(color,vec3(.9,.95,1.1),.08);
    
    // Color bleeding
  
    float brightness=dot(color,vec3(.3,.59,.11));
    float blendAmount=colorBleed*smoothstep(.05,.2,brightness);
    vec2 offset=vec2(colorBleed/resolution.x,0.);
    float r=texture2D(bufferSampler,distortedUV+offset).r;
    float g=color.g;
    float b=texture2D(bufferSampler,distortedUV-offset).b;
    vec3 aberrated=vec3(r,g,b);
    color=mix(color,aberrated,blendAmount);
    
    // Separate Chromatic Pass
    vec2 center = vec2(0.5,0.5);
    vec2 dist = uv - center;
    vec2 chromaticOffset =dist * CHROMATIC_ABERRATION_INTENSITY;
    float caR = texture2D(bufferSampler,distortedUV + chromaticOffset).r;
    float caG = texture2D(bufferSampler,distortedUV).g;
    float caB = texture2D(bufferSampler,distortedUV - chromaticOffset).b;
    vec3 chromaticAberrated = vec3(caR,caG,caB);
    color = mix(color,chromaticAberrated,chromaticIntensity);

    // Add noise
       float noise=fract(sin(dot(uv* time,vec2(12.9898,78.233)))*43758.5453);
    
    noise = noise*2.-1.;
    
    color+= noise *  noiseIntensty;
    
    return color;
    
    /*
    vec2 distortedUv=uv;
    // --------------------------------------------------
    // Horizontal tape wobble
    // --------------------------------------------------
    
    vec2 distortedUv = uv;
    
    float line = floor(uv.y * resolution.y);
    
    // Slow tape wobble
    float wobble =
    sin(uv.y * 15.0 + time * 1.5) *
    0.0015;
    
    // Faster per-line distortion
    float lineDistortion =
    sin(line * 0.15 + time * 8.0) *
    0.001;
    
    distortedUv.x += wobble + lineDistortion;
    // --------------------------------------------------
    // RGB separation
    // --------------------------------------------------
    
    float chromaOffset=.003;
    
    float r=texture2D(
        bufferSampler,
        distortedUv+vec2(chromaOffset,0.)
    ).r;
    
    float g=texture2D(
        bufferSampler,
        distortedUv
    ).g;
    
    float b=texture2D(
        bufferSampler,
        distortedUv-vec2(chromaOffset,0.)
    ).b;
    
    vec3 color=vec3(r,g,b);
    
    // --------------------------------------------------
    // Scanlines
    // --------------------------------------------------
    
    float scanline=sin(uv.y*resolution.y*1.5)*.08;
    
    color-=scanline;
    
    // --------------------------------------------------
    // Noise
    // --------------------------------------------------
    
    float noise=fract(sin(dot(uv* time,vec2(12.9898,78.233)))*43758.5453);
    
    noise = noise*2.-1.;
    
    color+= noise * .03;
    
    // --------------------------------------------------
    // Slight desaturation
    // --------------------------------------------------
    
    float luminance=dot(color,vec3(.299,.587,.114));
    
    color=mix(vec3(luminance.xxx),color,.85);
    
    return color;
    */

    
}

// AP1 to Linear Rec.709 (includes Bradford D60 -> D65 chromatic adaptation)
static const mat3 AP1_to_Rec709_D65 = mat3(
     1.7050509927, -0.6217921207, -0.0832588720,
    -0.1302564175,  1.1408047366, -0.0105483191,
    -0.0240033568, -0.1289689761,  1.1529723329
);

static const mat3 RRT_SAT_MAT = mat3(
    0.9708891487, 0.0269632706, 0.0021475807,
    0.0108891487, 0.9869632706, 0.0021475807,
    0.0108891487, 0.0269632706, 0.9621475807
);

static const mat3 ODT_SAT_MAT = mat3(
    0.9490560000, 0.0471857000, 0.0037582700,
    0.0190560000, 0.9771857000, 0.0037582700,
    0.0190560000, 0.0471857000, 0.9337582700
);

static const vec3 AP1_RGB2Y = vec3(0.2722287168, 0.6740817658, 0.0536895174);

float log10_approx(float x)
{
    return log(x) * 0.4342944819032518;
}



// Input/Output: Linear ACEScg (AP1)
vec3 ACES13_GamutCompress(vec3 linAP1)
{
    float ach = max(linAP1.r, max(linAP1.g, linAP1.b));
    if (ach <= 0.0) return linAP1;

    vec3 dist = (ach - linAP1) / abs(ach);

    const vec3 lim = vec3(1.147, 1.264, 1.312);
    const vec3 thr = vec3(0.815, 0.803, 0.880);
    const float pwr = 1.2;

    vec3 scl = (lim - thr) / pow(pow((1.0 - thr) / (lim - thr), vec3(-pwr, -pwr, -pwr)) - 1.0, vec3(1.0 / pwr, 1.0 / pwr, 1.0 / pwr));

    vec3 nd = dist;
    for (int i = 0; i < 3; ++i)
    {
        if (dist[i] > thr[i])
        {
            nd[i] = thr[i] + scl[i] * ((dist[i] - thr[i]) / scl[i]) /
                    pow(1.0 + pow((dist[i] - thr[i]) / scl[i], pwr), 1.0 / pwr);
        }
    }

    return ach - nd * abs(ach);
}


float rgb_2_saturation(vec3 rgb)
{
    float minVal = min(rgb.r, min(rgb.g, rgb.b));
    float maxVal = max(rgb.r, max(rgb.g, rgb.b));
    return (max(maxVal, 1e-10) - max(minVal, 1e-10)) / max(maxVal, 1e-2);
}

float rgb_2_yc(vec3 rgb)
{
    const float ycRadiusWeight = 1.75;
    float r = rgb.r, g = rgb.g, b = rgb.b;
    float chroma = sqrt(max(b * (b - g) + g * (g - r) + r * (r - b), 0.0));
    return (b + g + r + ycRadiusWeight * chroma) / 3.0;
}

float sigmoid_shaper(float x)
{
    float t = max(1.0 - abs(x / 2.0), 0.0);
    float y = 1.0 + sign(x) * (1.0 - t * t);
    return y / 2.0;
}

float glow_fwd(float ycIn, float glowGainIn, float glowMid)
{
    if (ycIn <= (2.0 / 3.0) * glowMid)
        return glowGainIn;
    else if (ycIn >= 2.0 * glowMid)
        return 0.0;
    else
        return glowGainIn * (glowMid / ycIn - 0.5);
}

float rgb_2_hue(vec3 rgb)
{
    if (rgb.r == rgb.g && rgb.g == rgb.b) return 0.0;
    float hue = (180.0 / 3.14159265) * atan2(sqrt(3.0) * (rgb.g - rgb.b), 2.0 * rgb.r - rgb.g - rgb.b);
    return (hue < 0.0) ? hue + 360.0 : hue;
}

float center_hue(float hue, float centerH)
{
    float hueCentered = hue - centerH;
    if (hueCentered < -180.0) hueCentered += 360.0;
    else if (hueCentered > 180.0) hueCentered -= 360.0;
    return hueCentered;
}

float segmented_spline_c5_fwd(float x)
{
    const mat3 M = mat3(
         0.5, -1.0,  0.5,
        -1.0,  1.0,  0.5,
         0.5,  0.0,  0.0
    );
    const float coefsLow[6]  = {-4.0000000000, -4.0000000000, -3.1573765773, -0.4852499958, 1.8477324706, 1.8477324706};
    const float coefsHigh[6] = {-0.7185482425,  2.0810307172,  3.6681241237,  4.0000000000, 4.0000000000, 4.0000000000};
    
    const vec2 minPoint = vec2(0.18 * exp2(-15.0), 0.0001);
    const vec2 midPoint = vec2(0.18, 4.8);
    const vec2 maxPoint = vec2(0.18 * exp2(18.0), 10000.0);

    float logx = log10_approx(max(x, 1e-10));
    float logy;

    if (logx <= log10_approx(minPoint.x))
    {
        logy = log10_approx(minPoint.y);
    }
    else if ((logx > log10_approx(minPoint.x)) && (logx < log10_approx(midPoint.x)))
    {
        float knot_coord = 3.0 * (logx - log10_approx(minPoint.x)) / (log10_approx(midPoint.x) - log10_approx(minPoint.x));
        int j = int(knot_coord);
        float t = knot_coord - float(j);
        vec3 cf = vec3(coefsLow[j], coefsLow[j + 1], coefsLow[j + 2]);
        vec3 monomials = vec3(t * t, t, 1.0);
        logy = dot(monomials, mul(cf, M));
    }
    else if ((logx >= log10_approx(midPoint.x)) && (logx < log10_approx(maxPoint.x)))
    {
        float knot_coord = 3.0 * (logx - log10_approx(midPoint.x)) / (log10_approx(maxPoint.x) - log10_approx(midPoint.x));
        int j = int(knot_coord);
        float t = knot_coord - float(j);
        vec3 cf = vec3(coefsHigh[j], coefsHigh[j + 1], coefsHigh[j + 2]);
        vec3 monomials = vec3(t * t, t, 1.0);
        logy = dot(monomials, mul(cf, M));
    }
    else
    {
        logy = log10_approx(maxPoint.y);
    }
    return pow(10.0, logy);
}

float segmented_spline_c9_fwd(float x)
{
    const mat3 M = mat3(
         0.5, -1.0,  0.5,
        -1.0,  1.0,  0.5,
         0.5,  0.0,  0.0
    );
    const float coefsLow[10]  = {-1.6989700043, -1.6989700043, -1.4779000000, -1.2291000000, -0.8648000000, -0.4480000000, 0.0051800000, 0.4511080334, 0.9113744414, 0.9113744414};
    const float coefsHigh[10] = { 0.5154386965,  0.8470437783,  1.1358000000,  1.3802000000,  1.5197000000,  1.5985000000, 1.6467000000, 1.6746091357, 1.6878733390, 1.6878733390};

    vec2 minPoint = vec2(segmented_spline_c5_fwd(0.18 * exp2(-6.5)), 0.02);
    vec2 midPoint = vec2(segmented_spline_c5_fwd(0.18), 4.8);
    vec2 maxPoint = vec2(segmented_spline_c5_fwd(0.18 * exp2(6.5)), 48.0);

    float logx = log10_approx(max(x, 1e-10));
    float logy;

    if (logx <= log10_approx(minPoint.x))
    {
        logy = log10_approx(minPoint.y);
    }
    else if ((logx > log10_approx(minPoint.x)) && (logx < log10_approx(midPoint.x)))
    {
        float knot_coord = 7.0 * (logx - log10_approx(minPoint.x)) / (log10_approx(midPoint.x) - log10_approx(minPoint.x));
        int j = int(knot_coord);
        float t = knot_coord - float(j);
        vec3 cf = vec3(coefsLow[j], coefsLow[j + 1], coefsLow[j + 2]);
        vec3 monomials = vec3(t * t, t, 1.0);
        logy = dot(monomials, mul(cf, M));
    }
    else if ((logx >= log10_approx(midPoint.x)) && (logx < log10_approx(maxPoint.x)))
    {
        float knot_coord = 7.0 * (logx - log10_approx(midPoint.x)) / (log10_approx(maxPoint.x) - log10_approx(midPoint.x));
        int j = int(knot_coord);
        float t = knot_coord - float(j);
        vec3 cf = vec3(coefsHigh[j], coefsHigh[j + 1], coefsHigh[j + 2]);
        vec3 monomials = vec3(t * t, t, 1.0);
        logy = dot(monomials, mul(cf, M));
    }
    else
    {
        logy = logx * 0.04 + (log10_approx(maxPoint.y) - 0.04 * log10_approx(maxPoint.x));
    }
    return pow(10.0, logy);
}


vec3 ACESApplyContrast(vec3 acesCG)
{
    vec3 magnitude = abs(acesCG);
    float peak = max(max(magnitude.r, magnitude.g), max(magnitude.b, 1e-6));
    return acesCG * pow(peak / 0.18, ACES_CONTRAST - 1.0);
}

vec3 ACESDisplayGamutCompress(vec3 rgb)
{
    float gray = clamp(dot(rgb, vec3(0.2126, 0.7152, 0.0722)), 0.0, 1.0);
    if (gray <= 0.0 || gray >= 1.0) return vec3(gray, gray, gray);

    vec3 chroma = rgb - vec3(gray, gray, gray);
    float distance = 0.0;
    for (int i = 0; i < 3; ++i)
    {
        float channelDistance = chroma[i] < 0.0
            ? -chroma[i] / gray
            : chroma[i] / (1.0 - gray);
        distance = max(distance, channelDistance);
    }

    const float knee = 0.9;
    float scale = 1.0;
    if (distance > knee)
    {
        float compressed = knee + (1.0 - knee) * (1.0 - exp(-(distance - knee) / (1.0 - knee)));
        scale = compressed / distance;
    }

    return clamp(vec3(gray, gray, gray) + scale * chroma, vec3(0.0, 0.0, 0.0), vec3(1.0, 1.0, 1.0));
}

vec3 ACEScgToDisplaySRGB(vec3 acesCG)
{
    // Step 1: Apply ACES 1.3 Gamut Compression in AP1
    acesCG = ACES13_GamutCompress(acesCG);

    // Step 2: Convert AP1 -> AP0 for the Reference Rendering Transform (RRT)
    vec3 aces = mul(AP1_to_AP0, acesCG);

    // Step 3: RRT Glow Module
    float saturation = rgb_2_saturation(aces);
    float ycIn = rgb_2_yc(aces);
    float s = sigmoid_shaper((saturation - 0.4) / 0.2);
    float addedGlow = 1.0 + glow_fwd(ycIn, 0.05 * s, 0.1);
    aces *= addedGlow;

    // Step 4: RRT Red Modifier
    float hue = rgb_2_hue(aces);
    float centeredHue = center_hue(hue, 0.0);
    float hueWeight = smoothstep(0.0, 1.0, 1.0 - abs(centeredHue / 135.0));
    hueWeight *= hueWeight;
    aces.r += hueWeight * saturation * (0.03 - aces.r) * (1.0 - 0.85);

    // Step 5: Convert AP0 -> AP1 & apply RRT Desaturation
    vec3 rgbPre = max(vec3(0.0, 0.0, 0.0), mul(AP0_to_AP1, aces));
    rgbPre = mul(RRT_SAT_MAT, rgbPre);

    // Step 6: RRT Tone Scale (C5 Spline -> OCES)
    vec3 rgbPost;
    rgbPost.r = segmented_spline_c5_fwd(rgbPre.r);
    rgbPost.g = segmented_spline_c5_fwd(rgbPre.g);
    rgbPost.b = segmented_spline_c5_fwd(rgbPre.b);

    // Step 7: ODT Tone Scale (C9 Spline -> 48-nit Cinema)
    vec3 linearCV;
    linearCV.r = segmented_spline_c9_fwd(rgbPost.r);
    linearCV.g = segmented_spline_c9_fwd(rgbPost.g);
    linearCV.b = segmented_spline_c9_fwd(rgbPost.b);

    // Normalize 48-nit luminance to
    const float CINEMA_WHITE = 48.0;
    const float CINEMA_BLACK = 0.02;
    linearCV = (linearCV - CINEMA_BLACK) / (CINEMA_WHITE - CINEMA_BLACK);

    // Step 8: Dim Surround Compensation (Dark Cinema -> Dim Living Room/Monitor)
    float Y = dot(linearCV, AP1_RGB2Y);
    if (Y > 0.0)
    {
        float Y_dim = Y * pow(Y / 0.18, 0.9811 - 1.0);
        linearCV *= (Y_dim / Y);
    }

    // Step 9: ODT Desaturation & Convert AP1 -> Linear sRGB (D65)
    linearCV = mul(ODT_SAT_MAT, linearCV);
    vec3 displayRGB = mul(AP1_to_Rec709_D65, linearCV);
    #if ACES_DISPLAY_GAMUT_COMPRESSION
    return ACESDisplayGamutCompress(displayRGB);
    #else
    return clamp(displayRGB, vec3(0.0, 0.0, 0.0), vec3(1.0, 1.0, 1.0));
    #endif
}

