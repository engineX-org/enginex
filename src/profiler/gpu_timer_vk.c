// GPU timer and screenshot readback for the Vulkan backend (Linux).
//
// sokol_gfx does not expose its command buffers or images on Vulkan, only the instance, device and
// queue (sg_environment, through sokol_glue) and, per frame, the swapchain image and its
// semaphores (sg_swapchain). Both features work from those alone:
//
//  - Timer: two small command buffers of ours write a timestamp each, one submitted right before
//    sg_commit and one right after. Queue order puts them around the frame's own submission, and a
//    bottom-of-pipe timestamp waits for everything submitted earlier, so the difference is the GPU
//    time of the frame (the begin stamp is also the end of the previous frame, so an idle GPU does
//    not count the CPU time before the frame). With vsync on the frame's work waits for the
//    swapchain image; benchmark with the immediate present mode.
//  - Readback: a copy of the swapchain image into a host buffer, submitted after sg_commit and
//    before the present. The submit waits on and signals the image's render_finished semaphore, so
//    the present still waits for the frame. The copy needs TRANSFER_SRC usage on the swapchain
//    images, which our sokol fork requests when the surface supports it.
#include "gpu_timer.h"
#include <stdlib.h>
#include <string.h>
#include <vulkan/vulkan.h>

#define RING 4
#define NS_MASK ((1ull << 40) - 1)

static VkPhysicalDevice g_phys;
static VkDevice g_dev;
static VkQueue g_queue;
static uint32_t g_family;

static int g_state; // 0 untried, 1 ready, -1 unavailable
static VkQueryPool g_pool;
static VkCommandPool g_cpool;
static VkCommandBuffer g_cb_begin[RING], g_cb_end[RING];
static double g_period_ns;
static uint64_t g_valid_mask;
static int g_head;    // slot of the next measurement
static int g_pending; // measurements submitted but not yet read, oldest first
static int g_open;    // begin stamp submitted, end stamp not yet
static uint64_t g_latest;
static uint32_t g_seq;

void gpu_vk_init(const void* instance, const void* phys, const void* device, const void* queue, uint32_t family) {
    (void)instance;
    g_phys = (VkPhysicalDevice)phys;
    g_dev = (VkDevice)device;
    g_queue = (VkQueue)queue;
    g_family = family;
}

void gpu_vk_shutdown(void) {
    if (!g_dev || g_state != 1) return;
    vkDeviceWaitIdle(g_dev);
    vkDestroyCommandPool(g_dev, g_cpool, NULL); // frees its command buffers
    vkDestroyQueryPool(g_dev, g_pool, NULL);
    g_state = -1;
}

