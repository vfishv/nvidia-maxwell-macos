#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <stdio.h>
#include <stdlib.h>
#include <math.h>

static NSString *const kComputeMSL = @""
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"kernel void add_one(device uint *data [[buffer(0)]], uint gid [[thread_position_in_grid]]) {\n"
"    data[gid] = data[gid] * 3u + 7u;\n"
"}\n";

static NSString *const kRenderMSL = @""
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct VSOut { float4 pos [[position]]; float4 col; };\n"
"vertex VSOut tri_vert(uint vid [[vertex_id]]) {\n"
"    const float3 pos[6] = {\n"
"        float3(-0.6,  0.6, 0.25), float3( 0.6,  0.6, 0.25), float3(-0.6, -0.6, 0.25),\n"
"        float3(-1.0,  1.0, 0.75), float3( 3.0,  1.0, 0.75), float3(-1.0, -3.0, 0.75)\n"
"    };\n"
"    float3 p = pos[vid];\n"
"    VSOut o;\n"
"    o.pos = float4(p, 1.0);\n"
"    if (vid < 3) o.col = float4((p.x + 1.0) * 0.5, (1.0 - p.y) * 0.5, 0.25, 1.0);\n"
"    else         o.col = float4(0.875, 0.125, 0.75, 1.0);\n"
"    return o;\n"
"}\n"
"fragment float4 tri_frag(VSOut in [[stage_in]]) { return in.col; }\n";

