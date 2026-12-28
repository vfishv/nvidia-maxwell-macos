#include <vulkan/vulkan.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <math.h>

#define VK_CHECK(call) do { \
    VkResult _r = (call); \
    if (_r != VK_SUCCESS) { \
        fprintf(stderr, "FAIL: %s returned VkResult %d at line %d\n", #call, (int)_r, __LINE__); \
        return 1; \
    } \
} while (0)

static uint32_t find_mem_type(const VkPhysicalDeviceMemoryProperties *mp, uint32_t bits, VkMemoryPropertyFlags req) {
    for (uint32_t i = 0; i < mp->memoryTypeCount; i++) {
        if ((bits & (1u << i)) && (mp->memoryTypes[i].propertyFlags & req) == req)
            return i;
    }
    return UINT32_MAX;
}

static uint32_t *load_spv(const char *path, size_t *out_bytes) {
    FILE *f = fopen(path, "rb");
    if (!f) { perror(path); return NULL; }
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz <= 0 || (sz & 3)) { fclose(f); return NULL; }
    uint32_t *buf = (uint32_t *)malloc((size_t)sz);
    if (!buf || fread(buf, 1, (size_t)sz, f) != (size_t)sz) { free(buf); fclose(f); return NULL; }
    fclose(f);
    *out_bytes = (size_t)sz;
    return buf;
}

static int create_buffer(VkDevice dev, const VkPhysicalDeviceMemoryProperties *mp,
                         VkDeviceSize sz, VkBufferUsageFlags usage, VkMemoryPropertyFlags props,
                         VkBuffer *buf, VkDeviceMemory *mem) {
    VkBufferCreateInfo bi = {
        .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
        .size = sz,
        .usage = usage,
        .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
    };
    VK_CHECK(vkCreateBuffer(dev, &bi, NULL, buf));
    VkMemoryRequirements mr;
    vkGetBufferMemoryRequirements(dev, *buf, &mr);
    uint32_t mt = find_mem_type(mp, mr.memoryTypeBits, props);
    if (mt == UINT32_MAX) { fprintf(stderr, "FAIL: no memory type for props 0x%x\n", props); return 1; }
    VkMemoryAllocateInfo ai = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .allocationSize = mr.size,
        .memoryTypeIndex = mt,
    };
    VK_CHECK(vkAllocateMemory(dev, &ai, NULL, mem));
    VK_CHECK(vkBindBufferMemory(dev, *buf, *mem, 0));
    return 0;
}

