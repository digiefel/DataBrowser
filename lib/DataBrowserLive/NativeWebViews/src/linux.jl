# The window on Linux: a GTK 3 window with WebKitGTK's web view, from the libraries that the
# system's package manager installs (the package libwebkit2gtk-4.1-0 on Debian and Ubuntu).

const LIBGTK = "libgtk-3.so.0"
const LIBGOBJECT = "libgobject-2.0.so.0"
const LIBGLIB = "libglib-2.0.so.0"
const LIBGIO = "libgio-2.0.so.0"
const LIBWEBKIT = "libwebkit2gtk-4.1.so.0"
const LIBJSC = "libjavascriptcoregtk-4.1.so.0"
const LIBSOUP = "libsoup-3.0.so.0"
const LIBCAIRO = "libcairo.so.2"

"""A GTK or GLib object: a pointer."""
const GObject = Ptr{Cvoid}

# The windows that are open, by number, each with the web view in it and what it shows.
# Only the main thread uses them.
struct NativeWindow
    window::GObject
    webview::GObject
    options::Options
end
const WINDOWS = Dict{Int,NativeWindow}()

"""
    connect_signal(instance::GObject, signal::String, handler::Ptr{Cvoid}, data::Ptr{Cvoid})

Call `handler`, a C function pointer made with `@cfunction`, with `data` when `instance` emits `signal`.
"""
function connect_signal(instance::GObject, signal::String, handler::Ptr{Cvoid}, data::Ptr{Cvoid})
    ccall((:g_signal_connect_data, LIBGOBJECT), Culong,
          (GObject, Cstring, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Cint),
          instance, signal, handler, data, C_NULL, 0)
    return nothing
end

"""
    quit_application()

End GTK's event loop, so that [`event_loop`](@ref) returns.
"""
quit_application() = ccall((:gtk_main_quit, LIBGTK), Cvoid, ())

# The callbacks of GTK pass the number of their window as the pointer `data`.
function window_destroyed(widget::GObject, data::Ptr{Cvoid})::Cvoid
    window = Int(UInt(data))
    delete!(WINDOWS, window)
    window_closed(window)
    return nothing
end

function received_script_message(manager::GObject, result::GObject, data::Ptr{Cvoid})::Cvoid
    value = ccall((:webkit_javascript_result_get_js_value, LIBWEBKIT), GObject, (GObject,), result)
    text = ccall((:jsc_value_to_string, LIBJSC), Ptr{UInt8}, (GObject,), value)
    message = unsafe_string(text)
    ccall((:g_free, LIBGLIB), Cvoid, (Ptr{UInt8},), text)
    received_message(Int(UInt(data)), message)
    return nothing
end

# What the web view `webview` shows, or `nothing` for a window that has closed.
function page_options(webview::GObject)::Union{Options, Nothing}
    for native in values(WINDOWS)
        native.webview == webview && return native.options
    end
    return nothing
end

# Answer a request of a web view for a file of its page.
function received_scheme_request(request::GObject, data::Ptr{Cvoid})::Cvoid
    path = unsafe_string(ccall((:webkit_uri_scheme_request_get_path, LIBWEBKIT), Cstring, (GObject,), request))
    webview = ccall((:webkit_uri_scheme_request_get_web_view, LIBWEBKIT), GObject, (GObject,), request)
    options = page_options(webview)
    file = options === nothing ? nothing : served_file(options, path)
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
    # A sandboxed frame, such as the frame of a mod of DataBrowserLive, has no origin, and loads a
    # module or fetches a file only from an address that allows every origin.
    ccall((:soup_message_headers_append, LIBSOUP), Cvoid, (Ptr{Cvoid}, Cstring, Cstring), headers, "Access-Control-Allow-Origin", "*")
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
    open_native_window(window::Int, options::Options)

