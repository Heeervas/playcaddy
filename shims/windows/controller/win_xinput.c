#include "win_xinput.h"

#include "../pc_internal.h"
#include "../platform/win_platform.h"

#include <math.h>

#define STICK_DEADZONE 7849.0f /* XINPUT_GAMEPAD_LEFT_THUMB_DEADZONE */
#define STICK_RANGE 32767.0f
/* Separate press and release points stop a stick near the threshold from repeating. */
#define STICK_PRESS 0.50f
#define STICK_RELEASE 0.35f
#define TRIGGER_PRESS 64
#define TRIGGER_RELEASE 30

#define PROBE_INTERVAL_MS 1000u
#define PROBE_STAGGER_MS 250u
#define GUIDE_ORDINAL 100
/* 0x0800 is reserved; dropping it keeps polls within PC_CONTROLLER_MAX_EVENTS. */
#define XINPUT_BUTTON_MASK 0xF7FFu

/* XINPUT_STATE plus the extra field that the undocumented XInputGetStateEx writes. */
typedef struct xinput_state {
    DWORD packet;
    WORD buttons;
    BYTE left_trigger;
    BYTE right_trigger;
    SHORT left_x;
    SHORT left_y;
    SHORT right_x;
    SHORT right_y;
    DWORD reserved;
} xinput_state;

typedef DWORD(WINAPI *xinput_get_state_fn)(DWORD index, xinput_state *state);

typedef struct controller_slot {
    pc_controller_state state;
    uint32_t ignored; /* Down since connecting; not reported until released. */
    ULONGLONG next_probe;
} controller_slot;

struct pc_controllers {
    HMODULE library;
    xinput_get_state_fn get_state;
    bool has_guide;
    controller_slot slots[PC_CONTROLLER_COUNT];
};

typedef struct event_list {
    pc_controller_event *events;
    size_t count;
} event_list;