static void timer_init(void) {
    g_state = -1;
    if (!g_dev) return;
    VkPhysicalDeviceProperties props;
    vkGetPhysicalDeviceProperties(g_phys, &props);
    g_period_ns = props.limits.timestampPeriod;
    uint32_t n = 0;
    vkGetPhysicalDeviceQueueFamilyProperties(g_phys, &n, NULL);
    VkQueueFamilyProperties* fam = (VkQueueFamilyProperties*)calloc(n, sizeof *fam);
    if (!fam) return;
    vkGetPhysicalDeviceQueueFamilyProperties(g_phys, &n, fam);
    uint32_t bits = g_family < n ? fam[g_family].timestampValidBits : 0;
    free(fam);
    if (bits == 0 || g_period_ns <= 0) return;
    g_valid_mask = bits >= 64 ? ~0ull : ((1ull << bits) - 1);

    VkQueryPoolCreateInfo qp = { .sType = VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO, .queryType = VK_QUERY_TYPE_TIMESTAMP, .queryCount = RING * 2 };
    if (vkCreateQueryPool(g_dev, &qp, NULL, &g_pool) != VK_SUCCESS) return;
    VkCommandPoolCreateInfo cp = { .sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, .queueFamilyIndex = g_family };
    if (vkCreateCommandPool(g_dev, &cp, NULL, &g_cpool) != VK_SUCCESS) return;
    VkCommandBuffer cbs[RING * 2];
    VkCommandBufferAllocateInfo ai = { .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = g_cpool, .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY, .commandBufferCount = RING * 2 };
    if (vkAllocateCommandBuffers(g_dev, &ai, cbs) != VK_SUCCESS) return;
    VkCommandBufferBeginInfo bi = { .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
    for (int i = 0; i < RING; i++) {
        g_cb_begin[i] = cbs[i * 2];
        g_cb_end[i] = cbs[i * 2 + 1];
        vkBeginCommandBuffer(g_cb_begin[i], &bi);
        vkCmdResetQueryPool(g_cb_begin[i], g_pool, (uint32_t)i * 2, 2);
        vkCmdWriteTimestamp(g_cb_begin[i], VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, g_pool, (uint32_t)i * 2);
        vkEndCommandBuffer(g_cb_begin[i]);
        vkBeginCommandBuffer(g_cb_end[i], &bi);
        vkCmdWriteTimestamp(g_cb_end[i], VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, g_pool, (uint32_t)i * 2 + 1);
        vkEndCommandBuffer(g_cb_end[i]);
    }
    g_state = 1;
}

static void submit_one(VkCommandBuffer cb) {
    VkSubmitInfo si = { .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &cb };
    vkQueueSubmit(g_queue, 1, &si, VK_NULL_HANDLE);
}

// Nothing to do at the start of the frame: the begin stamp goes in right before the commit.
void gpu_timer_begin(const void* queue) { (void)queue; }

void gpu_timer_end(void) {
    if (g_state == 0) timer_init();
    if (g_state != 1 || g_pending == RING) return;
    submit_one(g_cb_begin[g_head]);
    g_open = 1;
}

void gpu_timer_after(const void* queue) {
    (void)queue;
    if (!g_open) return;
    submit_one(g_cb_end[g_head]);
    g_open = 0;
    g_head = (g_head + 1) % RING;
    g_pending++;
}

uint64_t gpu_timer_poll(void) {
    while (g_state == 1 && g_pending > 0) {
        int slot = (g_head + RING - g_pending) % RING;
        uint64_t t[2];
        VkResult r = vkGetQueryPoolResults(g_dev, g_pool, (uint32_t)slot * 2, 2, sizeof t, t, sizeof(uint64_t), VK_QUERY_RESULT_64_BIT);
        if (r != VK_SUCCESS) break;
        g_pending--;
        uint64_t ticks = ((t[1] & g_valid_mask) - (t[0] & g_valid_mask)) & g_valid_mask;
        uint64_t ns = (uint64_t)((double)ticks * g_period_ns);
        g_latest = ((uint64_t)(++g_seq) << 40) | (ns & NS_MASK);
    }
    return g_latest;
}

int gpu_read_texture_rgba8(const void* queue, const void* texture, int w, int h, uint8_t* out) {
    (void)queue; (void)texture; (void)w; (void)h; (void)out;
    return 0;
}

static int find_memory(VkMemoryRequirements req, VkMemoryPropertyFlags want, uint32_t* out) {
    VkPhysicalDeviceMemoryProperties mp;
    vkGetPhysicalDeviceMemoryProperties(g_phys, &mp);
    for (uint32_t i = 0; i < mp.memoryTypeCount; i++) {
        if ((req.memoryTypeBits & (1u << i)) && (mp.memoryTypes[i].propertyFlags & want) == want) {
            *out = i;
            return 1;
        }
    }
    return 0;
}

// Copies the swapchain image of the frame sg_commit just submitted into `out` (w*h*4 bytes, top row
// first, RGBA). `render_finished` is the image's render_finished_semaphore. Blocks until done.
int gpu_vk_read_swapchain_rgba8(const void* image, const void* render_finished, int w, int h, int bgra, uint8_t* out) {
    if (!g_dev || !image || !render_finished) return 0;
    VkImage img = (VkImage)image;
    VkSemaphore sem = (VkSemaphore)render_finished;
    VkDeviceSize size = (VkDeviceSize)w * (VkDeviceSize)h * 4;
    int ok = 0;
    VkBuffer buf = VK_NULL_HANDLE;
    VkDeviceMemory mem = VK_NULL_HANDLE;
    VkCommandPool pool = VK_NULL_HANDLE;
    VkFence fence = VK_NULL_HANDLE;
    void* map = NULL;

    VkBufferCreateInfo bc = { .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = size, .usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT, .sharingMode = VK_SHARING_MODE_EXCLUSIVE };
    if (vkCreateBuffer(g_dev, &bc, NULL, &buf) != VK_SUCCESS) goto done;
    VkMemoryRequirements req;
    vkGetBufferMemoryRequirements(g_dev, buf, &req);
    uint32_t type;
    if (!find_memory(req, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT | VK_MEMORY_PROPERTY_HOST_CACHED_BIT, &type) &&
        !find_memory(req, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT, &type)) goto done;
    VkMemoryAllocateInfo ma = { .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = req.size, .memoryTypeIndex = type };
    if (vkAllocateMemory(g_dev, &ma, NULL, &mem) != VK_SUCCESS) goto done;
    if (vkBindBufferMemory(g_dev, buf, mem, 0) != VK_SUCCESS) goto done;
    if (vkMapMemory(g_dev, mem, 0, size, 0, &map) != VK_SUCCESS) goto done;

    VkCommandPoolCreateInfo cp = { .sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, .flags = VK_COMMAND_POOL_CREATE_TRANSIENT_BIT, .queueFamilyIndex = g_family };
    if (vkCreateCommandPool(g_dev, &cp, NULL, &pool) != VK_SUCCESS) goto done;
    VkCommandBuffer cb;
    VkCommandBufferAllocateInfo ai = { .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = pool, .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY, .commandBufferCount = 1 };
    if (vkAllocateCommandBuffers(g_dev, &ai, &cb) != VK_SUCCESS) goto done;
    VkCommandBufferBeginInfo bi = { .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO, .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT };
    vkBeginCommandBuffer(cb, &bi);
    VkImageMemoryBarrier b = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
        .srcAccessMask = VK_ACCESS_MEMORY_WRITE_BIT,
        .dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT,
        .oldLayout = VK_IMAGE_LAYOUT_PRESENT_SRC_KHR,
        .newLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
        .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .image = img,
        .subresourceRange = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 },
    };
    vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, NULL, 0, NULL, 1, &b);
    VkBufferImageCopy region = { .imageSubresource = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1 }, .imageExtent = { (uint32_t)w, (uint32_t)h, 1 } };
    vkCmdCopyImageToBuffer(cb, img, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, buf, 1, &region);
    b.srcAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
    b.dstAccessMask = 0;
    b.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
    b.newLayout = VK_IMAGE_LAYOUT_PRESENT_SRC_KHR;
    vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, 0, 0, NULL, 0, NULL, 1, &b);
    vkEndCommandBuffer(cb);

    VkFenceCreateInfo fc = { .sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
    if (vkCreateFence(g_dev, &fc, NULL, &fence) != VK_SUCCESS) goto done;
    VkPipelineStageFlags wait_stage = VK_PIPELINE_STAGE_TRANSFER_BIT;
    VkSubmitInfo si = {
        .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
        .waitSemaphoreCount = 1, .pWaitSemaphores = &sem, .pWaitDstStageMask = &wait_stage,
        .commandBufferCount = 1, .pCommandBuffers = &cb,
        .signalSemaphoreCount = 1, .pSignalSemaphores = &sem,
    };
    if (vkQueueSubmit(g_queue, 1, &si, fence) != VK_SUCCESS) goto done;
    if (vkWaitForFences(g_dev, 1, &fence, VK_TRUE, 10ull * 1000 * 1000 * 1000) != VK_SUCCESS) goto done;

    memcpy(out, map, (size_t)size);
    if (bgra) {
        for (VkDeviceSize i = 0; i + 3 < size; i += 4) {
            uint8_t t = out[i];
            out[i] = out[i + 2];
            out[i + 2] = t;
        }
    }
    ok = 1;
done:
    if (fence) vkDestroyFence(g_dev, fence, NULL);
    if (pool) vkDestroyCommandPool(g_dev, pool, NULL);
    if (map) vkUnmapMemory(g_dev, mem);
    if (mem) vkFreeMemory(g_dev, mem, NULL);
    if (buf) vkDestroyBuffer(g_dev, buf, NULL);
    return ok;
}

