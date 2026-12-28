# The window on Windows: a Win32 window with WebView2, the web view of Microsoft Edge, which
# Windows 10 and 11 install and update by themselves.
#
# WebView2 is a set of COM objects. A COM object is a pointer to a table of function pointers, its
# *vtable*, whose first three entries are QueryInterface, AddRef and Release; a method call takes the
# entry at the method's position in the table, from Microsoft's WebView2.h, and passes the object as
# the first argument. The program also makes COM objects of its own, the handlers that WebView2 calls
# back when an object is ready or the page sends a message.

const HRESULT = Int32

"""The identifier of a COM interface, as Windows' `GUID`."""
struct GUID
    data1::UInt32
    data2::UInt16
    data3::UInt16
    data4::NTuple{8, UInt8}
end

"""A rectangle in pixels of the screen, as Windows' `RECT`."""
struct RECT
    left::Int32
    top::Int32
    right::Int32
    bottom::Int32
end

"""The description of a class of windows, as Windows' `WNDCLASSEXW`."""
struct WNDCLASSEXW
    size::UInt32
    style::UInt32
    procedure::Ptr{Cvoid}
    class_extra::Int32
    window_extra::Int32
    instance::Ptr{Cvoid}
    icon::Ptr{Cvoid}
    cursor::Ptr{Cvoid}
    background::Ptr{Cvoid}
    menu_name::Ptr{UInt16}
    class_name::Ptr{UInt16}
    small_icon::Ptr{Cvoid}
end

"""The host name at which WebView2 serves the files of the page."""
const HOST = "$SCHEME.localhost"

"""
    wide(text::String) -> Vector{UInt16}

`text` in UTF-16 with a closing zero, as Windows' functions take strings.
"""
wide(text::String) = push!(transcode(UInt16, text), 0x0000)

"""
    NativeWindow

A window that is open: its handle, the WebView2 controller of its web view once WebView2 has made it,
the page that it shows, and the COM objects through which WebView2 calls back for it. Only the main
thread uses them.
"""
mutable struct NativeWindow
    const handle::Ptr{Cvoid}
    controller::Ptr{Cvoid}
    const options::Options
    const controller_handler::Ptr{Cvoid}
    const message_handler::Ptr{Cvoid}
    const resource_handler::Ptr{Cvoid}
end
const WINDOWS = Dict{Int,NativeWindow}()

# The WebView2 environment, which every web view of the process shares. WebView2 makes it
# asynchronously; windows that open before it is ready get their web view when it is.
const ENVIRONMENT = Ref{Ptr{Cvoid}}(C_NULL)
const ENVIRONMENT_STARTED = Ref(false)
const LIBRARY = Ref("")
const INSTANCE = Ref{Ptr{Cvoid}}(C_NULL)
const CLASS_NAME = wide("NativeWebViews")
# A window that is never shown and only receives the requests of the tasks.
const MESSAGE_WINDOW = Ref{Ptr{Cvoid}}(C_NULL)
const WM_APP = 0x8000

"""
    from_wide(text::Ptr{UInt16}) -> String

The string at `text`, UTF-16 up to a closing zero.
"""
function from_wide(text::Ptr{UInt16})::String
    length = 0
    while unsafe_load(text, length + 1) != 0
        length += 1
    end
    return transcode(String, unsafe_wrap(Array, text, length))
end

"""
    method(object::Ptr{Cvoid}, position::Int) -> Ptr{Cvoid}

The function pointer at `position` of the vtable of the COM object `object`, counted from 0.
"""
method(object::Ptr{Cvoid}, position::Int) = unsafe_load(unsafe_load(Ptr{Ptr{Ptr{Cvoid}}}(object)), position + 1)