int main(int argc, char **argv) {
    @autoreleasepool {
        int wantNvidia = (argc > 1 && strcmp(argv[1], "--intel") == 0) ? 0 : 1;
        NSArray<id<MTLDevice>> *devs = MTLCopyAllDevices();
        printf("[1/4] MTLCopyAllDevices() -> %lu device(s):\n", (unsigned long)devs.count);
        id<MTLDevice> dev = nil;
        for (id<MTLDevice> d in devs) {
            printf("  - \"%s\" (class=%s, regID=0x%llx, headless=%d, unified=%d, vram=%llu MiB)\n",
                   d.name.UTF8String, object_getClassName(d), (unsigned long long)d.registryID,
                   (int)d.isHeadless, (int)d.hasUnifiedMemory,
                   (unsigned long long)(d.recommendedMaxWorkingSetSize / (1024ULL * 1024ULL)));
            if (wantNvidia && ([d.name containsString:@"NVIDIA"] || [d.name containsString:@"GeForce"] ||
                               [d.name containsString:@"GTX"] || strcmp(object_getClassName(d), "NVMTLDevice") == 0))
                dev = d;
            if (!wantNvidia && !dev) dev = d;
        }
        if (!dev) {
            fprintf(stderr, "[1/4] FAIL: no %s Metal device found!\n", wantNvidia ? "NVIDIA" : "Metal");
            return 1;
        }
        printf("[1/4] PASS: Selected \"%s\" (%s)\n", dev.name.UTF8String, object_getClassName(dev));

        id<MTLCommandQueue> q = [dev newCommandQueue];
        if (!q) { fprintf(stderr, "FAIL: newCommandQueue nil\n"); return 1; }

        /* [2/4] Metal Compute Shader */
        NSError *err = nil;
        id<MTLLibrary> compLib = [dev newLibraryWithSource:kComputeMSL options:nil error:&err];
        if (!compLib) { fprintf(stderr, "[2/4] FAIL: compile compute MSL: %s\n", err.localizedDescription.UTF8String); return 1; }
        id<MTLFunction> compFn = [compLib newFunctionWithName:@"add_one"];
        id<MTLComputePipelineState> cps = [dev newComputePipelineStateWithFunction:compFn error:&err];
        if (!cps) { fprintf(stderr, "[2/4] FAIL: compute pipeline: %s\n", err.localizedDescription.UTF8String); return 1; }

        const uint32_t N = 65536;
        id<MTLBuffer> buf = [dev newBufferWithLength:N * sizeof(uint32_t) options:MTLResourceStorageModeShared];
        uint32_t *ptr = (uint32_t *)buf.contents;
        for (uint32_t i = 0; i < N; i++) ptr[i] = i + 100u;

        id<MTLCommandBuffer> cb = [q commandBuffer];
        id<MTLComputeCommandEncoder> ce = [cb computeCommandEncoder];
        [ce setComputePipelineState:cps];
        [ce setBuffer:buf offset:0 atIndex:0];
        [ce dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        [ce endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        if (cb.error) { fprintf(stderr, "[2/4] FAIL: compute cmdbuf error: %s\n", cb.error.localizedDescription.UTF8String); return 1; }

        uint32_t cerr = 0;
        for (uint32_t i = 0; i < N; i++) {
            uint32_t exp = (i + 100u) * 3u + 7u;
            if (ptr[i] != exp) {
                if (cerr < 5) fprintf(stderr, "  compute mismatch[%u]: got %u expect %u\n", i, ptr[i], exp);
                cerr++;
            }
        }
        if (cerr) { fprintf(stderr, "[2/4] FAIL: %u compute mismatches\n", cerr); return 1; }
        printf("[2/4] PASS: Metal compute shader verified (%u elements)!\n", N);

        /* [3/4] Metal Blit + Private Texture2D */
        const uint32_t TW = 256, TH = 256;
        id<MTLBuffer> srcB = [dev newBufferWithLength:TW * TH * 4 options:MTLResourceStorageModeShared];
        id<MTLBuffer> dstB = [dev newBufferWithLength:TW * TH * 4 options:MTLResourceStorageModeShared];
        uint8_t *sp = (uint8_t *)srcB.contents;
        for (uint32_t y = 0; y < TH; y++)
            for (uint32_t x = 0; x < TW; x++) {
                uint32_t k = (y * TW + x) * 4;
                sp[k+0] = (uint8_t)x; sp[k+1] = (uint8_t)y; sp[k+2] = (uint8_t)(x ^ y); sp[k+3] = 255;
            }
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:TW height:TH mipmapped:NO];
        td.storageMode = MTLStorageModePrivate;
        td.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> privTex = [dev newTextureWithDescriptor:td];
        cb = [q commandBuffer];
        id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
        [be copyFromBuffer:srcB sourceOffset:0 sourceBytesPerRow:TW * 4 sourceBytesPerImage:TW * TH * 4 sourceSize:MTLSizeMake(TW, TH, 1)
                 toTexture:privTex destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
        [be copyFromTexture:privTex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(TW, TH, 1)
                   toBuffer:dstB destinationOffset:0 destinationBytesPerRow:TW * 4 destinationBytesPerImage:TW * TH * 4];
        [be endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        if (memcmp(srcB.contents, dstB.contents, TW * TH * 4) != 0) {
            fprintf(stderr, "[3/4] FAIL: Private Texture2D blit roundtrip mismatch\n"); return 1;
        }
        printf("[3/4] PASS: Metal Blit + Private Texture2D (%ux%u RGBA8) roundtrip verified!\n", TW, TH);

        /* [4/4] Metal 3D Render Pipeline + Depth32Float */
        const uint32_t W = 512, H = 512;
        id<MTLLibrary> rndLib = [dev newLibraryWithSource:kRenderMSL options:nil error:&err];
        if (!rndLib) { fprintf(stderr, "[4/4] FAIL: compile render MSL: %s\n", err.localizedDescription.UTF8String); return 1; }
        MTLRenderPipelineDescriptor *rpd = [MTLRenderPipelineDescriptor new];
        rpd.vertexFunction = [rndLib newFunctionWithName:@"tri_vert"];
        rpd.fragmentFunction = [rndLib newFunctionWithName:@"tri_frag"];
        rpd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        rpd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        id<MTLRenderPipelineState> rps = [dev newRenderPipelineStateWithDescriptor:rpd error:&err];
        if (!rps) { fprintf(stderr, "[4/4] FAIL: render pipeline: %s\n", err.localizedDescription.UTF8String); return 1; }

        MTLDepthStencilDescriptor *dsd = [MTLDepthStencilDescriptor new];
        dsd.depthCompareFunction = MTLCompareFunctionLess;
        dsd.depthWriteEnabled = YES;
        id<MTLDepthStencilState> dss = [dev newDepthStencilStateWithDescriptor:dsd];

        MTLTextureDescriptor *ctd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:W height:H mipmapped:NO];
        ctd.storageMode = MTLStorageModePrivate; ctd.usage = MTLTextureUsageRenderTarget;
        id<MTLTexture> colTex = [dev newTextureWithDescriptor:ctd];
        MTLTextureDescriptor *dtd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float width:W height:H mipmapped:NO];
        dtd.storageMode = MTLStorageModePrivate; dtd.usage = MTLTextureUsageRenderTarget;
        id<MTLTexture> depTex = [dev newTextureWithDescriptor:dtd];
        id<MTLBuffer> rb = [dev newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];

        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture = colTex;
        rp.colorAttachments[0].loadAction = MTLLoadActionClear;
        rp.colorAttachments[0].storeAction = MTLStoreActionStore;
        rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
        rp.depthAttachment.texture = depTex;
        rp.depthAttachment.loadAction = MTLLoadActionClear;
        rp.depthAttachment.storeAction = MTLStoreActionDontCare;
        rp.depthAttachment.clearDepth = 1.0;

        cb = [q commandBuffer];
        id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rp];
        [re setRenderPipelineState:rps];
        [re setDepthStencilState:dss];
        [re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        [re endEncoding];
        be = [cb blitCommandEncoder];
        [be copyFromTexture:colTex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(W, H, 1)
                   toBuffer:rb destinationOffset:0 destinationBytesPerRow:W * 4 destinationBytesPerImage:W * H * 4];
        [be endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        if (cb.error) { fprintf(stderr, "[4/4] FAIL: render cmdbuf error: %s\n", cb.error.localizedDescription.UTF8String); return 1; }

        uint8_t *px = (uint8_t *)rb.contents;
        uint32_t nearOk = 0, farOk = 0, perr = 0;
        for (uint32_t y = 0; y < H; y++) {
            /* In Metal NDC: y=+1 is top (row 0), y=-1 is bottom (row H-1) -> y_down = (y+0.5)/H*2 - 1 = -ndcY */
            float yd = ((y + 0.5f) / (float)H) * 2.0f - 1.0f;
            for (uint32_t x = 0; x < W; x++) {
                float xd = ((x + 0.5f) / (float)W) * 2.0f - 1.0f;
                float d0 = xd - (-0.6f), d1 = yd - (-0.6f), d2 = 0.0f - (xd + yd);
                if (fabsf(d0) < 0.015f || fabsf(d1) < 0.015f || fabsf(d2) < 0.015f) continue;
                uint8_t *p = &px[(y * W + x) * 4];
                if (d0 > 0 && d1 > 0 && d2 > 0) {
                    uint8_t er = (uint8_t)lroundf(((xd + 1.0f) * 0.5f) * 255.0f);
                    uint8_t eg = (uint8_t)lroundf(((yd + 1.0f) * 0.5f) * 255.0f);
                    if (abs((int)p[0]-er)<=2 && abs((int)p[1]-eg)<=2 && abs((int)p[2]-64)<=2 && p[3]==255) nearOk++;
                    else { if (perr < 5) fprintf(stderr, "  NEAR (%u,%u) got(%u,%u,%u,%u) exp(%u,%u,64,255)\n", x, y, p[0],p[1],p[2],p[3], er, eg); perr++; }
                } else {
                    if (abs((int)p[0]-223)<=2 && abs((int)p[1]-32)<=2 && abs((int)p[2]-191)<=2 && p[3]==255) farOk++;
                    else { if (perr < 5) fprintf(stderr, "  FAR  (%u,%u) got(%u,%u,%u,%u) exp(223,32,191,255)\n", x, y, p[0],p[1],p[2],p[3]); perr++; }
                }
            }
        }
        if (perr) { fprintf(stderr, "[4/4] FAIL: %u render mismatches (nearOk=%u, farOk=%u)\n", perr, nearOk, farOk); return 1; }
        printf("[4/4] PASS: Metal 3D render + Depth32Float verified! (nearOk=%u, farOk=%u, errs=0)\n", nearOk, farOk);
        printf("\nALL 4 METAL TESTS PASSED ON %s!\n", dev.name.UTF8String);
        return 0;
    }
}
