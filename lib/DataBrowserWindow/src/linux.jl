# The window on Linux: a GTK 3 window with WebKitGTK's web view, from the libraries that the
# system's package manager installs (the package libwebkit2gtk-4.1-0 on Debian and Ubuntu).

const LIBGTK = "libgtk-3.so.0"
const LIBGOBJECT = "libgobject-2.0.so.0"
const LIBGLIB = "libglib-2.0.so.0"
const LIBGIO = "libgio-2.0.so.0"
const LIBWEBKIT = "libwebkit2gtk-4.1.so.0"
const LIBJSC = "libjavascriptcoregtk-4.1.so.0"
const LIBSOUP = "libsoup-3.0.so.0"

"""A GTK or GLib object: a pointer."""
const GObject = Ptr{Cvoid}

const OPTIONS = Ref{Options}()

"""
    connect_signal(instance::GObject, signal::String, handler::Ptr{Cvoid})

Call `handler`, a C function pointer made with `@cfunction`, when `instance` emits `signal`.
"""
function connect_signal(instance::GObject, signal::String, handler::Ptr{Cvoid})
    ccall((:g_signal_connect_data, LIBGOBJECT), Culong,
          (GObject, Cstring, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Cint),
          instance, signal, handler, C_NULL, C_NULL, 0)
    return nothing
end

"""
    quit_application()

End GTK's event loop, so that [`run_application`](@ref) returns.
"""
quit_application() = ccall((:gtk_main_quit, LIBGTK), Cvoid, ())

window_destroyed(widget::GObject, data::Ptr{Cvoid})::Cvoid = quit_application()

function received_script_message(manager::GObject, result::GObject, data::Ptr{Cvoid})::Cvoid
    value = ccall((:webkit_javascript_result_get_js_value, LIBWEBKIT), GObject, (GObject,), result)
    text = ccall((:jsc_value_to_string, LIBJSC), Ptr{UInt8}, (GObject,), value)
    message = unsafe_string(text)
    ccall((:g_free, LIBGLIB), Cvoid, (Ptr{UInt8},), text)
    received_message(message)
    return nothing
end

# Answer a request of the web view for a file of the page.
function received_scheme_request(request::GObject, data::Ptr{Cvoid})::Cvoid
    path = unsafe_string(ccall((:webkit_uri_scheme_request_get_path, LIBWEBKIT), Cstring, (GObject,), request))
    file = page_file(OPTIONS[].folder, path)
    status, bytes, type = file === nothing ? (404, UInt8[], "text/plain") : (200, read(file), mime_type(file))
    # The stream takes a copy of the bytes, made with GLib's allocator, and frees it with g_free.
    copy = ccall((:g_memdup2, LIBGLIB), Ptr{UInt8}, (Ptr{UInt8}, Csize_t), bytes, length(bytes))
    free = cglobal((:g_free, LIBGLIB))
    stream = ccall((:g_memory_input_stream_new_from_data, LIBGIO), GObject,
                   (Ptr{UInt8}, Cssize_t, Ptr{Cvoid}), copy, length(bytes), free)
    response = ccall((:webkit_uri_scheme_response_new, LIBWEBKIT), GObject, (GObject, Int64), stream, length(bytes))
    ccall((:webkit_uri_scheme_response_set_status, LIBWEBKIT), Cvoid, (GObject, Cuint, Ptr{Cvoid}),
          response, status, C_NULL)
    ccall((:webkit_uri_scheme_response_set_content_type, LIBWEBKIT), Cvoid, (GObject, Cstring), response, type)
    # WebAssembly compiles while it downloads only if the header says so; the content type above is
    # not enough. Kind 1 is response headers, and the response takes them over.
    headers = ccall((:soup_message_headers_new, LIBSOUP), Ptr{Cvoid}, (Cint,), 1)
    ccall((:soup_message_headers_append, LIBSOUP), Cvoid, (Ptr{Cvoid}, Cstring, Cstring), headers, "Content-Type", type)
    ccall((:webkit_uri_scheme_response_set_http_headers, LIBWEBKIT), Cvoid, (GObject, Ptr{Cvoid}), response, headers)
    ccall((:webkit_uri_scheme_request_finish_with_response, LIBWEBKIT), Cvoid, (GObject, GObject), request, response)
    ccall((:g_object_unref, LIBGOBJECT), Cvoid, (GObject,), response)
    ccall((:g_object_unref, LIBGOBJECT), Cvoid, (GObject,), stream)
    return nothing
end