const IID_IUNKNOWN = GUID(0x00000000, 0x0000, 0x0000, (0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46))
const IID_ENVIRONMENT_COMPLETED = GUID(0x4E8A3389, 0xC9D8, 0x4BD2, (0xB6, 0xB5, 0x12, 0x4F, 0xEE, 0x6C, 0xC1, 0x4D))
const IID_CONTROLLER_COMPLETED = GUID(0x6C4819F3, 0xC9B7, 0x4260, (0x81, 0x27, 0xC9, 0xF5, 0xBD, 0xE7, 0xF6, 0x8C))
const IID_WEB_RESOURCE_REQUESTED = GUID(0xAB00B74C, 0x15F1, 0x4646, (0x80, 0xE8, 0xE7, 0x63, 0x41, 0xD2, 0x5D, 0x71))
const IID_WEB_MESSAGE_RECEIVED = GUID(0x57213F19, 0x00E6, 0x49FA, (0x8E, 0x07, 0x89, 0x8E, 0xA0, 0x1E, 0xCB, 0xD2))

const IID_DEVTOOLS_COMPLETED = GUID(0x5C4889F0, 0x5EF6, 0x4C5A, (0x95, 0x2C, 0xD8, 0xF1, 0xB9, 0x2D, 0x05, 0x74))

"""
A COM object of this program, in memory of its own outside Julia's: the address of its vtable, the
identifier of the one interface it has, the number of *references*, the holders that still use it,
and the function pointers of the vtable.
"""
struct ComObject
    vtable::Ptr{Ptr{Cvoid}}
    interface::GUID
    references::UInt32
    methods::NTuple{4, Ptr{Cvoid}}
end

# The three methods that every COM object has. WebView2 calls them on the main thread, as it does
# every handler, so the count needs no lock. An object gives itself for IUnknown and for its own
# interface, and refuses every other one with E_NOINTERFACE.
function query_interface(object::Ptr{ComObject}, interface::Ptr{GUID}, result::Ptr{Ptr{Cvoid}})::HRESULT
    asked = unsafe_load(interface)
    if asked == IID_IUNKNOWN || asked == unsafe_load(object).interface
        add_reference(object)
        unsafe_store!(result, Ptr{Cvoid}(object))
        return 0
    end
    unsafe_store!(result, C_NULL)
    return reinterpret(Int32, 0x80004002)
end

# The address of the count of references of `object`.
references(object::Ptr{ComObject}) = Ptr{UInt32}(object + fieldoffset(ComObject, 3))

function add_reference(object::Ptr{ComObject})::UInt32
    count = unsafe_load(references(object)) + UInt32(1)
    unsafe_store!(references(object), count)
    return count
end

# The last holder that releases an object frees its memory.
function release(object::Ptr{ComObject})::UInt32
    count = unsafe_load(references(object)) - UInt32(1)
    count == 0 ? Libc.free(object) : unsafe_store!(references(object), count)
    return count
end

"""
    com_object(interface::GUID, invoke::Ptr{Cvoid}) -> Ptr{Cvoid}

A COM object with the interface `interface`, which has one method beyond the first three,
`Invoke`, as every WebView2 handler has. The caller holds one reference to it, and gives it back with
[`release_object`](@ref).
"""
function com_object(interface::GUID, invoke::Ptr{Cvoid})::Ptr{Cvoid}
    object = Ptr{ComObject}(Libc.malloc(sizeof(ComObject)))
    methods = (@cfunction(query_interface, HRESULT, (Ptr{ComObject}, Ptr{GUID}, Ptr{Ptr{Cvoid}})),
               @cfunction(add_reference, UInt32, (Ptr{ComObject},)),
               @cfunction(release, UInt32, (Ptr{ComObject},)),
               invoke)
    unsafe_store!(object, ComObject(Ptr{Ptr{Cvoid}}(object + fieldoffset(ComObject, 4)), interface, 1, methods))
    return Ptr{Cvoid}(object)
end

"""
    release_object(object::Ptr{Cvoid}) -> UInt32

Give back one reference to the COM object `object`, of WebView2 or of this program, and return how
many are left.
"""
release_object(object::Ptr{Cvoid})::UInt32 = ccall(method(object, 2), UInt32, (Ptr{Cvoid},), object)

"""
    trace(text::String)

Print a step of the start of WebView2 on standard error, when the environment variable
`NATIVEWEBVIEWS_TRACE` is set.
"""
trace(text::String) = TRACE[] && print_line(2, "NativeWebViews: " * text)
const TRACE = Ref(false)

"""
    quit_application()

End the message loop, so that [`event_loop`](@ref) returns.
"""
quit_application() = ccall((:PostQuitMessage, "user32"), Cvoid, (Cint,), 0)