Open the window numbered `window`, with a web view that shows the page of `options`.
"""
function open_native_window(window::Int, options::Options)
    data = Ptr{Cvoid}(UInt(window))
    manager = ccall((:webkit_user_content_manager_new, LIBWEBKIT), GObject, ())
    # Frames 1 is the top frame only; time 0 is the start of the document.
    source = page_script(window, options, WEBKIT_POST)
    script = ccall((:webkit_user_script_new, LIBWEBKIT), GObject, (Cstring, Cint, Cint, Ptr{Cvoid}, Ptr{Cvoid}),
                   source, 1, 0, C_NULL, C_NULL)
    ccall((:webkit_user_content_manager_add_script, LIBWEBKIT), Cvoid, (GObject, GObject), manager, script)
    ccall((:webkit_user_script_unref, LIBWEBKIT), Cvoid, (GObject,), script)
    ccall((:webkit_user_content_manager_register_script_message_handler, LIBWEBKIT), Cint, (GObject, Cstring),
          manager, MESSAGE_HANDLER_NAME)
    connect_signal(manager, "script-message-received::" * MESSAGE_HANDLER_NAME,
                   @cfunction(received_script_message, Cvoid, (GObject, GObject, Ptr{Cvoid})), data)

    webview = ccall((:webkit_web_view_new_with_user_content_manager, LIBWEBKIT), GObject, (GObject,), manager)
    settings = ccall((:webkit_web_view_get_settings, LIBWEBKIT), GObject, (GObject,), webview)
    # Web Inspector, opened from the context menu.
    ccall((:webkit_settings_set_enable_developer_extras, LIBWEBKIT), Cvoid, (GObject, Cint), settings, 1)
    enable_feature(settings, "WebGPUEnabled")

    # GTK draws an offscreen window into memory.
    native = options.hidden ? ccall((:gtk_offscreen_window_new, LIBGTK), GObject, ()) : ccall((:gtk_window_new, LIBGTK), GObject, (Cint,), 0)
    ccall((:gtk_window_set_title, LIBGTK), Cvoid, (GObject, Cstring), native, options.title)
    ccall((:gtk_window_set_default_size, LIBGTK), Cvoid, (GObject, Cint, Cint),
          native, round(Cint, options.width), round(Cint, options.height))
    connect_signal(native, "destroy", @cfunction(window_destroyed, Cvoid, (GObject, Ptr{Cvoid})), data)
    ccall((:gtk_container_add, LIBGTK), Cvoid, (GObject, GObject), native, webview)
    WINDOWS[window] = NativeWindow(native, webview, options)

    url = isempty(options.folder) ? options.url : SCHEME * "://localhost/index.html"
    ccall((:webkit_web_view_load_uri, LIBWEBKIT), Cvoid, (GObject, Cstring), webview, url)
    ccall((:gtk_widget_show_all, LIBGTK), Cvoid, (GObject,), native)
    return nothing
end

"""
    close_native_window(window::Int)

Close the window numbered `window`, if it is open.
"""
function close_native_window(window::Int)
    native = get(WINDOWS, window, nothing)
    native === nothing || ccall((:gtk_widget_destroy, LIBGTK), Cvoid, (GObject,), native.window)
    return nothing
end

# The part of the page that each picture shows, by the number of the picture. Only the main thread uses it.
const AREAS = Dict{Int,Area}()

# Cairo gives the PNG file in pieces; `data` points to the vector that takes them. 0 says that it went well.
function write_png(data::Ptr{Cvoid}, piece::Ptr{UInt8}, count::Cuint)::Cint
    bytes = unsafe_pointer_to_objref(data)::Vector{UInt8}
    append!(bytes, unsafe_wrap(Vector{UInt8}, piece, Int(count)))
    return 0
end

function took_snapshot(webview::GObject, result::GObject, data::Ptr{Cvoid})::Cvoid
    picture = Int(UInt(data))
    area = pop!(AREAS, picture)
    surface = ccall((:webkit_web_view_get_snapshot_finish, LIBWEBKIT), Ptr{Cvoid}, (GObject, GObject, Ptr{Cvoid}), webview, result, C_NULL)
    bytes = UInt8[]
    if surface != C_NULL
        part = ccall((:cairo_surface_create_for_rectangle, LIBCAIRO), Ptr{Cvoid}, (Ptr{Cvoid}, Cdouble, Cdouble, Cdouble, Cdouble),
                     surface, area.x, area.y, area.width, area.height)
        GC.@preserve bytes ccall((:cairo_surface_write_to_png_stream, LIBCAIRO), Cint, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
                                 part, @cfunction(write_png, Cint, (Ptr{Cvoid}, Ptr{UInt8}, Cuint)), pointer_from_objref(bytes))
        ccall((:cairo_surface_destroy, LIBCAIRO), Cvoid, (Ptr{Cvoid},), part)
        ccall((:cairo_surface_destroy, LIBCAIRO), Cvoid, (Ptr{Cvoid},), surface)
    end
    picture_taken(picture, bytes)
    return nothing
end

"""
    take_native_picture(window::Int, picture::Int, area::Area)