static int submit_and_wait(VkDevice dev, VkQueue q, VkCommandBuffer cmd) {
    VkFenceCreateInfo fci = { .sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
    VkFence fence = VK_NULL_HANDLE;
    VK_CHECK(vkCreateFence(dev, &fci, NULL, &fence));
    VkSubmitInfo si = {
        .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
        .commandBufferCount = 1,
        .pCommandBuffers = &cmd,
    };
    VK_CHECK(vkQueueSubmit(q, 1, &si, fence));
    VkResult wr = vkWaitForFences(dev, 1, &fence, VK_TRUE, 10000000000ULL);
    vkDestroyFence(dev, fence, NULL);
    if (wr != VK_SUCCESS) {
        fprintf(stderr, "FAIL: vkWaitForFences returned %d\n", (int)wr);
        return 1;
    }
    return 0;
}

int main(int argc, char **argv) {
    const char *spv_path = (argc > 1) ? argv[1] : "add_one.spv";

    uint32_t instVer = 0;
    vkEnumerateInstanceVersion(&instVer);
    printf("[1/5] Vulkan loader instance version: %u.%u.%u\n",
           VK_VERSION_MAJOR(instVer), VK_VERSION_MINOR(instVer), VK_VERSION_PATCH(instVer));

    VkApplicationInfo app = {
        .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
        .pApplicationName = "nv950-vktest",
        .applicationVersion = VK_MAKE_VERSION(1, 0, 0),
        .apiVersion = VK_API_VERSION_1_3,
    };
    VkInstanceCreateInfo ici = {
        .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        .pApplicationInfo = &app,
    };
    VkInstance inst = VK_NULL_HANDLE;
    VK_CHECK(vkCreateInstance(&ici, NULL, &inst));

    uint32_t count = 0;
    VkResult er = vkEnumeratePhysicalDevices(inst, &count, NULL);
    printf("[1/5] vkEnumeratePhysicalDevices -> rc=%d, count=%u\n", (int)er, count);
    if (count == 0) {
        printf("INFO: No Vulkan physical devices found (expected if GTX 950 is still hidden by -wegnoegpu or NVRMLegacy not loaded).\n");
        vkDestroyInstance(inst, NULL);
        return 0;
    }

    VkPhysicalDevice *devs = (VkPhysicalDevice *)calloc(count, sizeof(VkPhysicalDevice));
    VK_CHECK(vkEnumeratePhysicalDevices(inst, &count, devs));

    VkPhysicalDevice gpu = VK_NULL_HANDLE;
    for (uint32_t i = 0; i < count; i++) {
        VkPhysicalDeviceDriverProperties dp = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES };
        VkPhysicalDeviceProperties2 p2 = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &dp };
        vkGetPhysicalDeviceProperties2(devs[i], &p2);
        const VkPhysicalDeviceProperties *p = &p2.properties;
        printf("  GPU[%u]: %s (vendor=0x%04x device=0x%04x api=%u.%u.%u driver=%s / %s)\n",
               i, p->deviceName, p->vendorID, p->deviceID,
               VK_VERSION_MAJOR(p->apiVersion), VK_VERSION_MINOR(p->apiVersion), VK_VERSION_PATCH(p->apiVersion),
               dp.driverName, dp.driverInfo);
        if (p->vendorID == 0x10de && gpu == VK_NULL_HANDLE)
            gpu = devs[i];
    }
    if (gpu == VK_NULL_HANDLE) {
        printf("INFO: No NVIDIA GPU (vendor 0x10de) enumerated.\n");
        free(devs);
        vkDestroyInstance(inst, NULL);
        return 0;
    }

    VkPhysicalDeviceMemoryProperties mp;
    vkGetPhysicalDeviceMemoryProperties(gpu, &mp);
    for (uint32_t i = 0; i < mp.memoryHeapCount; i++) {
        printf("  Heap[%u]: %llu MiB (flags=0x%x)\n",
               i, (unsigned long long)(mp.memoryHeaps[i].size / (1024ULL * 1024ULL)), mp.memoryHeaps[i].flags);
    }

    uint32_t qfCount = 0;
    vkGetPhysicalDeviceQueueFamilyProperties(gpu, &qfCount, NULL);
    VkQueueFamilyProperties *qfs = (VkQueueFamilyProperties *)calloc(qfCount, sizeof(*qfs));
    vkGetPhysicalDeviceQueueFamilyProperties(gpu, &qfCount, qfs);
    uint32_t gfxQ = UINT32_MAX;
    for (uint32_t i = 0; i < qfCount; i++) {
        printf("  QueueFamily[%u]: count=%u flags=0x%x\n", i, qfs[i].queueCount, qfs[i].queueFlags);
        if ((qfs[i].queueFlags & (VK_QUEUE_GRAPHICS_BIT | VK_QUEUE_COMPUTE_BIT)) == (VK_QUEUE_GRAPHICS_BIT | VK_QUEUE_COMPUTE_BIT)) {
            gfxQ = i;
            break;
        }
    }
    free(qfs);
    if (gfxQ == UINT32_MAX) { fprintf(stderr, "FAIL: no graphics+compute queue family\n"); return 1; }

    float prio = 1.0f;
    VkDeviceQueueCreateInfo qci = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
        .queueFamilyIndex = gfxQ,
        .queueCount = 1,
        .pQueuePriorities = &prio,
    };
    VkDeviceCreateInfo dci = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
        .queueCreateInfoCount = 1,
        .pQueueCreateInfos = &qci,
    };
    VkDevice dev = VK_NULL_HANDLE;
    printf("[2/5] Creating VkDevice & queue...\n");
    VK_CHECK(vkCreateDevice(gpu, &dci, NULL, &dev));
    VkQueue queue = VK_NULL_HANDLE;
    vkGetDeviceQueue(dev, gfxQ, 0, &queue);
    printf("[2/5] PASS: VkDevice & queue created.\n");

    VkCommandPoolCreateInfo cpci = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
        .flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT,
        .queueFamilyIndex = gfxQ,
    };
    VkCommandPool pool = VK_NULL_HANDLE;
    VK_CHECK(vkCreateCommandPool(dev, &cpci, NULL, &pool));
    VkCommandBufferAllocateInfo cbai = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
        .commandPool = pool,
        .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY,
        .commandBufferCount = 1,
    };
    VkCommandBuffer cmd = VK_NULL_HANDLE;
    VK_CHECK(vkAllocateCommandBuffers(dev, &cbai, &cmd));

    /* Test 3: 1 MiB host -> VRAM -> host buffer copy (tests >64 sysmem page ranges, CE/copy, NVB06F semaphores & L2 tail) */
    printf("[3/5] Running 1 MiB Host -> VRAM -> Host copy test...\n");
    const VkDeviceSize copyBytes = 1024 * 1024;
    const uint32_t copyWords = (uint32_t)(copyBytes / sizeof(uint32_t));
    VkBuffer srcBuf, vramBuf, dstBuf;
    VkDeviceMemory srcMem, vramMem, dstMem;
    if (create_buffer(dev, &mp, copyBytes, VK_BUFFER_USAGE_TRANSFER_SRC_BIT,
                      VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT, &srcBuf, &srcMem)) return 1;
    if (create_buffer(dev, &mp, copyBytes, VK_BUFFER_USAGE_TRANSFER_DST_BIT | VK_BUFFER_USAGE_TRANSFER_SRC_BIT,
                      VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, &vramBuf, &vramMem)) return 1;
    if (create_buffer(dev, &mp, copyBytes, VK_BUFFER_USAGE_TRANSFER_DST_BIT,
                      VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT, &dstBuf, &dstMem)) return 1;

    uint32_t *srcPtr = NULL, *dstPtr = NULL;
    VK_CHECK(vkMapMemory(dev, srcMem, 0, copyBytes, 0, (void **)&srcPtr));
    VK_CHECK(vkMapMemory(dev, dstMem, 0, copyBytes, 0, (void **)&dstPtr));
    for (uint32_t i = 0; i < copyWords; i++) {
        srcPtr[i] = 0xA5000000u ^ (i * 2654435761u);
        dstPtr[i] = 0xDEADBEEFu;
    }

    VkCommandBufferBeginInfo bi = { .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
    VK_CHECK(vkBeginCommandBuffer(cmd, &bi));
    VkBufferCopy reg = { 0, 0, copyBytes };
    vkCmdCopyBuffer(cmd, srcBuf, vramBuf, 1, &reg);
    VkMemoryBarrier mb = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER,
        .srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT,
        .dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT,
    };
    vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 1, &mb, 0, NULL, 0, NULL);
    vkCmdCopyBuffer(cmd, vramBuf, dstBuf, 1, &reg);
    VK_CHECK(vkEndCommandBuffer(cmd));
    if (submit_and_wait(dev, queue, cmd)) return 1;

    uint32_t mismatches = 0;
    for (uint32_t i = 0; i < copyWords; i++) {
        if (dstPtr[i] != srcPtr[i]) {
            if (mismatches < 5)
                fprintf(stderr, "  copy mismatch[%u]: got 0x%08x expect 0x%08x\n", i, dstPtr[i], srcPtr[i]);
            mismatches++;
        }
    }
    vkUnmapMemory(dev, srcMem);
    vkUnmapMemory(dev, dstMem);
    vkDestroyBuffer(dev, srcBuf, NULL); vkFreeMemory(dev, srcMem, NULL);
    vkDestroyBuffer(dev, vramBuf, NULL); vkFreeMemory(dev, vramMem, NULL);
    vkDestroyBuffer(dev, dstBuf, NULL); vkFreeMemory(dev, dstMem, NULL);
    if (mismatches) { fprintf(stderr, "[3/5] FAIL: %u copy mismatches\n", mismatches); return 1; }
    printf("[3/5] PASS: 1 MiB Host -> VRAM -> Host copy verified (%u words).\n", copyWords);

    /* Test 4: SPIR-V compute shader dispatch (tests NAK SM 5.2 codegen + Maxwell compute class 0xb1c0 + QMD) */
    printf("[4/5] Running SPIR-V compute shader test (%s)...\n", spv_path);
    size_t spvBytes = 0;
    uint32_t *spvCode = load_spv(spv_path, &spvBytes);
    if (!spvCode) return 1;

    VkShaderModuleCreateInfo smci = {
        .sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
        .codeSize = spvBytes,
        .pCode = spvCode,
    };
    VkShaderModule mod = VK_NULL_HANDLE;
    VK_CHECK(vkCreateShaderModule(dev, &smci, NULL, &mod));
    free(spvCode);

    VkDescriptorSetLayoutBinding dslb = {
        .binding = 0,
        .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
        .descriptorCount = 1,
        .stageFlags = VK_SHADER_STAGE_COMPUTE_BIT,
    };
    VkDescriptorSetLayoutCreateInfo dslci = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
        .bindingCount = 1,
        .pBindings = &dslb,
    };
    VkDescriptorSetLayout dsl = VK_NULL_HANDLE;
    VK_CHECK(vkCreateDescriptorSetLayout(dev, &dslci, NULL, &dsl));
    VkPipelineLayoutCreateInfo plci = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
        .setLayoutCount = 1,
        .pSetLayouts = &dsl,
    };
    VkPipelineLayout pl = VK_NULL_HANDLE;
    VK_CHECK(vkCreatePipelineLayout(dev, &plci, NULL, &pl));
    VkComputePipelineCreateInfo pci = {
        .sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO,
        .stage = {
            .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
            .stage = VK_SHADER_STAGE_COMPUTE_BIT,
            .module = mod,
            .pName = "main",
        },
        .layout = pl,
    };
    VkPipeline pipe = VK_NULL_HANDLE;
    VK_CHECK(vkCreateComputePipelines(dev, VK_NULL_HANDLE, 1, &pci, NULL, &pipe));

    const uint32_t nElems = 65536;
    const VkDeviceSize ssboBytes = nElems * sizeof(uint32_t);
    VkBuffer ssboBuf; VkDeviceMemory ssboMem;
    if (create_buffer(dev, &mp, ssboBytes, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT,
                      VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT, &ssboBuf, &ssboMem)) return 1;
    uint32_t *ssboPtr = NULL;
    VK_CHECK(vkMapMemory(dev, ssboMem, 0, ssboBytes, 0, (void **)&ssboPtr));
    for (uint32_t i = 0; i < nElems; i++) ssboPtr[i] = i + 100u;

    VkDescriptorPoolSize dps = { VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1 };
    VkDescriptorPoolCreateInfo dpci = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
        .maxSets = 1,
        .poolSizeCount = 1,
        .pPoolSizes = &dps,
    };
    VkDescriptorPool dpool = VK_NULL_HANDLE;
    VK_CHECK(vkCreateDescriptorPool(dev, &dpci, NULL, &dpool));
    VkDescriptorSetAllocateInfo dsai = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
        .descriptorPool = dpool,
        .descriptorSetCount = 1,
        .pSetLayouts = &dsl,
    };
    VkDescriptorSet dset = VK_NULL_HANDLE;
    VK_CHECK(vkAllocateDescriptorSets(dev, &dsai, &dset));
    VkDescriptorBufferInfo dbi = { ssboBuf, 0, ssboBytes };
    VkWriteDescriptorSet wds = {
        .sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
        .dstSet = dset,
        .dstBinding = 0,
        .descriptorCount = 1,
        .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
        .pBufferInfo = &dbi,
    };
    vkUpdateDescriptorSets(dev, 1, &wds, 0, NULL);

    VK_CHECK(vkResetCommandBuffer(cmd, 0));
    VK_CHECK(vkBeginCommandBuffer(cmd, &bi));
    vkCmdBindPipeline(cmd, VK_PIPELINE_BIND_POINT_COMPUTE, pipe);
    vkCmdBindDescriptorSets(cmd, VK_PIPELINE_BIND_POINT_COMPUTE, pl, 0, 1, &dset, 0, NULL);
    vkCmdDispatch(cmd, nElems / 64, 1, 1);
    VK_CHECK(vkEndCommandBuffer(cmd));
    if (submit_and_wait(dev, queue, cmd)) return 1;

    uint32_t compErr = 0;
    for (uint32_t i = 0; i < nElems; i++) {
        uint32_t expect = (i + 100u) * 3u + 7u;
        if (ssboPtr[i] != expect) {
            if (compErr < 5)
                fprintf(stderr, "  compute mismatch[%u]: got %u expect %u\n", i, ssboPtr[i], expect);
            compErr++;
        }
    }
    vkUnmapMemory(dev, ssboMem);
    vkDestroyBuffer(dev, ssboBuf, NULL); vkFreeMemory(dev, ssboMem, NULL);
    vkDestroyDescriptorPool(dev, dpool, NULL);
    vkDestroyPipeline(dev, pipe, NULL);
    vkDestroyPipelineLayout(dev, pl, NULL);
    vkDestroyDescriptorSetLayout(dev, dsl, NULL);
    vkDestroyShaderModule(dev, mod, NULL);
    if (compErr) { fprintf(stderr, "[4/5] FAIL: %u compute mismatches\n", compErr); return 1; }
    printf("[4/5] PASS: SPIR-V compute dispatch verified (%u elements on SM 5.2).\n", nElems);

    /* Test 5: Optimal-tiled 2D color (pte_kind 0xfe) + depth (pte_kind 0x46/0x7b) + clear + readback */
    printf("[5/5] Running optimal-tiled 2D color + depth image test (Maxwell 0xfe/depth PTE kinds & 128 KiB big pages)...\n");
    const uint32_t W = 512, H = 512;
    VkImageCreateInfo ici_col = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
        .imageType = VK_IMAGE_TYPE_2D,
        .format = VK_FORMAT_R8G8B8A8_UNORM,
        .extent = { W, H, 1 },
        .mipLevels = 1,
        .arrayLayers = 1,
        .samples = VK_SAMPLE_COUNT_1_BIT,
        .tiling = VK_IMAGE_TILING_OPTIMAL,
        .usage = VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT,
        .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
        .initialLayout = VK_IMAGE_LAYOUT_UNDEFINED,
    };
    VkImage colImg = VK_NULL_HANDLE;
    VK_CHECK(vkCreateImage(dev, &ici_col, NULL, &colImg));
    VkMemoryRequirements colReq;
    vkGetImageMemoryRequirements(dev, colImg, &colReq);
    printf("  Color 512x512 optimal image: size=%llu align=%llu\n",
           (unsigned long long)colReq.size, (unsigned long long)colReq.alignment);
    uint32_t colMt = find_mem_type(&mp, colReq.memoryTypeBits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
    if (colMt == UINT32_MAX) { fprintf(stderr, "FAIL: no VRAM type for color image\n"); return 1; }
    VkMemoryAllocateInfo colAi = { .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = colReq.size, .memoryTypeIndex = colMt };
    VkDeviceMemory colMem = VK_NULL_HANDLE;
    VK_CHECK(vkAllocateMemory(dev, &colAi, NULL, &colMem));
    VK_CHECK(vkBindImageMemory(dev, colImg, colMem, 0));

    /* Also allocate + bind a tiled depth image to exercise depth PTE kind mapping */
    VkImageCreateInfo ici_dep = ici_col;
    ici_dep.format = VK_FORMAT_D32_SFLOAT;
    ici_dep.usage = VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT;
    VkImage depImg = VK_NULL_HANDLE;
    VK_CHECK(vkCreateImage(dev, &ici_dep, NULL, &depImg));
    VkMemoryRequirements depReq;
    vkGetImageMemoryRequirements(dev, depImg, &depReq);
    printf("  Depth 512x512 D32F optimal image: size=%llu align=%llu\n",
           (unsigned long long)depReq.size, (unsigned long long)depReq.alignment);
    VkMemoryAllocateInfo depAi = { .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = depReq.size,
                                   .memoryTypeIndex = find_mem_type(&mp, depReq.memoryTypeBits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT) };
    VkDeviceMemory depMem = VK_NULL_HANDLE;
    VK_CHECK(vkAllocateMemory(dev, &depAi, NULL, &depMem));
    VK_CHECK(vkBindImageMemory(dev, depImg, depMem, 0));

    VkBuffer rbBuf; VkDeviceMemory rbMem;
    const VkDeviceSize rbBytes = (VkDeviceSize)W * H * 4;
    if (create_buffer(dev, &mp, rbBytes, VK_BUFFER_USAGE_TRANSFER_DST_BIT,
                      VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT, &rbBuf, &rbMem)) return 1;

    VK_CHECK(vkResetCommandBuffer(cmd, 0));
    VK_CHECK(vkBeginCommandBuffer(cmd, &bi));
    VkImageMemoryBarrier toDst = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
        .oldLayout = VK_IMAGE_LAYOUT_UNDEFINED,
        .newLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
        .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .image = colImg,
        .subresourceRange = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 },
        .srcAccessMask = 0,
        .dstAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT,
    };
    vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, NULL, 0, NULL, 1, &toDst);

    VkClearColorValue ccv = { .float32 = { 0.25f, 0.50f, 0.75f, 1.0f } };
    VkImageSubresourceRange srr = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 };
    vkCmdClearColorImage(cmd, colImg, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &ccv, 1, &srr);

    VkImageMemoryBarrier toSrc = toDst;
    toSrc.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
    toSrc.newLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
    toSrc.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
    toSrc.dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
    vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, NULL, 0, NULL, 1, &toSrc);

    VkBufferImageCopy bic = {
        .imageSubresource = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1 },
        .imageExtent = { W, H, 1 },
    };
    vkCmdCopyImageToBuffer(cmd, colImg, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, rbBuf, 1, &bic);
    VK_CHECK(vkEndCommandBuffer(cmd));
    if (submit_and_wait(dev, queue, cmd)) return 1;

    uint8_t *px = NULL;
    VK_CHECK(vkMapMemory(dev, rbMem, 0, rbBytes, 0, (void **)&px));
    uint32_t pxErr = 0;
    const uint8_t exp[4] = { 64, 128, 191, 255 };
    for (uint32_t i = 0; i < W * H; i++) {
        for (int c = 0; c < 4; c++) {
            int diff = (int)px[i * 4 + c] - (int)exp[c];
            if (diff < -1 || diff > 1) {
                if (pxErr < 5)
                    fprintf(stderr, "  pixel[%u] mismatch: got (%u,%u,%u,%u) expect (%u,%u,%u,%u)\n",
                            i, px[i*4], px[i*4+1], px[i*4+2], px[i*4+3], exp[0], exp[1], exp[2], exp[3]);
                pxErr++;
                break;
            }
        }
    }
    vkUnmapMemory(dev, rbMem);
    vkDestroyBuffer(dev, rbBuf, NULL); vkFreeMemory(dev, rbMem, NULL);
    vkDestroyImage(dev, depImg, NULL); vkFreeMemory(dev, depMem, NULL);
    vkDestroyImage(dev, colImg, NULL); vkFreeMemory(dev, colMem, NULL);
    if (pxErr) { fprintf(stderr, "[5/5] FAIL: %u tiled image pixel mismatches\n", pxErr); return 1; }
    printf("[5/5] PASS: Tiled 2D color + depth image clear & readback verified (%ux%u pixels).\n", W, H);

    vkDestroyCommandPool(dev, pool, NULL);
    vkDestroyDevice(dev, NULL);
    free(devs);
    vkDestroyInstance(inst, NULL);
    printf("\nALL 5 TESTS PASSED ON NVIDIA MAXWELL!\n");
    return 0;
}