"""
    wake_main_thread()

Make the message loop run the requests of the tasks: post the message `WM_APP` to the window that
receives them. Any thread may post a message.
"""
function wake_main_thread()
    ccall((:PostMessageW, "user32"), Cint, (Ptr{Cvoid}, UInt32, UInt, Int), MESSAGE_WINDOW[], WM_APP, 0, 0)
    return nothing
end

# The number of the window whose handle is `handle`, or whose COM object for WebView2 is `handler`, or 0.
function window_of(handle::Ptr{Cvoid})::Int
    for (window, native) in WINDOWS
        handle in (native.handle, native.controller_handler, native.message_handler, native.resource_handler) && return window
    end
    return 0
end

# Fit the web view of `native` to the inside of its window.
function fit_webview(native::NativeWindow)
    native.controller == C_NULL && return nothing
    bounds = Ref(RECT(0, 0, 0, 0))
    ccall((:GetClientRect, "user32"), Cint, (Ptr{Cvoid}, Ref{RECT}), native.handle, bounds)
    ccall(method(native.controller, 6), HRESULT, (Ptr{Cvoid}, RECT), native.controller, bounds[])  # put_Bounds
    return nothing
end

function window_procedure(handle::Ptr{Cvoid}, message::UInt32, wparam::UInt, lparam::Int)::Int
    if message == WM_APP && handle == MESSAGE_WINDOW[]
        run_commands()
        return 0
    elseif message == 0x0005  # WM_SIZE
        window = window_of(handle)
        window == 0 || fit_webview(WINDOWS[window])
    elseif message == 0x0002  # WM_DESTROY
        window = window_of(handle)
        if window != 0
            native = pop!(WINDOWS, window)
            if native.controller != C_NULL
                ccall(method(native.controller, 24), HRESULT, (Ptr{Cvoid},), native.controller)  # Close
                release_object(native.controller)
            end
            foreach(release_object, (native.controller_handler, native.message_handler, native.resource_handler))
            window_closed(window)
        end
    end
    return ccall((:DefWindowProcW, "user32"), Int, (Ptr{Cvoid}, UInt32, UInt, Int), handle, message, wparam, lparam)
end

function received_web_message(handler::Ptr{Cvoid}, sender::Ptr{Cvoid}, arguments::Ptr{Cvoid})::HRESULT
    trace("received a message")
    window = window_of(handler)
    text = Ref{Ptr{UInt16}}(C_NULL)
    ccall(method(arguments, 5), HRESULT, (Ptr{Cvoid}, Ref{Ptr{UInt16}}), arguments, text)  # TryGetWebMessageAsString
    if text[] != C_NULL
        message = from_wide(text[])
        ccall((:CoTaskMemFree, "ole32"), Cvoid, (Ptr{UInt16},), text[])
        window == 0 || received_message(window, message)
    end
    return 0
end

"""
    request_path(uri::String) -> String

The path of an address of the page, such as `/assets/main.js` for
`https://nativewebviews.localhost/assets/main.js?v=1`, with its escapes such as `%20` decoded.
"""
function request_path(uri::String)::String
    rest = uri[length("https://" * HOST) + 1:end]
    stop = findfirst(c -> c == '?' || c == '#', rest)
    stop === nothing || (rest = rest[1:prevind(rest, stop)])
    bytes = UInt8[]
    i = 1
    raw = codeunits(rest)
    while i <= length(raw)
        if raw[i] == UInt8('%') && i + 2 <= length(raw)
            push!(bytes, parse(UInt8, String(raw[i+1:i+2]); base=16))
            i += 3
        else
            push!(bytes, raw[i])
            i += 1
        end
    end
    return String(bytes)
end

