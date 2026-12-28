#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vulkan/vulkan.h>

int main(void) {
    VkApplicationInfo ai = { .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO, .apiVersion = VK_API_VERSION_1_3 };
    VkInstanceCreateInfo ici = { .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &ai };
    VkInstance inst;
    if (vkCreateInstance(&ici, NULL, &inst) != VK_SUCCESS) return 1;
    uint32_t n = 1; VkPhysicalDevice pd;
    vkEnumeratePhysicalDevices(inst, &n, &pd);

    VkPhysicalDeviceVulkan13Features f13 = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES };
    VkPhysicalDeviceVulkan12Features f12 = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES, .pNext = &f13 };
    VkPhysicalDeviceVulkan11Features f11 = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES, .pNext = &f12 };
    VkPhysicalDeviceFeatures2 f2 = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, .pNext = &f11 };
    vkGetPhysicalDeviceFeatures2(pd, &f2);

    printf("shaderInt64=%u robustBufferAccess=%u sampleRateShading=%u tess=%u geom=%u multiDrawIndirect=%u\n",
           f2.features.shaderInt64, f2.features.robustBufferAccess, f2.features.sampleRateShading,
           f2.features.tessellationShader, f2.features.geometryShader, f2.features.multiDrawIndirect);
    printf("v12: bufferDeviceAddress=%u descriptorIndexing=%u runtimeDescriptorArray=%u timelineSemaphore=%u scalarBlockLayout=%u\n",
           f12.bufferDeviceAddress, f12.descriptorIndexing, f12.runtimeDescriptorArray, f12.timelineSemaphore, f12.scalarBlockLayout);
    printf("v12: shaderSampledImageArrayNonUniform=%u storageImgNonUniform=%u partialBound=%u sampledUAB=%u storageUAB=%u unusedPending=%u\n",
           f12.shaderSampledImageArrayNonUniformIndexing, f12.shaderStorageImageArrayNonUniformIndexing,
           f12.descriptorBindingPartiallyBound, f12.descriptorBindingSampledImageUpdateAfterBind,
           f12.descriptorBindingStorageImageUpdateAfterBind, f12.descriptorBindingUpdateUnusedWhilePending);
    printf("v12: uTexBufNonUniform=%u sTexBufNonUniform=%u uTexBufUAB=%u sTexBufUAB=%u hostQueryReset=%u\n",
           f12.shaderUniformTexelBufferArrayNonUniformIndexing, f12.shaderStorageTexelBufferArrayNonUniformIndexing,
           f12.descriptorBindingUniformTexelBufferUpdateAfterBind, f12.descriptorBindingStorageTexelBufferUpdateAfterBind,
           f12.hostQueryReset);
    printf("v13: dynamicRendering=%u synchronization2=%u maintenance4=%u\n",
           f13.dynamicRendering, f13.synchronization2, f13.maintenance4);

    uint32_t ec = 0; vkEnumerateDeviceExtensionProperties(pd, NULL, &ec, NULL);
    VkExtensionProperties *ep = calloc(ec, sizeof *ep);
    vkEnumerateDeviceExtensionProperties(pd, NULL, &ec, ep);
    const char *want[] = {
        "VK_EXT_extended_dynamic_state3", "VK_EXT_depth_clip_enable", "VK_EXT_memory_budget",
        "VK_EXT_external_memory_host", "VK_EXT_image_drm_format_modifier", "VK_KHR_external_memory_fd",
        "VK_EXT_mutable_descriptor_type", "VK_EXT_calibrated_timestamps", "VK_EXT_sample_locations",
        "VK_KHR_pipeline_executable_properties", "VK_EXT_provoking_vertex", "VK_KHR_vertex_attribute_divisor",
        "VK_EXT_pipeline_robustness", "VK_KHR_push_descriptor", "VK_KHR_synchronization2",
        "VK_KHR_dynamic_rendering", "VK_KHR_buffer_device_address", NULL
    };
    printf("Extensions (%u total):\n", ec);
    for (int w = 0; want[w]; w++) {
        int ok = 0;
        for (uint32_t i = 0; i < ec; i++) if (!strcmp(ep[i].extensionName, want[w])) { ok = 1; break; }
        printf("  %-42s %s\n", want[w], ok ? "YES" : "no");
    }
    free(ep);
    vkDestroyInstance(inst, NULL);
    return 0;
}
