// Compares the kernels of metal/vf_fieldmatch_videotoolbox.metal against FFmpeg's CPU
// fieldmatch (vf_fieldmatch.c, compiled in below), number by number:
//   - compare_fields' six sums (Pc, Pm, Pml, Nc, Nm, Nml) for every match pair and field,
//   - calc_combed_score for every candidate weave,
//   - luma_abs_diff.
// The only change to vf_fieldmatch.c is one added line that copies the six sums out
// (see build.sh); the arithmetic is untouched.
//
// The kernels are those of ivtc-videotoolbox-speed.patch (AetherEngine #1243): match_sums adds
// its sums per TGX x TGY group, and comb_count builds and counts the comb mask of a TGX x CTH
// tile in threadgroup memory. Both depend on the group shape, so every dispatch here is the
// wrapper's, whole groups of the wrapper's size.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <stdlib.h>

#include "libavutil/internal.h"
static uint64_t g_acc[6];
#include "vf_fieldmatch_instrumented.c"

// ---- the GPU side: the same parameter structs and dispatch shapes as the wrapper ----
struct fmvt_diff_map_params { uint32_t width, height, channels, pbase, nbase, nk; };
struct fmvt_match_sums_params { uint32_t width, channels, fbase1, fbase2, nk, startx, stopx; int32_t y0a, y1a; };
struct fmvt_comb_params { uint32_t width, height, alt_parity; int32_t cthresh; uint32_t xhalf, yhalf, nhx, nhy; };
struct fmvt_luma_diff_params { uint32_t width, height, seg, nseg; };
#define SEG 64
// Must match TGX, TGY and CTH in vf_fieldmatch_videotoolbox.m and the .metal file.
#define TGX 32
#define TGY 8
#define CTH 32

static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static id<MTLComputePipelineState> pso[4];
enum { K_DIFF_MAP, K_MATCH_SUMS, K_COMB_COUNT, K_LUMA_DIFF };

