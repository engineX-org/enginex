// A Vulkan device with no window system, for runs without a window (`app.Config.offscreen`).
//
// sokol_app creates the instance and device together with a surface, so it cannot run without a
// display. sokol_gfx takes the same handles through sg_environment and accepts any image as the
// target of a swapchain pass, so a plain image stands in for the swapchain. The device is created
// with the features and extensions sokol_gfx needs, minus everything that is about presenting.
//
// The semaphores keep the swapchain contract: `acquire` signals present_complete (the frame waits
// for it) and the frame signals render_finished, which `release` waits for. The readback in
// gpu_timer_vk.c waits on render_finished and signals it again, so it sits between the two.
#include "offscreen_vk.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vulkan/vulkan.h>

static VkInstance g_instance;
static VkPhysicalDevice g_phys;
static VkDevice g_dev;
static VkQueue g_queue;
static uint32_t g_family;
static VkImage g_color, g_depth;
static VkDeviceMemory g_color_mem, g_depth_mem;
static VkImageView g_color_view, g_depth_view;
static VkSemaphore g_render_finished, g_present_complete;
static VkFence g_fence;
static int g_acquired;

static const char* k_device_exts[] = { VK_EXT_DESCRIPTOR_BUFFER_EXTENSION_NAME };

static int has_exts(VkPhysicalDevice pd) {
    uint32_t n = 0;
    vkEnumerateDeviceExtensionProperties(pd, NULL, &n, NULL);
    if (n == 0) return 0;
    VkExtensionProperties* props = (VkExtensionProperties*)calloc(n, sizeof *props);
    if (!props) return 0;
    vkEnumerateDeviceExtensionProperties(pd, NULL, &n, props);
    int ok = 1;
    for (size_t i = 0; i < sizeof k_device_exts / sizeof *k_device_exts; i++) {
        int found = 0;
        for (uint32_t j = 0; j < n; j++) if (strcmp(k_device_exts[i], props[j].extensionName) == 0) found = 1;
        if (!found) ok = 0;
    }
    free(props);
    return ok;
}

static int find_memory(uint32_t bits, VkMemoryPropertyFlags want, uint32_t* out) {
    VkPhysicalDeviceMemoryProperties mp;
    vkGetPhysicalDeviceMemoryProperties(g_phys, &mp);
    for (uint32_t i = 0; i < mp.memoryTypeCount; i++) {
        if ((bits & (1u << i)) && (mp.memoryTypes[i].propertyFlags & want) == want) {
            *out = i;
            return 1;
        }
    }
    return 0;
}

static int make_surface(VkFormat fmt, int w, int h, VkImageUsageFlags usage, VkImageAspectFlags aspect, VkImage* img, VkDeviceMemory* mem, VkImageView* view) {
    VkImageCreateInfo ic = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO, .imageType = VK_IMAGE_TYPE_2D, .format = fmt,
        .extent = { (uint32_t)w, (uint32_t)h, 1 }, .mipLevels = 1, .arrayLayers = 1, .samples = VK_SAMPLE_COUNT_1_BIT,
        .tiling = VK_IMAGE_TILING_OPTIMAL, .usage = usage, .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
        .initialLayout = VK_IMAGE_LAYOUT_UNDEFINED,
    };
    if (vkCreateImage(g_dev, &ic, NULL, img) != VK_SUCCESS) return 0;
    VkMemoryRequirements req;
    vkGetImageMemoryRequirements(g_dev, *img, &req);
    uint32_t type;
    if (!find_memory(req.memoryTypeBits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, &type) && !find_memory(req.memoryTypeBits, 0, &type)) return 0;
    VkMemoryAllocateInfo ma = { .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = req.size, .memoryTypeIndex = type };
    if (vkAllocateMemory(g_dev, &ma, NULL, mem) != VK_SUCCESS) return 0;
    if (vkBindImageMemory(g_dev, *img, *mem, 0) != VK_SUCCESS) return 0;
    VkImageViewCreateInfo vc = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .image = *img, .viewType = VK_IMAGE_VIEW_TYPE_2D, .format = fmt,
        .subresourceRange = { aspect, 0, 1, 0, 1 },
    };
    return vkCreateImageView(g_dev, &vc, NULL, view) == VK_SUCCESS;
}

