// Linux no-op stub for hexstream-tray so workspace checks, headless UI tests, and bandage run on Linux.
#include <stddef.h>
#include <stdint.h>

uint64_t hexstream_tray_init(void) {
    return 0u;
}

void hexstream_tray_set_state(
    uint32_t visual_state,
    const uint8_t *tooltip_ptr,
    size_t tooltip_len,
    uint32_t has_update,
    uint32_t paused
) {
    (void)visual_state;
    (void)tooltip_ptr;
    (void)tooltip_len;
    (void)has_update;
    (void)paused;
}

uint32_t hexstream_tray_poll_action(double *anchor_x, double *anchor_y) {
    if (anchor_x) *anchor_x = 0.0;
    if (anchor_y) *anchor_y = 0.0;
    return 0u;
}

void hexstream_tray_wake(void) {}

void hexstream_tray_shutdown(void) {}