static void run_groups(int k, void (^bind)(id<MTLComputeCommandEncoder>), NSUInteger gx, NSUInteger gy)
{
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
    [e setComputePipelineState:pso[k]];
    bind(e);
    [e dispatchThreadgroups:MTLSizeMake(gx, gy, 1) threadsPerThreadgroup:MTLSizeMake(TGX, TGY, 1)];
    [e endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    if (cb.status == MTLCommandBufferStatusError) {
        fprintf(stderr, "command buffer failed: %s\n", cb.error.description.UTF8String);
        exit(2);
    }
}

// The wrapper's dispatch(): enough whole TGX x TGY groups to cover w x h threads.
static void run(int k, void (^bind)(id<MTLComputeCommandEncoder>), NSUInteger w, NSUInteger h)
{
    run_groups(k, bind, (w + TGX - 1) / TGX, (h + TGY - 1) / TGY);
}

// One frame as the wrapper sees it: Y as R8Uint, UV interleaved as RG8Uint.
typedef struct { id<MTLTexture> t[2]; } GTex;

static GTex upload(const AVFrame *f)
{
    GTex g;
    int w = f->width, h = f->height, cw = (w + 1) / 2, ch = (h + 1) / 2;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Uint width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    g.t[0] = [dev newTextureWithDescriptor:d];
    [g.t[0] replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:f->data[0] bytesPerRow:f->linesize[0]];
    d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRG8Uint width:cw height:ch mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    g.t[1] = [dev newTextureWithDescriptor:d];
    uint8_t *uv = malloc(cw * ch * 2);
    for (int y = 0; y < ch; y++)
        for (int x = 0; x < cw; x++) {
            uv[(y * cw + x) * 2    ] = f->data[1][y * f->linesize[1] + x];
            uv[(y * cw + x) * 2 + 1] = f->data[2][y * f->linesize[2] + x];
        }
    [g.t[1] replaceRegion:MTLRegionMake2D(0, 0, cw, ch) mipmapLevel:0 withBytes:uv bytesPerRow:cw * 2];
    free(uv);
    return g;
}

static int frame_of(int match) { return (match == mP || match == mB) ? 0 : match == mC ? 1 : 2; }
static int weave_alt_parity(int match, int field) { return (match == mP || match == mN) ? field : 1 - field; }

// compare_fields' sums on the GPU, set up exactly as measure() in the wrapper.
static void gpu_compare(FieldMatchContext *fm, GTex g[3], int match1, int match2, int field, uint64_t acc[6])
{
    const int fbase1 = get_field_base(match1, field), fbase2 = get_field_base(match2, field);
    const int prvbranch = (match1 >= 3 && field == 1) || (match1 < 3 && field != 1);
    const int w = fm->src->width, h = fm->src->height;
    memset(acc, 0, 6 * sizeof(*acc));
    for (int p = 0; p < (fm->mchroma ? 2 : 1); p++) {
        const int pw = p ? (w + 1) / 2 : w, ph = p ? (h + 1) / 2 : h, chn = p ? 2 : 1;
        const int startx = p ? 4 : 8, stopx = pw - startx, nk = (ph - 3) / 2;
        const int ngx = stopx > startx ? (stopx - startx + TGX - 1) / TGX : 0, ngy = (nk + TGY - 1) / TGY;
        id<MTLBuffer> map = [dev newBufferWithLength:pw * ph * chn options:MTLResourceStorageModePrivate];
        id<MTLBuffer> part = [dev newBufferWithLength:MAX(ngx * ngy, 1) * 6 * 4 options:MTLResourceStorageModeShared];
        struct fmvt_diff_map_params dp = { pw, ph, chn, prvbranch ? fbase1 - 2 : fbase1, prvbranch ? fbase2 - 2 : fbase2, nk };
        id<MTLTexture> a = g[frame_of(match1)].t[p], b = g[frame_of(match2)].t[p], s = g[1].t[p];
        run(K_DIFF_MAP, ^(id<MTLComputeCommandEncoder> e) {
            [e setTexture:a atIndex:0]; [e setTexture:b atIndex:1];
            [e setBuffer:map offset:0 atIndex:0]; [e setBytes:&dp length:sizeof(dp) atIndex:1]; }, pw, ph);
        if (!ngx || !ngy)
            continue;
        struct fmvt_match_sums_params mp = { pw, chn, fbase1, fbase2, nk, startx, stopx,
                                             fm->y0 >> (p ? 1 : 0), fm->y1 >> (p ? 1 : 0) };
        run_groups(K_MATCH_SUMS, ^(id<MTLComputeCommandEncoder> e) {
            [e setTexture:s atIndex:0]; [e setTexture:a atIndex:1]; [e setTexture:b atIndex:2];
            [e setBuffer:map offset:0 atIndex:0]; [e setBuffer:part offset:0 atIndex:1];
            [e setBytes:&mp length:sizeof(mp) atIndex:2]; }, ngx, ngy);
        const uint32_t *v = part.contents;
        for (int i = 0; i < ngx * ngy; i++)
            for (int j = 0; j < 6; j++)
                acc[j] += v[i * 6 + j];
    }
}

// calc_combed_score of one candidate on the GPU, then the wrapper's block reconstruction.
static int gpu_comb(FieldMatchContext *fm, GTex g[3], int match, int field)
{
    const int w = fm->src->width, h = fm->src->height;
    const int xhalf = fm->blockx / 2, yhalf = fm->blocky / 2;
    const int nhx = (w + xhalf - 1) / xhalf, nhy = (h + yhalf - 1) / yhalf;
    const int xblocks = ((w + xhalf) / fm->blockx) + 1, yblocks = ((h + yhalf) / fm->blocky) + 1;
    const int xblocks4 = xblocks << 2, size = (xblocks * yblocks) << 2;
    id<MTLBuffer> half = [dev newBufferWithLength:nhx * nhy * 4 options:MTLResourceStorageModeShared];
    struct fmvt_comb_params cp = { w, h, match == mC ? 0 : weave_alt_parity(match, field), fm->cthresh, xhalf, yhalf, nhx, nhy };
    id<MTLTexture> s = g[1].t[0], alt = g[frame_of(match)].t[0];
    // comb_count adds into the half-block counts, so they start at zero, as in measure().
    memset(half.contents, 0, nhx * nhy * 4);
    // One group per TGX x CTH tile, as in measure().
    run_groups(K_COMB_COUNT, ^(id<MTLComputeCommandEncoder> e) {
        [e setTexture:s atIndex:0]; [e setTexture:alt atIndex:1];
        [e setBuffer:half offset:0 atIndex:0]; [e setBytes:&cp length:sizeof(cp) atIndex:1]; },
        (w + TGX - 1) / TGX, (h + CTH - 1) / CTH);
    int *c = calloc(size, sizeof(int)), max_v = 0;
    const uint32_t *hv = half.contents;
    for (int hy = 0; hy < nhy; hy++)
        for (int hx = 0; hx < nhx; hx++) {
            int v = hv[hy * nhx + hx], t1 = (hy >> 1) * xblocks4, t2 = ((hy + 1) >> 1) * xblocks4;
            int b1 = (hx >> 1) * 4, b2 = ((hx + 1) >> 1) * 4;
            c[t1 + b1] += v; c[t1 + b2 + 1] += v; c[t2 + b1 + 2] += v; c[t2 + b2 + 3] += v;
        }
    for (int i = 0; i < size; i++)
        if (c[i] > max_v)
            max_v = c[i];
    free(c);
    return max_v;
}

static int64_t gpu_luma_diff(GTex *a, GTex *b, int w, int h)
{
    const int nseg = (w + SEG - 1) / SEG;
    id<MTLBuffer> part = [dev newBufferWithLength:nseg * h * 4 options:MTLResourceStorageModeShared];
    struct fmvt_luma_diff_params lp = { w, h, SEG, nseg };
    id<MTLTexture> ta = a->t[0], tb = b->t[0];
    run(K_LUMA_DIFF, ^(id<MTLComputeCommandEncoder> e) {
        [e setTexture:ta atIndex:0]; [e setTexture:tb atIndex:1];
        [e setBuffer:part offset:0 atIndex:0]; [e setBytes:&lp length:sizeof(lp) atIndex:1]; }, nseg, h);
    int64_t sum = 0;
    const uint32_t *v = part.contents;
    for (int i = 0; i < nseg * h; i++)
        sum += v[i];
    return sum;
}

// ---- content ----
static uint32_t rng = 12345;
static uint32_t rnd(void) { rng = rng * 1664525u + 1013904223u; return rng >> 8; }

static AVFrame *new_frame(int w, int h)
{
    AVFrame *f = av_frame_alloc();
    f->width = w; f->height = h; f->format = AV_PIX_FMT_YUV420P;
    av_frame_get_buffer(f, 32);
    return f;
}

// Styles: 0 noise, 1 still gradient, 2 moving hard edges, 3 telecine-like (fields from two
// moving pictures), 4 flat with sparse spikes (the 3 / 19 / 23 / 42 thresholds), 5 low noise,
// 6 every row combed (alternate rows dark and light), 7 combed rows under heavy grain. 6 and 7
// comb most pixels, so most of comb_count's threads add into its counters at once.
static void fill(AVFrame *f, int style, int t)
{
    for (int p = 0; p < 3; p++) {
        int w = p ? (f->width + 1) / 2 : f->width, h = p ? (f->height + 1) / 2 : f->height;
        for (int y = 0; y < h; y++)
            for (int x = 0; x < w; x++) {
                int v;
                switch (style) {
                case 0: v = rnd() & 255; break;
                case 1: v = (x * 3 + y * 2 + p * 40) & 255; break;
                case 2: v = (((x + t * 7) / 9 + (y + t * 3) / 5) & 1) ? 220 : 30; break;
                case 3: { int tt = (y & 1) ? t : t + 1; v = (((x + tt * 11) / 13) & 1) ? 200 : 50; v += (rnd() & 15); break; }
                case 4: v = 128 + ((rnd() % 20 == 0) ? (int)(rnd() % 120) - 60 : 0); break;
                case 6: v = ((y + t) & 1) ? 235 : 20; break;
                case 7: v = (((y + t) & 1) ? 200 : 50) + (int)(rnd() % 41) - 20; break;
                default: v = 100 + (int)(rnd() % 9); break;
                }
                f->data[p][y * f->linesize[p] + x] = av_clip_uint8(v);
            }
    }
}

static void cpu_weave(FieldMatchContext *fm, AVFrame *dst, int match, int field)
{
    switch (match) {
    case mP: copy_fields(fm, dst, fm->src, 1-field, INPUT_MAIN); copy_fields(fm, dst, fm->prv,   field, INPUT_MAIN); break;
    case mN: copy_fields(fm, dst, fm->src, 1-field, INPUT_MAIN); copy_fields(fm, dst, fm->nxt,   field, INPUT_MAIN); break;
    case mB: copy_fields(fm, dst, fm->src,   field, INPUT_MAIN); copy_fields(fm, dst, fm->prv, 1-field, INPUT_MAIN); break;
    case mU: copy_fields(fm, dst, fm->src,   field, INPUT_MAIN); copy_fields(fm, dst, fm->nxt, 1-field, INPUT_MAIN); break;
    }
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        dev = MTLCreateSystemDefaultDevice();
        queue = [dev newCommandQueue];
        NSError *err = nil;
        NSString *src = [NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:&err];
        id<MTLLibrary> lib = [dev newLibraryWithSource:src options:nil error:&err];
        if (!lib) { fprintf(stderr, "metal: %s\n", err.description.UTF8String); return 1; }
        const char *names[4] = { "diff_map", "match_sums", "comb_count", "luma_diff" };
        for (int i = 0; i < 4; i++) {
            id<MTLFunction> fn = [lib newFunctionWithName:@(names[i])];
            if (fn)
                pso[i] = [dev newComputePipelineStateWithFunction:fn error:&err];
            if (!pso[i]) { fprintf(stderr, "no pipeline %s\n", names[i]); return 1; }
            // The wrapper's init checks: whole TGX x TGY groups, and threadgroup arrays of the
            // size TGX, TGY and CTH give (a little padding allowed), so a .metal file built with
            // other values is refused here as it is there, not compared with the wrong shape.
            if (pso[i].maxTotalThreadsPerThreadgroup < TGX * TGY) {
                fprintf(stderr, "pipeline %s allows fewer than %d threads per group\n", names[i], TGX * TGY);
                return 1;
            }
            const NSUInteger want = i == K_MATCH_SUMS  ? 6 * TGX * TGY * sizeof(uint32_t) :
                                    i == K_COMB_COUNT ? (CTH + 2) * TGX + TGX * TGY * sizeof(uint32_t) : 0;
            const NSUInteger have = pso[i].staticThreadgroupMemoryLength;
            if (have < want || have > want + 64) {
                fprintf(stderr, "pipeline %s holds %lu bytes of threadgroup memory, not %lu\n",
                        names[i], (unsigned long)have, (unsigned long)want);
                return 1;
            }
        }

        // 714x484 and 1442x1084 are not whole groups or tiles (AetherEngine #1243 review).
        static const int sizes[][2] = { {32,16}, {37,16}, {40,20}, {64,24}, {100,36}, {176,144}, {333,100},
                                        {714,484}, {720,480}, {720,576}, {1442,1084}, {1920,1080} };
        static const int cthr[] = { -1, 0, 4, 9, 20 };
        // From 64x64 up a half-block is larger than comb_count's tile, so its count is added
        // from several tiles. 4x4 fills all of a tile's counters.
        static const int blocks[][2] = { {16,16}, {4,4}, {8,32}, {32,8}, {64,64}, {128,64}, {512,512}, {4,512}, {512,4} };
        long cases = 0, values = 0, diffs = 0, skipped = 0;

        for (int si = 0; si < (int)(sizeof(sizes) / sizeof(sizes[0])); si++) {
            const int w = sizes[si][0], h = sizes[si][1];
            for (int style = 0; style < 8; style++) {
                FieldMatchContext fmc = { 0 }, *fm = &fmc;
                AVFrame *fr[3];
                for (int i = 0; i < 3; i++) { fr[i] = new_frame(w, h); fill(fr[i], style, i); }
                if (style == 1) { av_frame_copy(fr[0], fr[1]); av_frame_copy(fr[2], fr[1]); }   // nothing moves
                fm->prv = fr[0]; fm->src = fr[1]; fm->nxt = fr[2];
                fm->hsub[0] = fm->vsub[0] = 1; fm->bpc = 1;
                av_image_alloc(fm->map_data, fm->map_linesize, w, h, AV_PIX_FMT_YUV420P, 32);
                av_image_alloc(fm->cmask_data, fm->cmask_linesize, w, h, AV_PIX_FMT_YUV420P, 32);
                fm->tpitchy = FFALIGN(w, 16); fm->tpitchuv = FFALIGN(w >> 1, 16);
                fm->tbuffer = av_calloc((h/2 + 4) * fm->tpitchy, 1);
                GTex g[3] = { upload(fr[0]), upload(fr[1]), upload(fr[2]) };

                // compare_fields: every ordered pair of p, c and n, both fields, chroma on and
                // off, with and without an exclusion band. vf_fieldmatch.c only ever calls it
                // with these (c against p or n, and in the pcn modes p against n). A pair that
                // mixes p/c/n with b/u makes the CPU code read the row above the plane
                // (nxtp -= nxt_linesize with a field base of 1), so it has no fixed answer.
                for (int mc = 0; mc < 2; mc++)
                for (int band = 0; band < 2; band++)
                for (int field = 0; field < 2; field++)
                for (int m1 = 0; m1 < 3; m1++)
                for (int m2 = 0; m2 < 3; m2++) {
                    if (m1 == m2) continue;
                    uint64_t acc[6];
                    fm->mchroma = mc; fm->y0 = band ? h / 4 : 0; fm->y1 = band ? h / 2 : 0;
                    compare_fields(fm, m1, m2, field);
                    gpu_compare(fm, g, m1, m2, field, acc);
                    cases++;
                    for (int j = 0; j < 6; j++, values++)
                        if (acc[j] != g_acc[j]) {
                            if (diffs++ < 10)
                                printf("DIFF compare %dx%d style %d mchroma %d band %d field %d %d/%d sum %d: cpu %llu gpu %llu\n",
                                       w, h, style, mc, band, field, m1, m2, j, (unsigned long long)g_acc[j], (unsigned long long)acc[j]);
                        }
                }

                // calc_combed_score: every candidate weave, field, cthresh and block size.
                for (int bi = 0; bi < (int)(sizeof(blocks) / sizeof(blocks[0])); bi++) {
                    fm->blockx = blocks[bi][0]; fm->blocky = blocks[bi][1];
                    // config_input refuses a frame no taller than half a block (both filters do),
                    // and calc_combed_score reads past the mask on one, so there is no answer.
                    if (h <= fm->blocky / 2) { skipped += 50; continue; }
                    fm->c_array = av_malloc_array((((w + fm->blockx/2)/fm->blockx)+1) * (((h + fm->blocky/2)/fm->blocky)+1), 4 * sizeof(int));
                    for (int ci = 0; ci < 5; ci++)
                    for (int field = 0; field < 2; field++)
                    for (int m = 0; m < 5; m++) {
                        fm->cthresh = cthr[ci]; fm->chroma = 0;
                        AVFrame *wv = fm->src;
                        if (m != mC) { wv = new_frame(w, h); cpu_weave(fm, wv, m, field); }
                        int cpu = calc_combed_score(fm, wv), gpu = gpu_comb(fm, g, m, field);
                        if (m != mC) av_frame_free(&wv);
                        cases++; values++;
                        if (cpu != gpu && diffs++ < 10)
                            printf("DIFF comb %dx%d style %d block %dx%d cthresh %d field %d match %d: cpu %d gpu %d\n",
                                   w, h, style, fm->blockx, fm->blocky, fm->cthresh, field, m, cpu, gpu);
                    }
                    av_freep(&fm->c_array);
                }

                // luma_abs_diff
                for (int i = 0; i < 2; i++) {
                    int64_t cpu = luma_abs_diff(fr[i], fr[i + 1]), gpu = gpu_luma_diff(&g[i], &g[i + 1], w, h);
                    cases++; values++;
                    if (cpu != gpu && diffs++ < 10)
                        printf("DIFF luma %dx%d style %d: cpu %lld gpu %lld\n", w, h, style, (long long)cpu, (long long)gpu);
                }

                for (int i = 0; i < 3; i++) av_frame_free(&fr[i]);
                av_freep(&fm->map_data[0]); av_freep(&fm->cmask_data[0]); av_freep(&fm->tbuffer);
            }
            printf("%dx%d done\n", w, h);
            fflush(stdout);
        }
        printf("fieldmatch kernels: %ld cases, %ld values compared, %ld differences "
               "(%ld comb cases skipped: frame no taller than half a block)\n", cases, values, diffs, skipped);
        return diffs != 0;
    }
}