static int create_instance(void) {
    VkApplicationInfo app = { .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO, .pApplicationName = "enginex", .pEngineName = "enginex", .apiVersion = VK_API_VERSION_1_3 };
    const char* exts[1];
    uint32_t n_ext = 0;
    uint32_t n = 0;
    vkEnumerateInstanceExtensionProperties(NULL, &n, NULL);
    VkExtensionProperties* props = (VkExtensionProperties*)calloc(n ? n : 1, sizeof *props);
    if (!props) return 0;
    vkEnumerateInstanceExtensionProperties(NULL, &n, props);
    for (uint32_t i = 0; i < n; i++) if (strcmp(props[i].extensionName, VK_EXT_DEBUG_UTILS_EXTENSION_NAME) == 0) exts[n_ext++] = VK_EXT_DEBUG_UTILS_EXTENSION_NAME;
    free(props);
    VkInstanceCreateInfo ci = { .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &app, .enabledExtensionCount = n_ext, .ppEnabledExtensionNames = exts };
    return vkCreateInstance(&ci, NULL, &g_instance) == VK_SUCCESS;
}

static int pick_device(void) {
    VkPhysicalDevice devs[8];
    uint32_t n = 8;
    VkResult r = vkEnumeratePhysicalDevices(g_instance, &n, devs);
    if (r != VK_SUCCESS && r != VK_INCOMPLETE) return 0;
    for (uint32_t i = 0; i < n; i++) {
        VkPhysicalDeviceProperties props;
        vkGetPhysicalDeviceProperties(devs[i], &props);
        if (props.apiVersion < VK_API_VERSION_1_3 || !has_exts(devs[i])) continue;
        VkQueueFamilyProperties fam[8];
        uint32_t nf = 8;
        vkGetPhysicalDeviceQueueFamilyProperties(devs[i], &nf, fam);
        const VkQueueFlags want = VK_QUEUE_GRAPHICS_BIT | VK_QUEUE_COMPUTE_BIT | VK_QUEUE_TRANSFER_BIT;
        for (uint32_t f = 0; f < nf; f++) {
            if ((fam[f].queueFlags & want) == want) {
                g_phys = devs[i];
                g_family = f;
                return 1;
            }
        }
    }
    return 0;
}

static int create_device(void) {
    float prio = 0.0f;
    VkDeviceQueueCreateInfo qi = { .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueFamilyIndex = g_family, .queueCount = 1, .pQueuePriorities = &prio };
    VkPhysicalDeviceFeatures2 supports = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2 };
    vkGetPhysicalDeviceFeatures2(g_phys, &supports);
    VkPhysicalDeviceDescriptorBufferFeaturesEXT db = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DESCRIPTOR_BUFFER_FEATURES_EXT, .descriptorBuffer = VK_TRUE };
    VkPhysicalDeviceExtendedDynamicStateFeaturesEXT xds = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTENDED_DYNAMIC_STATE_FEATURES_EXT, .pNext = &db, .extendedDynamicState = VK_TRUE };
    VkPhysicalDeviceVulkan12Features v12 = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES, .pNext = &xds, .bufferDeviceAddress = VK_TRUE };
    VkPhysicalDeviceVulkan13Features v13 = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES, .pNext = &v12, .dynamicRendering = VK_TRUE, .synchronization2 = VK_TRUE };
    VkPhysicalDeviceFeatures2 req = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, .pNext = &v13 };
    req.features.samplerAnisotropy = VK_TRUE;
    req.features.dualSrcBlend = VK_TRUE;
    req.features.fragmentStoresAndAtomics = VK_TRUE;
    req.features.textureCompressionBC = supports.features.textureCompressionBC;
    req.features.textureCompressionETC2 = supports.features.textureCompressionETC2;
    req.features.textureCompressionASTC_LDR = supports.features.textureCompressionASTC_LDR;
    req.features.drawIndirectFirstInstance = supports.features.drawIndirectFirstInstance;
    VkDeviceCreateInfo dci = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .pNext = &req, .queueCreateInfoCount = 1, .pQueueCreateInfos = &qi,
        .enabledExtensionCount = sizeof k_device_exts / sizeof *k_device_exts, .ppEnabledExtensionNames = k_device_exts,
    };
    if (vkCreateDevice(g_phys, &dci, NULL, &g_dev) != VK_SUCCESS) return 0;
    vkGetDeviceQueue(g_dev, g_family, 0, &g_queue);
    return g_queue != NULL;
}