int gpu_vk_max_uniform_buffer_range(void) {
    if (!g_phys) return 0;
    VkPhysicalDeviceProperties props;
    vkGetPhysicalDeviceProperties(g_phys, &props);
    return props.limits.maxUniformBufferRange > 0x7fffffff ? 0x7fffffff : (int)props.limits.maxUniformBufferRange;
}

void gpu_vk_buffer_limits(uint64_t* buffer, uint64_t* storage) {
    if (!g_phys) return;
    VkPhysicalDeviceMaintenance4Properties m4 = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MAINTENANCE_4_PROPERTIES };
    VkPhysicalDeviceMaintenance3Properties m3 = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MAINTENANCE_3_PROPERTIES, .pNext = &m4 };
    VkPhysicalDeviceProperties2 props = { .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &m3 };
    vkGetPhysicalDeviceProperties2(g_phys, &props);
    *buffer = m3.maxMemoryAllocationSize < m4.maxBufferSize ? m3.maxMemoryAllocationSize : m4.maxBufferSize;
    *storage = props.properties.limits.maxStorageBufferRange;
}

int gpu_vk_max_samples(void) {
    if (!g_phys) return 4;
    VkPhysicalDeviceProperties props;
    vkGetPhysicalDeviceProperties(g_phys, &props);
    VkSampleCountFlags f = props.limits.framebufferColorSampleCounts & props.limits.framebufferDepthSampleCounts;
    if (f & VK_SAMPLE_COUNT_8_BIT) return 8;
    if (f & VK_SAMPLE_COUNT_4_BIT) return 4;
    if (f & VK_SAMPLE_COUNT_2_BIT) return 2;
    return 1;
}