"""
    enable_feature(settings::GObject, identifier::String)

Turn on one of WebKitGTK's features that are off by default, such as `"WebGPUEnabled"`, if this
version of WebKitGTK has it.
"""
function enable_feature(settings::GObject, identifier::String)
    features = ccall((:webkit_settings_get_all_features, LIBWEBKIT), GObject, ())
    for i in 0:(ccall((:webkit_feature_list_get_length, LIBWEBKIT), Csize_t, (GObject,), features) - 1)
        feature = ccall((:webkit_feature_list_get, LIBWEBKIT), GObject, (GObject, Csize_t), features, i)
        name = unsafe_string(ccall((:webkit_feature_get_identifier, LIBWEBKIT), Cstring, (GObject,), feature))
        if name == identifier
            ccall((:webkit_settings_set_feature_enabled, LIBWEBKIT), Cvoid, (GObject, GObject, Cint), settings, feature, 1)
        end
    end
    ccall((:webkit_feature_list_unref, LIBWEBKIT), Cvoid, (GObject,), features)
    return nothing
end

"""
    open_window(options::Options) -> GObject

Open a window with a web view that shows the page of `options`, and return the `GtkWindow`.
"""
function open_window(options::Options)::GObject
    context = ccall((:webkit_web_context_get_default, LIBWEBKIT), GObject, ())
    if !isempty(options.folder)
        ccall((:webkit_web_context_register_uri_scheme, LIBWEBKIT), Cvoid,
              (GObject, Cstring, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
              context, SCHEME, @cfunction(received_scheme_request, Cvoid, (GObject, Ptr{Cvoid})), C_NULL, C_NULL)
        # A secure scheme gives the page WebGPU and the other features of secure pages.
        security = ccall((:webkit_web_context_get_security_manager, LIBWEBKIT), GObject, (GObject,), context)
        ccall((:webkit_security_manager_register_uri_scheme_as_secure, LIBWEBKIT), Cvoid, (GObject, Cstring), security, SCHEME)
    end
    manager = ccall((:webkit_user_content_manager_new, LIBWEBKIT), GObject, ())
    # Frames 1 is the top frame only; time 0 is the start of the document.
    source = page_script(options, WEBKIT_POST)
    script = ccall((:webkit_user_script_new, LIBWEBKIT), GObject, (Cstring, Cint, Cint, Ptr{Cvoid}, Ptr{Cvoid}),
                   source, 1, 0, C_NULL, C_NULL)
    ccall((:webkit_user_content_manager_add_script, LIBWEBKIT), Cvoid, (GObject, GObject), manager, script)
    ccall((:webkit_user_script_unref, LIBWEBKIT), Cvoid, (GObject,), script)
    ccall((:webkit_user_content_manager_register_script_message_handler, LIBWEBKIT), Cint, (GObject, Cstring),
          manager, MESSAGE_HANDLER_NAME)
    connect_signal(manager, "script-message-received::" * MESSAGE_HANDLER_NAME,
                   @cfunction(received_script_message, Cvoid, (GObject, GObject, Ptr{Cvoid})))

    webview = ccall((:webkit_web_view_new_with_user_content_manager, LIBWEBKIT), GObject, (GObject,), manager)
    settings = ccall((:webkit_web_view_get_settings, LIBWEBKIT), GObject, (GObject,), webview)
    # Web Inspector, opened from the context menu.
    ccall((:webkit_settings_set_enable_developer_extras, LIBWEBKIT), Cvoid, (GObject, Cint), settings, 1)
    enable_feature(settings, "WebGPUEnabled")

    window = ccall((:gtk_window_new, LIBGTK), GObject, (Cint,), 0)
    ccall((:gtk_window_set_title, LIBGTK), Cvoid, (GObject, Cstring), window, options.title)
    ccall((:gtk_window_set_default_size, LIBGTK), Cvoid, (GObject, Cint, Cint),
          window, round(Cint, options.width), round(Cint, options.height))
    connect_signal(window, "destroy", @cfunction(window_destroyed, Cvoid, (GObject, Ptr{Cvoid})))
    ccall((:gtk_container_add, LIBGTK), Cvoid, (GObject, GObject), window, webview)

    url = isempty(options.folder) ? options.url : SCHEME * "://localhost/index.html"
    ccall((:webkit_web_view_load_uri, LIBWEBKIT), Cvoid, (GObject, Cstring), webview, url)
    ccall((:gtk_widget_show_all, LIBGTK), Cvoid, (GObject,), window)
    return window
end

"""
    run_application(options::Options)

Open the window of `options` and run GTK's event loop on the main thread until the window closes or
the page sends `"quit"`.
"""
function run_application(options::Options)
    OPTIONS[] = options
    # WebKitGTK prints that it takes over signal 10, which Julia uses only to print a profile on
    # request; this program never asks for one.
    if ccall((:gtk_init_check, LIBGTK), Cint, (Ptr{Cvoid}, Ptr{Cvoid}), C_NULL, C_NULL) == 0
        println(Core.stderr, "Failed to open a display: DataBrowserWindow needs a graphical session.")
        return nothing
    end
    open_window(options)
    ccall((:gtk_main, LIBGTK), Cvoid, ())
    return nothing
end