# Answer a request of the web view for a file of the page.
function requested_web_resource(handler::Ptr{Cvoid}, sender::Ptr{Cvoid}, arguments::Ptr{Cvoid})::HRESULT
    request = Ref{Ptr{Cvoid}}(C_NULL)
    ccall(method(arguments, 3), HRESULT, (Ptr{Cvoid}, Ref{Ptr{Cvoid}}), arguments, request)  # get_Request
    uri = Ref{Ptr{UInt16}}(C_NULL)
    ccall(method(request[], 3), HRESULT, (Ptr{Cvoid}, Ref{Ptr{UInt16}}), request[], uri)  # get_Uri
    address = from_wide(uri[])
    ccall((:CoTaskMemFree, "ole32"), Cvoid, (Ptr{UInt16},), uri[])
    release_object(request[])

    window = window_of(handler)
    file = window == 0 ? nothing : served_file(WINDOWS[window].options, request_path(address))
    status, bytes, type = file === nothing ? (404, UInt8[], "text/plain") : (200, read(file), mime_type(file))
    stream = ccall((:SHCreateMemStream, "shlwapi"), Ptr{Cvoid}, (Ptr{UInt8}, UInt32), bytes, length(bytes))
    response = Ref{Ptr{Cvoid}}(C_NULL)
    ccall(method(ENVIRONMENT[], 4), HRESULT,  # CreateWebResourceResponse
          (Ptr{Cvoid}, Ptr{Cvoid}, Cint, Ptr{UInt16}, Ptr{UInt16}, Ref{Ptr{Cvoid}}),
          ENVIRONMENT[], stream, status, wide(status == 200 ? "OK" : "Not Found"),
          wide("Content-Type: " * type * "\r\nCache-Control: no-store\r\nAccess-Control-Allow-Origin: *"), response)
    ccall(method(arguments, 5), HRESULT, (Ptr{Cvoid}, Ptr{Cvoid}), arguments, response[])  # put_Response
    release_object(response[])
    release_object(stream)
    return 0
end

function created_controller(handler::Ptr{Cvoid}, result::HRESULT, controller::Ptr{Cvoid})::HRESULT
    trace("created the controller: HRESULT " * string(result))
    if result != 0 || controller == C_NULL
        print_line(2, "Failed to create the WebView2 controller: HRESULT " * string(result))
        return 0
    end
    window = window_of(handler)
    if window == 0
        ## The window closed before its web view was ready.
        ccall(method(controller, 24), HRESULT, (Ptr{Cvoid},), controller)  # Close
        return 0
    end
    native = WINDOWS[window]
    ccall(method(controller, 1), UInt32, (Ptr{Cvoid},), controller)  # AddRef: the program keeps it
    native.controller = controller
    options = native.options
    webview = Ref{Ptr{Cvoid}}(C_NULL)
    ccall(method(controller, 25), HRESULT, (Ptr{Cvoid}, Ref{Ptr{Cvoid}}), controller, webview)  # get_CoreWebView2

    settings = Ref{Ptr{Cvoid}}(C_NULL)
    ccall(method(webview[], 3), HRESULT, (Ptr{Cvoid}, Ref{Ptr{Cvoid}}), webview[], settings)  # get_Settings
    ccall(method(settings[], 12), HRESULT, (Ptr{Cvoid}, Cint), settings[], 1)  # put_AreDevToolsEnabled
    ccall(method(settings[], 10), HRESULT, (Ptr{Cvoid}, Cint), settings[], 0)  # put_IsStatusBarEnabled

    ccall(method(webview[], 27), HRESULT, (Ptr{Cvoid}, Ptr{UInt16}, Ptr{Cvoid}),  # AddScriptToExecuteOnDocumentCreated
          webview[], wide(page_script(options, "window.chrome.webview.postMessage(text)")), C_NULL)
    token = Ref{Int64}(0)
    ccall(method(webview[], 34), HRESULT, (Ptr{Cvoid}, Ptr{Cvoid}, Ref{Int64}),  # add_WebMessageReceived
          webview[], native.message_handler, token)

    url = options.url
    if !isempty(options.folder)
        # Answer every request for an address of HOST with the files of the folder. The context 0
        # covers every kind of request: documents, scripts, fetches and the rest.
        ccall(method(webview[], 57), HRESULT, (Ptr{Cvoid}, Ptr{UInt16}, Cint),  # AddWebResourceRequestedFilter
              webview[], wide("https://" * HOST * "/*"), 0)
        ccall(method(webview[], 55), HRESULT, (Ptr{Cvoid}, Ptr{Cvoid}, Ref{Int64}),  # add_WebResourceRequested
              webview[], native.resource_handler, token)
        url = "https://" * HOST * "/index.html"
    end
    fit_webview(native)
    navigated = ccall(method(webview[], 5), HRESULT, (Ptr{Cvoid}, Ptr{UInt16}), webview[], wide(url))  # Navigate
    release_object(settings[])
    release_object(webview[])
    trace("navigated to " * url * ": HRESULT " * string(navigated))
    return 0
