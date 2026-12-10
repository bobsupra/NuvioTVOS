#include <stddef.h>

extern void *mpv_abort_async_command;
extern void *mpv_client_api_version;
extern void *mpv_client_id;
extern void *mpv_client_name;
extern void *mpv_command;
extern void *mpv_command_async;
extern void *mpv_command_node;
extern void *mpv_command_node_async;
extern void *mpv_command_ret;
extern void *mpv_command_string;
extern void *mpv_create;
extern void *mpv_create_client;
extern void *mpv_create_weak_client;
extern void *mpv_del_property;
extern void *mpv_destroy;
extern void *mpv_error_string;
extern void *mpv_event_name;
extern void *mpv_event_to_node;
extern void *mpv_free;
extern void *mpv_free_node_contents;
extern void *mpv_get_property;
extern void *mpv_get_property_async;
extern void *mpv_get_property_osd_string;
extern void *mpv_get_property_string;
extern void *mpv_get_time_ns;
extern void *mpv_get_time_us;
extern void *mpv_get_wakeup_pipe;
extern void *mpv_hook_add;
extern void *mpv_hook_continue;
extern void *mpv_initialize;
extern void *mpv_load_config_file;
extern void *mpv_observe_property;
extern void *mpv_render_context_create;
extern void *mpv_render_context_free;
extern void *mpv_render_context_get_info;
extern void *mpv_render_context_render;
extern void *mpv_render_context_report_swap;
extern void *mpv_render_context_set_parameter;
extern void *mpv_render_context_set_update_callback;
extern void *mpv_render_context_update;
extern void *mpv_request_event;
extern void *mpv_request_log_messages;
extern void *mpv_set_option;
extern void *mpv_set_option_string;
extern void *mpv_set_property;
extern void *mpv_set_property_async;
extern void *mpv_set_property_string;
extern void *mpv_set_wakeup_callback;
extern void *mpv_stream_cb_add_ro;
extern void *mpv_terminate_destroy;
extern void *mpv_unobserve_property;
extern void *mpv_wait_async_requests;
extern void *mpv_wait_event;
extern void *mpv_wakeup;

__attribute__((used, visibility("default")))
const void * const _mpvkit_retained_exports[] = {
    &mpv_abort_async_command,
    &mpv_client_api_version,
    &mpv_client_id,
    &mpv_client_name,
    &mpv_command,
    &mpv_command_async,
    &mpv_command_node,
    &mpv_command_node_async,
    &mpv_command_ret,
    &mpv_command_string,
    &mpv_create,
    &mpv_create_client,
    &mpv_create_weak_client,
    &mpv_del_property,
    &mpv_destroy,
    &mpv_error_string,
    &mpv_event_name,
    &mpv_event_to_node,
    &mpv_free,
    &mpv_free_node_contents,
    &mpv_get_property,
    &mpv_get_property_async,
    &mpv_get_property_osd_string,
    &mpv_get_property_string,
    &mpv_get_time_ns,
    &mpv_get_time_us,
    &mpv_get_wakeup_pipe,
    &mpv_hook_add,
    &mpv_hook_continue,
    &mpv_initialize,
    &mpv_load_config_file,
    &mpv_observe_property,
    &mpv_render_context_create,
    &mpv_render_context_free,
    &mpv_render_context_get_info,
    &mpv_render_context_render,
    &mpv_render_context_report_swap,
    &mpv_render_context_set_parameter,
    &mpv_render_context_set_update_callback,
    &mpv_render_context_update,
    &mpv_request_event,
    &mpv_request_log_messages,
    &mpv_set_option,
    &mpv_set_option_string,
    &mpv_set_property,
    &mpv_set_property_async,
    &mpv_set_property_string,
    &mpv_set_wakeup_callback,
    &mpv_stream_cb_add_ro,
    &mpv_terminate_destroy,
    &mpv_unobserve_property,
    &mpv_wait_async_requests,
    &mpv_wait_event,
    &mpv_wakeup,
};
