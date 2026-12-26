/* C shim exposing Wayland inline request wrappers to Zig. */
#include <wayland-client.h>
#include "xdg-shell-client-protocol.h"
#include "wlr-layer-shell-unstable-v1-client-protocol.h"

#define PROXY(p) ((struct wl_proxy *)(p))

void *azg_registry_bind(struct wl_registry *r, uint32_t name, const struct wl_interface *iface, uint32_t version) {
    return wl_registry_bind(r, name, iface, version);
}
int azg_add_listener(void *proxy, const void *listener, void *data) {
    return wl_proxy_add_listener(PROXY(proxy), (void (**)(void))listener, data);
}
void azg_proxy_destroy(void *proxy) { wl_proxy_destroy(PROXY(proxy)); }

const struct wl_interface *azg_iface_compositor(void) { return &wl_compositor_interface; }
const struct wl_interface *azg_iface_shm(void) { return &wl_shm_interface; }
const struct wl_interface *azg_iface_seat(void) { return &wl_seat_interface; }
const struct wl_interface *azg_iface_output(void) { return &wl_output_interface; }
const struct wl_interface *azg_iface_xdg_wm_base(void) { return &xdg_wm_base_interface; }
const struct wl_interface *azg_iface_layer_shell(void) { return &zwlr_layer_shell_v1_interface; }

struct wl_surface *azg_compositor_create_surface(struct wl_compositor *c) { return wl_compositor_create_surface(c); }
void azg_surface_attach(struct wl_surface *s, struct wl_buffer *b) { wl_surface_attach(s, b, 0, 0); }
void azg_surface_damage(struct wl_surface *s, int32_t w, int32_t h) { wl_surface_damage_buffer(s, 0, 0, w, h); }
void azg_surface_commit(struct wl_surface *s) { wl_surface_commit(s); }
void azg_surface_destroy(struct wl_surface *s) { wl_surface_destroy(s); }

struct wl_shm_pool *azg_shm_create_pool(struct wl_shm *shm, int fd, int32_t size) { return wl_shm_create_pool(shm, fd, size); }
struct wl_buffer *azg_shm_pool_create_buffer(struct wl_shm_pool *p, int32_t off, int32_t w, int32_t h, int32_t stride) {
    return wl_shm_pool_create_buffer(p, off, w, h, stride, WL_SHM_FORMAT_XRGB8888);
}
void azg_shm_pool_destroy(struct wl_shm_pool *p) { wl_shm_pool_destroy(p); }
void azg_buffer_destroy(struct wl_buffer *b) { wl_buffer_destroy(b); }

struct wl_seat *azg_registry_bind_seat(struct wl_registry *r, uint32_t name, uint32_t v) { return wl_registry_bind(r, name, &wl_seat_interface, v); }
struct wl_keyboard *azg_seat_get_keyboard(struct wl_seat *s) { return wl_seat_get_keyboard(s); }
struct wl_pointer *azg_seat_get_pointer(struct wl_seat *s) { return wl_seat_get_pointer(s); }
void azg_keyboard_release(struct wl_keyboard *k) { wl_keyboard_release(k); }
void azg_pointer_release(struct wl_pointer *p) { wl_pointer_release(p); }
void azg_pointer_set_cursor(struct wl_pointer *p, uint32_t serial) { wl_pointer_set_cursor(p, serial, NULL, 0, 0); }

/* xdg-shell */
struct xdg_surface *azg_xdg_get_xdg_surface(struct xdg_wm_base *b, struct wl_surface *s) { return xdg_wm_base_get_xdg_surface(b, s); }
struct xdg_toplevel *azg_xdg_surface_get_toplevel(struct xdg_surface *s) { return xdg_surface_get_toplevel(s); }
void azg_xdg_surface_ack_configure(struct xdg_surface *s, uint32_t serial) { xdg_surface_ack_configure(s, serial); }
void azg_xdg_wm_base_pong(struct xdg_wm_base *b, uint32_t serial) { xdg_wm_base_pong(b, serial); }
void azg_xdg_toplevel_set_title(struct xdg_toplevel *t, const char *title) { xdg_toplevel_set_title(t, title); }
void azg_xdg_toplevel_set_app_id(struct xdg_toplevel *t, const char *id) { xdg_toplevel_set_app_id(t, id); }
void azg_xdg_toplevel_set_fullscreen(struct xdg_toplevel *t) { xdg_toplevel_set_fullscreen(t, NULL); }
void azg_xdg_toplevel_destroy(struct xdg_toplevel *t) { xdg_toplevel_destroy(t); }
void azg_xdg_surface_destroy(struct xdg_surface *s) { xdg_surface_destroy(s); }

/* layer shell */
struct zwlr_layer_surface_v1 *azg_layer_get_surface(struct zwlr_layer_shell_v1 *ls, struct wl_surface *s) {
    return zwlr_layer_shell_v1_get_layer_surface(ls, s, NULL, ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, "azg");
}
void azg_layer_surface_setup(struct zwlr_layer_surface_v1 *ls) {
    zwlr_layer_surface_v1_set_size(ls, 0, 0);
    zwlr_layer_surface_v1_set_anchor(ls, ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM |
        ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT | ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT);
    zwlr_layer_surface_v1_set_exclusive_zone(ls, -1);
    zwlr_layer_surface_v1_set_keyboard_interactivity(ls, ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE);
}
void azg_layer_surface_ack_configure(struct zwlr_layer_surface_v1 *ls, uint32_t serial) { zwlr_layer_surface_v1_ack_configure(ls, serial); }
void azg_layer_surface_destroy(struct zwlr_layer_surface_v1 *ls) { zwlr_layer_surface_v1_destroy(ls); }
void *azg_display_get_registry(struct wl_display *d) { return wl_display_get_registry(d); }
