#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <math.h>
#include <vulkan/vulkan.h>

#define VK_CHECK(x) do { VkResult _r = (x); if (_r != VK_SUCCESS) { \
    fprintf(stderr, "VK_CHECK failed at line %d: %s -> %d\n", __LINE__, #x, _r); return 1; } } while (0)

static uint32_t find_mem(const VkPhysicalDeviceMemoryProperties *mp, uint32_t bits, VkMemoryPropertyFlags req) {
    for (uint32_t i = 0; i < mp->memoryTypeCount; i++)
        if ((bits & (1u << i)) && (mp->memoryTypes[i].propertyFlags & req) == req) return i;
    return UINT32_MAX;
}

static uint8_t *load_file(const char *path, size_t *sz) {
    FILE *f = fopen(path, "rb");
    if (!f) { perror(path); return NULL; }
    fseek(f, 0, SEEK_END); *sz = (size_t)ftell(f); fseek(f, 0, SEEK_SET);
    uint8_t *b = malloc(*sz);
    if (fread(b, 1, *sz, f) != *sz) { free(b); fclose(f); return NULL; }
    fclose(f);
    return b;
}

int main(int argc, char **argv) {
    const uint32_t W = 512, H = 512;
    VkApplicationInfo ai = { .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO, .apiVersion = VK_API_VERSION_1_3 };
    VkInstanceCreateInfo ici = { .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &ai };
    VkInstance inst; VK_CHECK(vkCreateInstance(&ici, NULL, &inst));
    uint32_t cnt = 1; VkPhysicalDevice pdev;
    VK_CHECK(vkEnumeratePhysicalDevices(inst, &cnt, &pdev));
    VkPhysicalDeviceProperties props; vkGetPhysicalDeviceProperties(pdev, &props);
    VkPhysicalDeviceMemoryProperties mp; vkGetPhysicalDeviceMemoryProperties(pdev, &mp);
    printf("[3D] GPU: %s\n", props.deviceName);

    float prio = 1.0f;
    VkDeviceQueueCreateInfo qci = { .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueFamilyIndex = 0, .queueCount = 1, .pQueuePriorities = &prio };
    VkDeviceCreateInfo dci = { .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .queueCreateInfoCount = 1, .pQueueCreateInfos = &qci };
    VkDevice dev; VK_CHECK(vkCreateDevice(pdev, &dci, NULL, &dev));
    VkQueue queue; vkGetDeviceQueue(dev, 0, 0, &queue);

    /* Color optimal image (pte_kind 0xfe) + Depth optimal image (pte_kind 0x7b) */
    VkImageCreateInfo colInfo = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO, .imageType = VK_IMAGE_TYPE_2D,
        .format = VK_FORMAT_R8G8B8A8_UNORM, .extent = { W, H, 1 }, .mipLevels = 1, .arrayLayers = 1,
        .samples = VK_SAMPLE_COUNT_1_BIT, .tiling = VK_IMAGE_TILING_OPTIMAL,
        .usage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT,
        .sharingMode = VK_SHARING_MODE_EXCLUSIVE, .initialLayout = VK_IMAGE_LAYOUT_UNDEFINED,
    };
    VkImage colImg; VK_CHECK(vkCreateImage(dev, &colInfo, NULL, &colImg));
    VkMemoryRequirements colReq; vkGetImageMemoryRequirements(dev, colImg, &colReq);
    VkMemoryAllocateInfo colAi = { .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = colReq.size,
        .memoryTypeIndex = find_mem(&mp, colReq.memoryTypeBits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT) };
    VkDeviceMemory colMem; VK_CHECK(vkAllocateMemory(dev, &colAi, NULL, &colMem));
    VK_CHECK(vkBindImageMemory(dev, colImg, colMem, 0));

    VkImageCreateInfo depInfo = colInfo;
    depInfo.format = VK_FORMAT_D32_SFLOAT;
    depInfo.usage = VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT;
    VkImage depImg; VK_CHECK(vkCreateImage(dev, &depInfo, NULL, &depImg));
    VkMemoryRequirements depReq; vkGetImageMemoryRequirements(dev, depImg, &depReq);
    VkMemoryAllocateInfo depAi = { .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = depReq.size,
        .memoryTypeIndex = find_mem(&mp, depReq.memoryTypeBits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT) };
    VkDeviceMemory depMem; VK_CHECK(vkAllocateMemory(dev, &depAi, NULL, &depMem));
    VK_CHECK(vkBindImageMemory(dev, depImg, depMem, 0));

    VkImageViewCreateInfo colVci = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .image = colImg, .viewType = VK_IMAGE_VIEW_TYPE_2D,
        .format = VK_FORMAT_R8G8B8A8_UNORM, .subresourceRange = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 }
    };
    VkImageView colView; VK_CHECK(vkCreateImageView(dev, &colVci, NULL, &colView));
    VkImageViewCreateInfo depVci = colVci;
    depVci.image = depImg; depVci.format = VK_FORMAT_D32_SFLOAT; depVci.subresourceRange.aspectMask = VK_IMAGE_ASPECT_DEPTH_BIT;
    VkImageView depView; VK_CHECK(vkCreateImageView(dev, &depVci, NULL, &depView));

    VkAttachmentDescription atts[2] = {
        { .format = VK_FORMAT_R8G8B8A8_UNORM, .samples = VK_SAMPLE_COUNT_1_BIT,
          .loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR, .storeOp = VK_ATTACHMENT_STORE_OP_STORE,
          .stencilLoadOp = VK_ATTACHMENT_LOAD_OP_DONT_CARE, .stencilStoreOp = VK_ATTACHMENT_STORE_OP_DONT_CARE,
          .initialLayout = VK_IMAGE_LAYOUT_UNDEFINED, .finalLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL },
        { .format = VK_FORMAT_D32_SFLOAT, .samples = VK_SAMPLE_COUNT_1_BIT,
          .loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR, .storeOp = VK_ATTACHMENT_STORE_OP_DONT_CARE,
          .stencilLoadOp = VK_ATTACHMENT_LOAD_OP_DONT_CARE, .stencilStoreOp = VK_ATTACHMENT_STORE_OP_DONT_CARE,
          .initialLayout = VK_IMAGE_LAYOUT_UNDEFINED, .finalLayout = VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL },
    };
    VkAttachmentReference colRef = { 0, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL };
    VkAttachmentReference depRef = { 1, VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL };
    VkSubpassDescription subpass = {
        .pipelineBindPoint = VK_PIPELINE_BIND_POINT_GRAPHICS,
        .colorAttachmentCount = 1, .pColorAttachments = &colRef, .pDepthStencilAttachment = &depRef
    };
    VkRenderPassCreateInfo rpci = {
        .sType = VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO, .attachmentCount = 2, .pAttachments = atts,
        .subpassCount = 1, .pSubpasses = &subpass
    };
    VkRenderPass rp; VK_CHECK(vkCreateRenderPass(dev, &rpci, NULL, &rp));

    VkImageView fbViews[2] = { colView, depView };
    VkFramebufferCreateInfo fbci = {
        .sType = VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO, .renderPass = rp,
        .attachmentCount = 2, .pAttachments = fbViews, .width = W, .height = H, .layers = 1
    };
    VkFramebuffer fb; VK_CHECK(vkCreateFramebuffer(dev, &fbci, NULL, &fb));

    size_t vsSz, fsSz;
    const char *vsPath = (argc > 1) ? argv[1] : "tri.vert.spv";
    const char *fsPath = (argc > 2) ? argv[2] : "tri.frag.spv";
    uint8_t *vsCode = load_file(vsPath, &vsSz);
    uint8_t *fsCode = load_file(fsPath, &fsSz);
    VkShaderModuleCreateInfo vsmci = { .sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO, .codeSize = vsSz, .pCode = (const uint32_t *)vsCode };
    VkShaderModuleCreateInfo fsmci = { .sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO, .codeSize = fsSz, .pCode = (const uint32_t *)fsCode };
    VkShaderModule vsMod, fsMod;
    VK_CHECK(vkCreateShaderModule(dev, &vsmci, NULL, &vsMod));
    VK_CHECK(vkCreateShaderModule(dev, &fsmci, NULL, &fsMod));

    VkPipelineShaderStageCreateInfo stages[2] = {
        { .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = VK_SHADER_STAGE_VERTEX_BIT, .module = vsMod, .pName = "main" },
        { .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = VK_SHADER_STAGE_FRAGMENT_BIT, .module = fsMod, .pName = "main" },
    };
    VkPipelineVertexInputStateCreateInfo vi = { .sType = VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO };
    VkPipelineInputAssemblyStateCreateInfo ia = { .sType = VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO, .topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST };
    VkViewport vp = { 0, 0, (float)W, (float)H, 0.0f, 1.0f };
    VkRect2D sc = { {0, 0}, {W, H} };
    VkPipelineViewportStateCreateInfo vps = { .sType = VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO, .viewportCount = 1, .pViewports = &vp, .scissorCount = 1, .pScissors = &sc };
    VkPipelineRasterizationStateCreateInfo rs = { .sType = VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO, .polygonMode = VK_POLYGON_MODE_FILL, .cullMode = VK_CULL_MODE_NONE, .frontFace = VK_FRONT_FACE_CLOCKWISE, .lineWidth = 1.0f };
    VkPipelineMultisampleStateCreateInfo ms = { .sType = VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO, .rasterizationSamples = VK_SAMPLE_COUNT_1_BIT };
    VkPipelineDepthStencilStateCreateInfo ds = { .sType = VK_STRUCTURE_TYPE_PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO, .depthTestEnable = VK_TRUE, .depthWriteEnable = VK_TRUE, .depthCompareOp = VK_COMPARE_OP_LESS };
    VkPipelineColorBlendAttachmentState cba = { .colorWriteMask = 0xf };
    VkPipelineColorBlendStateCreateInfo cb = { .sType = VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO, .attachmentCount = 1, .pAttachments = &cba };
    VkPipelineLayoutCreateInfo plci = { .sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO };
    VkPipelineLayout pl; VK_CHECK(vkCreatePipelineLayout(dev, &plci, NULL, &pl));
    VkGraphicsPipelineCreateInfo gpci = {
        .sType = VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
        .stageCount = 2, .pStages = stages, .pVertexInputState = &vi, .pInputAssemblyState = &ia,
        .pViewportState = &vps, .pRasterizationState = &rs, .pMultisampleState = &ms,
        .pDepthStencilState = &ds, .pColorBlendState = &cb, .layout = pl, .renderPass = rp, .subpass = 0
    };
    VkPipeline pipe; VK_CHECK(vkCreateGraphicsPipelines(dev, VK_NULL_HANDLE, 1, &gpci, NULL, &pipe));

    VkBufferCreateInfo bci = { .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = (VkDeviceSize)W * H * 4, .usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT };
    VkBuffer rbBuf; VK_CHECK(vkCreateBuffer(dev, &bci, NULL, &rbBuf));
    VkMemoryRequirements rbReq; vkGetBufferMemoryRequirements(dev, rbBuf, &rbReq);
    VkMemoryAllocateInfo rbAi = { .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = rbReq.size,
        .memoryTypeIndex = find_mem(&mp, rbReq.memoryTypeBits, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT) };
    VkDeviceMemory rbMem; VK_CHECK(vkAllocateMemory(dev, &rbAi, NULL, &rbMem));
    VK_CHECK(vkBindBufferMemory(dev, rbBuf, rbMem, 0));

    VkCommandPoolCreateInfo cpci = { .sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, .queueFamilyIndex = 0 };
    VkCommandPool pool; VK_CHECK(vkCreateCommandPool(dev, &cpci, NULL, &pool));
    VkCommandBufferAllocateInfo cbai = { .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = pool, .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY, .commandBufferCount = 1 };
    VkCommandBuffer cmd; VK_CHECK(vkAllocateCommandBuffers(dev, &cbai, &cmd));

    VkCommandBufferBeginInfo bi = { .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
    VK_CHECK(vkBeginCommandBuffer(cmd, &bi));
    VkClearValue cvs[2];
    cvs[0].color = (VkClearColorValue){ .float32 = { 0.0f, 0.0f, 0.0f, 1.0f } };
    cvs[1].depthStencil = (VkClearDepthStencilValue){ 1.0f, 0 };
    VkRenderPassBeginInfo rpbi = {
        .sType = VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO, .renderPass = rp, .framebuffer = fb,
        .renderArea = { {0, 0}, {W, H} }, .clearValueCount = 2, .pClearValues = cvs
    };
    vkCmdBeginRenderPass(cmd, &rpbi, VK_SUBPASS_CONTENTS_INLINE);
    vkCmdBindPipeline(cmd, VK_PIPELINE_BIND_POINT_GRAPHICS, pipe);
    /* Draw Tri 0 (near z=0.25 gradient) FIRST, then Tri 1 (far z=0.75 magenta) SECOND -> tests depth write + depth reject! */
    vkCmdDraw(cmd, 6, 1, 0, 0);
    vkCmdEndRenderPass(cmd);

    VkBufferImageCopy bic = { .imageSubresource = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1 }, .imageExtent = { W, H, 1 } };
    vkCmdCopyImageToBuffer(cmd, colImg, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, rbBuf, 1, &bic);
    VK_CHECK(vkEndCommandBuffer(cmd));

    VkSubmitInfo si = { .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &cmd };
    VkFenceCreateInfo fci = { .sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
    VkFence fence; VK_CHECK(vkCreateFence(dev, &fci, NULL, &fence));
    VK_CHECK(vkQueueSubmit(queue, 1, &si, fence));
    VK_CHECK(vkWaitForFences(dev, 1, &fence, VK_TRUE, 5000000000ULL));

    uint8_t *px = NULL;
    VK_CHECK(vkMapMemory(dev, rbMem, 0, (VkDeviceSize)W * H * 4, 0, (void **)&px));

    /* Verify EVERY SINGLE PIXEL across all 512x512 (skipping 2px around triangle diagonal/edges for subpixel rounding) */
    uint32_t nearOk = 0, farOk = 0, errs = 0;
    for (uint32_t y = 0; y < H; y++) {
        float ndcY = ((y + 0.5f) / (float)H) * 2.0f - 1.0f;
        for (uint32_t x = 0; x < W; x++) {
            float ndcX = ((x + 0.5f) / (float)W) * 2.0f - 1.0f;
            /* Tri 0: (-0.6,-0.6), (0.6,-0.6), (-0.6,0.6) -> x >= -0.6, y >= -0.6, x + y <= 0.0 */
            float d0 = ndcX - (-0.6f);
            float d1 = ndcY - (-0.6f);
            float d2 = 0.0f - (ndcX + ndcY);
            if (fabsf(d0) < 0.015f || fabsf(d1) < 0.015f || fabsf(d2) < 0.015f) continue; /* skip exact edge */
            uint8_t *p = &px[(y * W + x) * 4];
            uint8_t er, eg, eb, ea;
            if (d0 > 0 && d1 > 0 && d2 > 0) {
                /* Must be NEAR gradient triangle (Tri 0 occluded Tri 1 via D32F depth test!) */
                er = (uint8_t)lroundf(((ndcX + 1.0f) * 0.5f) * 255.0f);
                eg = (uint8_t)lroundf(((ndcY + 1.0f) * 0.5f) * 255.0f);
                eb = 64; ea = 255;
                if (abs((int)p[0]-er) <= 2 && abs((int)p[1]-eg) <= 2 && abs((int)p[2]-eb) <= 2 && p[3] == 255)
                    nearOk++;
                else {
                    if (errs < 10) fprintf(stderr, "  NEAR mismatch (%u,%u): got (%u,%u,%u,%u) expect (%u,%u,%u,%u)\n",
                                           x, y, p[0], p[1], p[2], p[3], er, eg, eb, ea);
                    errs++;
                }
            } else {
                /* Must be FAR magenta triangle (Tri 1): (223, 32, 191, 255) */
                er = 223; eg = 32; eb = 191; ea = 255;
                if (abs((int)p[0]-er) <= 2 && abs((int)p[1]-eg) <= 2 && abs((int)p[2]-eb) <= 2 && p[3] == 255)
                    farOk++;
                else {
                    if (errs < 10) fprintf(stderr, "  FAR  mismatch (%u,%u): got (%u,%u,%u,%u) expect (%u,%u,%u,%u)\n",
                                           x, y, p[0], p[1], p[2], p[3], er, eg, eb, ea);
                    errs++;
                }
            }
        }
    }
    printf("[3D] Sample pixels:\n");
    uint32_t pts[][2] = {{160,160}, {200,150}, {150,240}, {400,400}, {50,50}};
    for (int i = 0; i < 5; i++) {
        uint32_t x = pts[i][0], y = pts[i][1];
        uint8_t *p = &px[(y * W + x) * 4];
        printf("  (%3u,%3u) -> RGBA(%3u,%3u,%3u,%3u)\n", x, y, p[0], p[1], p[2], p[3]);
    }
    vkUnmapMemory(dev, rbMem);
    vkDestroyFence(dev, fence, NULL);
    vkDestroyCommandPool(dev, pool, NULL);
    vkDestroyBuffer(dev, rbBuf, NULL); vkFreeMemory(dev, rbMem, NULL);
    vkDestroyPipeline(dev, pipe, NULL); vkDestroyPipelineLayout(dev, pl, NULL);
    vkDestroyShaderModule(dev, vsMod, NULL); vkDestroyShaderModule(dev, fsMod, NULL);
    vkDestroyFramebuffer(dev, fb, NULL); vkDestroyRenderPass(dev, rp, NULL);
    vkDestroyImageView(dev, depView, NULL); vkDestroyImageView(dev, colView, NULL);
    vkDestroyImage(dev, depImg, NULL); vkFreeMemory(dev, depMem, NULL);
    vkDestroyImage(dev, colImg, NULL); vkFreeMemory(dev, colMem, NULL);
    vkDestroyDevice(dev, NULL);
    vkDestroyInstance(inst, NULL);
    free(vsCode); free(fsCode);

    if (errs) {
        fprintf(stderr, "[3D] FAIL: %u pixel mismatches (nearOk=%u, farOk=%u)\n", errs, nearOk, farOk);
        return 1;
    }
    printf("[3D] PASS! 3D Maxwell 0xb197 render + D32F depth test + 0xfe tiled gradient detile verified! (nearOk=%u, farOk=%u, errs=0)\n", nearOk, farOk);
    return 0;
}