end

# Ask WebView2 for the web view of `native`; `created_controller` receives it.
function create_controller(native::NativeWindow)
    ccall(method(ENVIRONMENT[], 3), HRESULT, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),  # CreateCoreWebView2Controller
          ENVIRONMENT[], native.handle, native.controller_handler)
    return nothing
end

function created_environment(handler::Ptr{Cvoid}, result::HRESULT, environment::Ptr{Cvoid})::HRESULT
    trace("created the environment: HRESULT " * string(result))
    if result != 0 || environment == C_NULL
        print_line(2, "Failed to start WebView2: HRESULT " * string(result))
        return 0
    end
    ccall(method(environment, 1), UInt32, (Ptr{Cvoid},), environment)  # AddRef: the program keeps it
    ENVIRONMENT[] = environment
    for native in values(WINDOWS)
        create_controller(native)
    end
    return 0
end

# Start WebView2's environment, once for the process.
function start_environment()
    ENVIRONMENT_STARTED[] && return nothing
    ENVIRONMENT_STARTED[] = true
    # WebView2 keeps its profile, such as its cache, in this folder.
    data = joinpath(get(ENV, "LOCALAPPDATA", tempdir()), "NativeWebViews")
    handle = ccall((:LoadLibraryW, "kernel32"), Ptr{Cvoid}, (Ptr{UInt16},), wide(LIBRARY[]))
    create = ccall((:GetProcAddress, "kernel32"), Ptr{Cvoid}, (Ptr{Cvoid}, Cstring), handle,
                   "CreateWebViewEnvironmentWithOptionsInternal")
    trace("library handle " * string(UInt(handle)) * ", function " * string(UInt(create)))
    # Arguments: check for a running instance, runtime type 0 (installed), the profile folder, no
    # options, and the handler that receives the environment.
    handler = com_object(IID_ENVIRONMENT_COMPLETED, @cfunction(created_environment, HRESULT, (Ptr{Cvoid}, HRESULT, Ptr{Cvoid})))
    started = ccall(create, HRESULT, (Bool, Cint, Ptr{UInt16}, Ptr{Cvoid}, Ptr{Cvoid}), true, 0, wide(data), C_NULL, handler)
    release_object(handler)
    trace("started the environment: HRESULT " * string(started))
    return nothing
end

"""
    open_native_window(window::Int, options::Options)

Open the window numbered `window`, with a web view that shows the page of `options` once WebView2
has made it.
"""
function open_native_window(window::Int, options::Options)
    # A hidden window lies outside every screen, has no frame (WS_POPUP) and no button in the taskbar (WS_EX_TOOLWINDOW), and
    # never takes the keyboard (WS_EX_NOACTIVATE, SW_SHOWNOACTIVATE).
    hidden = options.hidden
    place = hidden ? Int32(-20000) : Int32(-2147483648)  # CW_USEDEFAULT
    handle = ccall((:CreateWindowExW, "user32"), Ptr{Cvoid},
                   (UInt32, Ptr{UInt16}, Ptr{UInt16}, UInt32, Int32, Int32, Int32, Int32,
                    Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
                   hidden ? 0x08000080 : 0x00000000, CLASS_NAME, wide(options.title), hidden ? 0x80000000 : 0x00CF0000, place, place,
                   round(Int32, options.width), round(Int32, options.height), C_NULL, C_NULL, INSTANCE[], C_NULL)
    # Each window has COM objects of its own, so that a callback of WebView2 finds its window.
    native = NativeWindow(handle, C_NULL, options,
        com_object(IID_CONTROLLER_COMPLETED, @cfunction(created_controller, HRESULT, (Ptr{Cvoid}, HRESULT, Ptr{Cvoid}))),
        com_object(IID_WEB_MESSAGE_RECEIVED, @cfunction(received_web_message, HRESULT, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}))),
        com_object(IID_WEB_RESOURCE_REQUESTED, @cfunction(requested_web_resource, HRESULT, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}))))
    WINDOWS[window] = native
    ccall((:ShowWindow, "user32"), Cint, (Ptr{Cvoid}, Cint), handle, hidden ? 4 : 5)
    ENVIRONMENT[] == C_NULL ? start_environment() : create_controller(native)
    return nothing
