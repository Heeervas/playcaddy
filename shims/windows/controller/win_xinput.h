/*
 * XInput controllers as edge-triggered events. XInput is loaded at run time, so a machine
 * without it simply reports no controllers.
 */
#ifndef PC_WIN_XINPUT_H
#define PC_WIN_XINPUT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "../pc_status.h"

#ifdef __cplusplus
extern "C" {
#endif

#define PC_CONTROLLER_COUNT 4
/* Per controller: 21 buttons plus one connection change. */
#define PC_CONTROLLER_MAX_EVENTS (PC_CONTROLLER_COUNT * 22)

/* The low 16 bits match XInput. The rest are analog inputs turned into buttons. */
enum {
    PC_BUTTON_DPAD_UP = 0x0001,
    PC_BUTTON_DPAD_DOWN = 0x0002,
    PC_BUTTON_DPAD_LEFT = 0x0004,
    PC_BUTTON_DPAD_RIGHT = 0x0008,
    PC_BUTTON_START = 0x0010,
    PC_BUTTON_BACK = 0x0020,
    PC_BUTTON_LEFT_THUMB = 0x0040,
    PC_BUTTON_RIGHT_THUMB = 0x0080,
    PC_BUTTON_LEFT_SHOULDER = 0x0100,
    PC_BUTTON_RIGHT_SHOULDER = 0x0200,
    PC_BUTTON_GUIDE = 0x0400, /* Only when pc_controllers_have_guide() is true. */
    PC_BUTTON_A = 0x1000,
    PC_BUTTON_B = 0x2000,
    PC_BUTTON_X = 0x4000,
    PC_BUTTON_Y = 0x8000,
    PC_BUTTON_LEFT_TRIGGER = 0x00010000,
    PC_BUTTON_RIGHT_TRIGGER = 0x00020000,
    PC_BUTTON_STICK_UP = 0x00040000,
    PC_BUTTON_STICK_DOWN = 0x00080000,
    PC_BUTTON_STICK_LEFT = 0x00100000,
    PC_BUTTON_STICK_RIGHT = 0x00200000
};

enum {
    PC_CONTROLLER_CONNECTED = 1,
    PC_CONTROLLER_DISCONNECTED = 2,
    PC_CONTROLLER_PRESSED = 3,
    PC_CONTROLLER_RELEASED = 4
};

typedef struct pc_controller_event {
    uint32_t controller; /* 0 to 3 */
    uint32_t type;       /* PC_CONTROLLER_* */
    uint32_t button;     /* One PC_BUTTON_* bit, or 0 for connection changes. */
} pc_controller_event;

typedef struct pc_controller_state {
    bool connected;
    uint32_t held;     /* PC_BUTTON_* bits that were reported as pressed. */
    float left_x;      /* -1 to 1 after a radial deadzone; right is positive. */
    float left_y;      /* -1 to 1 after a radial deadzone; up is positive. */
} pc_controller_state;

typedef struct pc_controllers pc_controllers;

/* Succeeds without XInput or without controllers. Fails only when out of memory. */
pc_status pc_controllers_open(pc_controllers **out_controllers);

/*
 * Polls all controllers. `capacity` must be at least PC_CONTROLLER_MAX_EVENTS so that no edge
 * is ever dropped. Every PRESSED gets a matching RELEASED, also on disconnect. Buttons that are
 * already down when a controller connects are ignored until released. Empty slots are probed
 * about once a second because probing them is slow. Use one thread per instance.
 */
pc_status pc_controllers_poll(pc_controllers *controllers, pc_controller_event *events,
                              size_t capacity, size_t *event_count);

/* State as of the last poll. */
pc_status pc_controllers_get_state(const pc_controllers *controllers, uint32_t controller,
                                   pc_controller_state *state);

bool pc_controllers_have_guide(const pc_controllers *controllers);

/* NULL is allowed. */
void pc_controllers_close(pc_controllers *controllers);

#ifdef __cplusplus
}
#endif

#endif