Ask WebKit for a picture of the page in the window numbered `window`, which `took_snapshot` receives.
"""
function take_native_picture(window::Int, picture::Int, area::Area)
    AREAS[picture] = area
    # Region 0 is the visible part of the page, and 0 are no options.
    ccall((:webkit_web_view_get_snapshot, LIBWEBKIT), Cvoid, (GObject, Cint, Cint, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
          WINDOWS[window].webview, 0, 0, C_NULL,
          @cfunction(took_snapshot, Cvoid, (GObject, GObject, Ptr{Cvoid})), Ptr{Cvoid}(UInt(picture)))
    return nothing
end

# Run the requests of the tasks; GLib calls it on the main thread. Returning 0 removes it from the
# loop until the next request adds it again.
function idle_run_commands(data::Ptr{Cvoid})::Cint
    run_commands()
    return 0
end

"""
    wake_main_thread()

Make GTK's event loop run the requests of the tasks. `g_idle_add` may be called from any thread.
"""
function wake_main_thread()
    ccall((:g_idle_add, LIBGLIB), Cuint, (Ptr{Cvoid}, Ptr{Cvoid}),
          @cfunction(idle_run_commands, Cint, (Ptr{Cvoid},)), C_NULL)
    return nothing
end

"""
    start_application(name::String) -> Bool

Connect to the display, give the program the name `name`, which the desktop shows for its
windows, and serve the files of pages at `nativewebviews://` for every web view. Return `false` when
there is no display.
"""
function start_application(name::String)::Bool
    # WebKitGTK prints that it takes over signal 10, which Julia uses only to print a profile on
    # request; this program never asks for one.
    if ccall((:gtk_init_check, LIBGTK), Cint, (Ptr{Cvoid}, Ptr{Cvoid}), C_NULL, C_NULL) == 0
        print_line(2, "Failed to open a display: NativeWebViews needs a graphical session.")
        return false
    end
    ccall((:g_set_application_name, LIBGLIB), Cvoid, (Cstring,), name)
    context = ccall((:webkit_web_context_get_default, LIBWEBKIT), GObject, ())
    ccall((:webkit_web_context_register_uri_scheme, LIBWEBKIT), Cvoid,
          (GObject, Cstring, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
          context, SCHEME, @cfunction(received_scheme_request, Cvoid, (GObject, Ptr{Cvoid})), C_NULL, C_NULL)
    # A secure scheme gives the page WebGPU and the other features of secure pages.
    security = ccall((:webkit_web_context_get_security_manager, LIBWEBKIT), GObject, (GObject,), context)
    ccall((:webkit_security_manager_register_uri_scheme_as_secure, LIBWEBKIT), Cvoid, (GObject, Cstring), security, SCHEME)
    ccall((:webkit_security_manager_register_uri_scheme_as_cors_enabled, LIBWEBKIT), Cvoid, (GObject, Cstring), security, SCHEME)
    return true
end

"""
    event_loop()

Run GTK's event loop on the main thread until [`quit_application`](@ref). While GTK waits for
events, the thread is marked safe for garbage collection, so that the collector need not wait for
it.
"""
event_loop() = @ccall gc_safe=true LIBGTK.gtk_main()::Cvoid