end

"""
    close_native_window(window::Int)

Close the window numbered `window`, if it is open.
"""
function close_native_window(window::Int)
    native = get(WINDOWS, window, nothing)
    native === nothing || ccall((:DestroyWindow, "user32"), Cint, (Ptr{Cvoid},), native.handle)
    return nothing
end

# The number of the picture that each COM object receives. Only the main thread uses it.
const SNAPSHOTS = Dict{Ptr{Cvoid},Int}()

# `answer` is the JSON text {"data":"<the PNG file in base64>"}.
function took_screenshot(handler::Ptr{Cvoid}, result::HRESULT, answer::Ptr{UInt16})::HRESULT
    trace("took a picture: HRESULT " * string(result))
    picture = pop!(SNAPSHOTS, handler, 0)
    parts = result == 0 && answer != C_NULL ? split(from_wide(answer), '"') : SubString{String}[]
    picture_taken(picture, length(parts) >= 4 ? from_base64(String(parts[4])) : UInt8[])
    return 0
end

"""
    take_native_picture(window::Int, picture::Int, area::Area)

Ask WebView2 for a picture of the part `area` of the page in the window numbered `window`, through the tools of Edge
for developers, which `took_screenshot` receives.
"""
function take_native_picture(window::Int, picture::Int, area::Area)
    controller = WINDOWS[window].controller
    ## The window opened a moment ago, and WebView2 has not made its web view yet.
    controller == C_NULL && return picture_taken(picture, UInt8[])
    webview = Ref{Ptr{Cvoid}}(C_NULL)
    ccall(method(controller, 25), HRESULT, (Ptr{Cvoid}, Ref{Ptr{Cvoid}}), controller, webview)  # get_CoreWebView2
    handler = com_object(IID_DEVTOOLS_COMPLETED, @cfunction(took_screenshot, HRESULT, (Ptr{Cvoid}, HRESULT, Ptr{UInt16})))
    SNAPSHOTS[handler] = picture
    clip = "{\"x\":" * string(area.x) * ",\"y\":" * string(area.y) * ",\"width\":" * string(area.width) * ",\"height\":" * string(area.height) * ",\"scale\":1}"
    asked = ccall(method(webview[], 36), HRESULT, (Ptr{Cvoid}, Ptr{UInt16}, Ptr{UInt16}, Ptr{Cvoid}),  # CallDevToolsProtocolMethod
                  webview[], wide("Page.captureScreenshot"), wide("{\"format\":\"png\",\"clip\":" * clip * "}"), handler)
    release_object(webview[])
    trace("asked for a picture: HRESULT " * string(asked))
    asked == 0 || took_screenshot(handler, asked, Ptr{UInt16}(C_NULL))
    ## WebView2 holds the handler until it has called it.
    release_object(handler)
    return nothing
end

# The bytes that `text` holds in base64.
function from_base64(text::String)::Vector{UInt8}
    bytes = Vector{UInt8}(undef, 3 * (ncodeunits(text) ÷ 4) + 3)
    count = Ref(UInt32(length(bytes)))
    decoded = ccall((:CryptStringToBinaryA, "crypt32"), Cint, (Ptr{UInt8}, UInt32, UInt32, Ptr{UInt8}, Ref{UInt32}, Ptr{UInt32}, Ptr{UInt32}),
                    text, ncodeunits(text), 1, bytes, count, C_NULL, C_NULL)
    return decoded == 0 ? UInt8[] : resize!(bytes, Int(count[]))
end