int offscreen_vk_create(int w, int h, offscreen_vk_t* out) {
    if (!create_instance() || !pick_device() || !create_device()) {
        offscreen_vk_destroy();
        return 0;
    }
    VkSemaphoreCreateInfo si = { .sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO };
    VkFenceCreateInfo fi = { .sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
    if (!make_surface(VK_FORMAT_B8G8R8A8_UNORM, w, h, VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT, VK_IMAGE_ASPECT_COLOR_BIT, &g_color, &g_color_mem, &g_color_view) ||
        !make_surface(VK_FORMAT_D32_SFLOAT, w, h, VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT, VK_IMAGE_ASPECT_DEPTH_BIT, &g_depth, &g_depth_mem, &g_depth_view) ||
        vkCreateSemaphore(g_dev, &si, NULL, &g_render_finished) != VK_SUCCESS ||
        vkCreateSemaphore(g_dev, &si, NULL, &g_present_complete) != VK_SUCCESS ||
        vkCreateFence(g_dev, &fi, NULL, &g_fence) != VK_SUCCESS) {
        offscreen_vk_destroy();
        return 0;
    }
    VkPhysicalDeviceProperties props;
    vkGetPhysicalDeviceProperties(g_phys, &props);
    memset(out, 0, sizeof *out);
    out->instance = g_instance;
    out->physical_device = g_phys;
    out->device = g_dev;
    out->queue = g_queue;
    out->queue_family_index = g_family;
    out->color_image = g_color;
    out->color_view = g_color_view;
    out->depth_image = g_depth;
    out->depth_view = g_depth_view;
    out->render_finished = g_render_finished;
    out->present_complete = g_present_complete;
    strncpy(out->device_name, props.deviceName, sizeof out->device_name - 1);
    return 1;
}

void offscreen_vk_acquire(void) {
    if (g_acquired) {
        fprintf(stderr, "Assertion !_sapp.vk.swapchain_acquired: a second swapchain acquire in one frame\n");
        abort();
    }
    VkSubmitInfo si = { .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .signalSemaphoreCount = 1, .pSignalSemaphores = &g_present_complete };
    vkQueueSubmit(g_queue, 1, &si, VK_NULL_HANDLE);
    g_acquired = 1;
}

void offscreen_vk_release(void) {
    if (!g_acquired) return;
    VkPipelineStageFlags stage = VK_PIPELINE_STAGE_ALL_COMMANDS_BIT;
    VkSubmitInfo si = { .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .waitSemaphoreCount = 1, .pWaitSemaphores = &g_render_finished, .pWaitDstStageMask = &stage };
    vkResetFences(g_dev, 1, &g_fence);
    vkQueueSubmit(g_queue, 1, &si, g_fence);
    vkWaitForFences(g_dev, 1, &g_fence, VK_TRUE, UINT64_MAX);
    g_acquired = 0;
}

void offscreen_vk_destroy(void) {
    if (g_dev) {
        vkDeviceWaitIdle(g_dev);
        if (g_fence) vkDestroyFence(g_dev, g_fence, NULL);
        if (g_render_finished) vkDestroySemaphore(g_dev, g_render_finished, NULL);
        if (g_present_complete) vkDestroySemaphore(g_dev, g_present_complete, NULL);
        if (g_color_view) vkDestroyImageView(g_dev, g_color_view, NULL);
        if (g_depth_view) vkDestroyImageView(g_dev, g_depth_view, NULL);
        if (g_color) vkDestroyImage(g_dev, g_color, NULL);
        if (g_depth) vkDestroyImage(g_dev, g_depth, NULL);
        if (g_color_mem) vkFreeMemory(g_dev, g_color_mem, NULL);
        if (g_depth_mem) vkFreeMemory(g_dev, g_depth_mem, NULL);
        vkDestroyDevice(g_dev, NULL);
    }
    if (g_instance) vkDestroyInstance(g_instance, NULL);
    g_fence = VK_NULL_HANDLE;
    g_render_finished = g_present_complete = VK_NULL_HANDLE;
    g_color_view = g_depth_view = VK_NULL_HANDLE;
    g_color = g_depth = VK_NULL_HANDLE;
    g_color_mem = g_depth_mem = VK_NULL_HANDLE;
    g_dev = VK_NULL_HANDLE;
    g_instance = VK_NULL_HANDLE;
}