static void load_xinput(pc_controllers *controllers)
{
    /* The generic function pointer type keeps -Wcast-function-type quiet. */
    void (*entry)(void) = NULL;
    controllers->library = LoadLibraryExW(L"xinput1_4.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (controllers->library != NULL) {
        entry = (void (*)(void))GetProcAddress(controllers->library,
                                               MAKEINTRESOURCEA(GUIDE_ORDINAL));
        controllers->has_guide = entry != NULL;
    } else {
        controllers->library =
            LoadLibraryExW(L"xinput9_1_0.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    }
    if (controllers->library != NULL && entry == NULL) {
        entry = (void (*)(void))GetProcAddress(controllers->library, "XInputGetState");
    }
    controllers->get_state = (xinput_get_state_fn)entry;
}

pc_status pc_controllers_open(pc_controllers **out_controllers)
{
    if (out_controllers == NULL) {
        return PC_ERR_INVALID_ARG;
    }
    *out_controllers = pc_internal_alloc(sizeof(**out_controllers));
    if (*out_controllers == NULL) {
        return PC_ERR_OUT_OF_MEMORY;
    }
    load_xinput(*out_controllers);
    return PC_OK;
}

static void push_event(event_list *list, uint32_t controller, uint32_t type, uint32_t button)
{
    list->events[list->count++] = (pc_controller_event){controller, type, button};
}

static void push_button_edges(event_list *list, uint32_t controller, uint32_t before,
                              uint32_t after)
{
    uint32_t changed = before ^ after;
    while (changed != 0) {
        uint32_t button = changed & (~changed + 1u); /* Lowest set bit. */
        bool pressed = (after & button) != 0;
        push_event(list, controller, pressed ? PC_CONTROLLER_PRESSED : PC_CONTROLLER_RELEASED,
                   button);
        changed &= changed - 1u;
    }
}

/* Radial deadzone, rescaled so that movement starts at zero just outside it. */
static void read_left_stick(const xinput_state *raw, pc_controller_state *state)
{
    float x = (float)raw->left_x;
    float y = (float)raw->left_y;
    float magnitude = sqrtf(x * x + y * y);
    state->left_x = 0.0f;
    state->left_y = 0.0f;
    if (magnitude <= STICK_DEADZONE) {
        return;
    }
    float clamped = magnitude > STICK_RANGE ? STICK_RANGE : magnitude;
    float scale = (clamped - STICK_DEADZONE) / (STICK_RANGE - STICK_DEADZONE) / magnitude;
    state->left_x = x * scale;
    state->left_y = y * scale;
}

static uint32_t with_hysteresis(uint32_t down, uint32_t button, float value, float press,
                                float release)
{
    float threshold = (down & button) != 0 ? release : press;
    return value >= threshold ? button : 0;
}

/* `down` is the previous physical state, which selects the press or release threshold. */
static uint32_t read_buttons(const xinput_state *raw, const pc_controller_state *state,
                             uint32_t down)
{
    uint32_t buttons = raw->buttons & XINPUT_BUTTON_MASK;
    buttons |= with_hysteresis(down, PC_BUTTON_LEFT_TRIGGER, raw->left_trigger, TRIGGER_PRESS,
                               TRIGGER_RELEASE);
    buttons |= with_hysteresis(down, PC_BUTTON_RIGHT_TRIGGER, raw->right_trigger, TRIGGER_PRESS,
                               TRIGGER_RELEASE);
    buttons |= with_hysteresis(down, PC_BUTTON_STICK_UP, state->left_y, STICK_PRESS,
                               STICK_RELEASE);
    buttons |= with_hysteresis(down, PC_BUTTON_STICK_DOWN, -state->left_y, STICK_PRESS,
                               STICK_RELEASE);
    buttons |= with_hysteresis(down, PC_BUTTON_STICK_LEFT, -state->left_x, STICK_PRESS,
                               STICK_RELEASE);
    buttons |= with_hysteresis(down, PC_BUTTON_STICK_RIGHT, state->left_x, STICK_PRESS,
                               STICK_RELEASE);
    return buttons;
}

static void poll_slot(pc_controllers *controllers, uint32_t index, ULONGLONG now,
                      event_list *list)
{
    controller_slot *slot = &controllers->slots[index];
    if (!slot->state.connected && now < slot->next_probe) {
        return;
    }

    xinput_state raw = {0};
    if (controllers->get_state(index, &raw) != ERROR_SUCCESS) {
        if (slot->state.connected) {
            push_button_edges(list, index, slot->state.held, 0);
            push_event(list, index, PC_CONTROLLER_DISCONNECTED, 0);
        }
        *slot = (controller_slot){0};
        slot->next_probe = now + PROBE_INTERVAL_MS + index * PROBE_STAGGER_MS;
        return;
    }

    uint32_t held_before = slot->state.held;
    read_left_stick(&raw, &slot->state);
    uint32_t down = read_buttons(&raw, &slot->state, held_before | slot->ignored);
    if (!slot->state.connected) {
        slot->state.connected = true;
        slot->ignored = down;
        push_event(list, index, PC_CONTROLLER_CONNECTED, 0);
    }
    slot->ignored &= down;
    slot->state.held = down & ~slot->ignored;
    push_button_edges(list, index, held_before, slot->state.held);
}

pc_status pc_controllers_poll(pc_controllers *controllers, pc_controller_event *events,
                              size_t capacity, size_t *event_count)
{
    if (event_count == NULL) {
        return PC_ERR_INVALID_ARG;
    }
    *event_count = 0;
    if (controllers == NULL || events == NULL || capacity < PC_CONTROLLER_MAX_EVENTS) {
        return PC_ERR_INVALID_ARG;
    }
    if (controllers->get_state == NULL) {
        return PC_OK;
    }

    event_list list = {events, 0};
    ULONGLONG now = GetTickCount64();
    for (uint32_t i = 0; i < PC_CONTROLLER_COUNT; i++) {
        poll_slot(controllers, i, now, &list);
    }
    *event_count = list.count;
    return PC_OK;
}

pc_status pc_controllers_get_state(const pc_controllers *controllers, uint32_t controller,
                                   pc_controller_state *state)
{
    if (controllers == NULL || state == NULL || controller >= PC_CONTROLLER_COUNT) {
        return PC_ERR_INVALID_ARG;
    }
    *state = controllers->slots[controller].state;
    return PC_OK;
}

bool pc_controllers_have_guide(const pc_controllers *controllers)
{
    return controllers != NULL && controllers->has_guide;
}

void pc_controllers_close(pc_controllers *controllers)
{
    if (controllers == NULL) {
        return;
    }
    if (controllers->library != NULL) {
        FreeLibrary(controllers->library);
    }
    pc_free(controllers);
}