"""
    webview2_library() -> String

The path of WebView2's library in the installed runtime, read from the registry where Edge's
updater keeps it, or `""` when WebView2 is not installed.
"""
function webview2_library()::String
    key = wide("SOFTWARE\\Microsoft\\EdgeUpdate\\ClientState\\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}")
    # The runtime is installed for the whole machine or for the user: HKEY_LOCAL_MACHINE, then
    # HKEY_CURRENT_USER. The flags read a string from the 32-bit view of the registry.
    for root in (reinterpret(Ptr{Cvoid}, Int(Int32(-2147483646))), reinterpret(Ptr{Cvoid}, Int(Int32(-2147483647))))
        size = Ref{UInt32}(2048)
        buffer = zeros(UInt16, 1024)
        status = ccall((:RegGetValueW, "advapi32"), Int32,
                       (Ptr{Cvoid}, Ptr{UInt16}, Ptr{UInt16}, UInt32, Ptr{Cvoid}, Ptr{UInt16}, Ref{UInt32}),
                       root, key, wide("EBWebView"), UInt32(0x2 | 0x20000), C_NULL, buffer, size)
        if status == 0
            folder = from_wide(pointer(buffer))
            architecture = Sys.ARCH === :aarch64 ? "arm64" : "x64"
            return joinpath(folder, "EBWebView", architecture, "EmbeddedBrowserWebView.dll")
        end
    end
    return ""
end

"""
    start_application(name::String) -> Bool

Find WebView2, prepare COM and the class of the program's windows, and open the window that
receives the requests of the tasks. Return `false` when WebView2 is not installed. `name` is unused:
Windows shows the title of each window.
"""
function start_application(name::String)::Bool
    TRACE[] = haskey(ENV, "NATIVEWEBVIEWS_TRACE")
    library = webview2_library()
    trace("WebView2 library: " * library)
    if isempty(library) || !isfile(library)
        print_line(2, "WebView2 is not installed: get it from https://developer.microsoft.com/microsoft-edge/webview2/")
        return false
    end
    LIBRARY[] = library
    initialized = ccall((:CoInitializeEx, "ole32"), HRESULT, (Ptr{Cvoid}, UInt32), C_NULL, 0x2)  # apartment-threaded
    trace("initialized COM: HRESULT " * string(initialized))
    # Per-monitor DPI awareness: the window is sharp on every screen.
    ccall((:SetProcessDpiAwarenessContext, "user32"), Cint, (Ptr{Cvoid},), reinterpret(Ptr{Cvoid}, -4))

    INSTANCE[] = ccall((:GetModuleHandleW, "kernel32"), Ptr{Cvoid}, (Ptr{UInt16},), C_NULL)
    cursor = ccall((:LoadCursorW, "user32"), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}), C_NULL, Ptr{Cvoid}(32512))
    procedure = @cfunction(window_procedure, Int, (Ptr{Cvoid}, UInt32, UInt, Int))
    class = WNDCLASSEXW(sizeof(WNDCLASSEXW), 0, procedure, 0, 0, INSTANCE[], C_NULL, cursor, C_NULL,
                        C_NULL, pointer(CLASS_NAME), C_NULL)
    ccall((:RegisterClassExW, "user32"), UInt16, (Ref{WNDCLASSEXW},), class)
    # The parent HWND_MESSAGE makes a window that only receives messages.
    MESSAGE_WINDOW[] = ccall((:CreateWindowExW, "user32"), Ptr{Cvoid},
                             (UInt32, Ptr{UInt16}, Ptr{UInt16}, UInt32, Int32, Int32, Int32, Int32,
                              Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
                             0, CLASS_NAME, C_NULL, 0, 0, 0, 0, 0, reinterpret(Ptr{Cvoid}, -3), C_NULL, INSTANCE[], C_NULL)
    return true
end

"""
    event_loop()

Run Windows' message loop on the main thread until [`quit_application`](@ref). While Windows waits
for a message, the thread is marked safe for garbage collection, so that the collector need not wait
for it.
"""
function event_loop()
    message = zeros(UInt8, 64)  # Windows' MSG
    while (@ccall gc_safe=true "user32".GetMessageW(message::Ptr{UInt8}, C_NULL::Ptr{Cvoid}, 0::UInt32, 0::UInt32)::Cint) > 0
        ccall((:TranslateMessage, "user32"), Cint, (Ptr{UInt8},), message)
        ccall((:DispatchMessageW, "user32"), Int, (Ptr{UInt8},), message)
    end
    return nothing
end
