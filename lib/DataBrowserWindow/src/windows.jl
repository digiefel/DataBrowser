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

const OPTIONS = Ref{Options}()
const WINDOW = Ref{Ptr{Cvoid}}(C_NULL)
const CONTROLLER = Ref{Ptr{Cvoid}}(C_NULL)
const ENVIRONMENT = Ref{Ptr{Cvoid}}(C_NULL)

"""
    wide(text::String) -> Vector{UInt16}

`text` in UTF-16 with a closing zero, as Windows' functions take strings.
"""
wide(text::String) = push!(transcode(UInt16, text), 0x0000)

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

"""A COM object of this program: its vtable, then the identifier of the one interface it has."""
struct ComObject
    vtable::Ptr{Ptr{Cvoid}}
    interface::GUID
end

# The three methods that every COM object has. The objects of this program live as long as the
# process, so they count no references. An object gives itself for IUnknown and for its own
# interface, and refuses every other one with E_NOINTERFACE.
function query_interface(object::Ptr{ComObject}, interface::Ptr{GUID}, result::Ptr{Ptr{Cvoid}})::HRESULT
    asked = unsafe_load(interface)
    if asked == IID_IUNKNOWN || asked == unsafe_load(object).interface
        unsafe_store!(result, Ptr{Cvoid}(object))
        return 0
    end
    unsafe_store!(result, C_NULL)
    return reinterpret(Int32, 0x80004002)
end
add_reference(object::Ptr{Cvoid})::UInt32 = 1
release(object::Ptr{Cvoid})::UInt32 = 1

const COM_VTABLES = Vector{Vector{Ptr{Cvoid}}}()
const COM_OBJECTS = Vector{Vector{ComObject}}()

"""
    com_object(interface::GUID, invoke::Ptr{Cvoid}) -> Ptr{Cvoid}

A COM object with the interface `interface`, which has one method beyond the first three,
`Invoke`, as every WebView2 handler has.
"""
function com_object(interface::GUID, invoke::Ptr{Cvoid})::Ptr{Cvoid}
    vtable = Ptr{Cvoid}[@cfunction(query_interface, HRESULT, (Ptr{ComObject}, Ptr{GUID}, Ptr{Ptr{Cvoid}})),
                        @cfunction(add_reference, UInt32, (Ptr{Cvoid},)),
                        @cfunction(release, UInt32, (Ptr{Cvoid},)),
                        invoke]
    object = [ComObject(pointer(vtable), interface)]
    push!(COM_VTABLES, vtable)
    push!(COM_OBJECTS, object)
    return Ptr{Cvoid}(pointer(object))
end

"""
    trace(text::String)

Print a step of the start of WebView2 on standard error, when the environment variable
`DATABROWSER_WINDOW_TRACE` is set.
"""
trace(text::String) = TRACE[] && print_line(2, "DataBrowserWindow: " * text)
const TRACE = Ref(false)

"""
    quit_application()

End the message loop, so that [`run_application`](@ref) returns.
"""
quit_application() = ccall((:PostQuitMessage, "user32"), Cvoid, (Cint,), 0)

# Fit the web view to the inside of the window.
function fit_webview()
    CONTROLLER[] == C_NULL && return nothing
    bounds = Ref(RECT(0, 0, 0, 0))
    ccall((:GetClientRect, "user32"), Cint, (Ptr{Cvoid}, Ref{RECT}), WINDOW[], bounds)
    ccall(method(CONTROLLER[], 6), HRESULT, (Ptr{Cvoid}, RECT), CONTROLLER[], bounds[])  # put_Bounds
    return nothing
end

function window_procedure(window::Ptr{Cvoid}, message::UInt32, wparam::UInt, lparam::Int)::Int
    if message == 0x0005  # WM_SIZE
        fit_webview()
    elseif message == 0x0002  # WM_DESTROY
        quit_application()
    end
    return ccall((:DefWindowProcW, "user32"), Int, (Ptr{Cvoid}, UInt32, UInt, Int), window, message, wparam, lparam)
end

function received_web_message(handler::Ptr{Cvoid}, sender::Ptr{Cvoid}, arguments::Ptr{Cvoid})::HRESULT
    trace("received a message")
    text = Ref{Ptr{UInt16}}(C_NULL)
    ccall(method(arguments, 5), HRESULT, (Ptr{Cvoid}, Ref{Ptr{UInt16}}), arguments, text)  # TryGetWebMessageAsString
    if text[] != C_NULL
        message = from_wide(text[])
        ccall((:CoTaskMemFree, "ole32"), Cvoid, (Ptr{UInt16},), text[])
        received_message(message)
    end
    return 0
end

"""
    request_path(uri::String) -> String

The path of an address of the page, such as `/assets/main.js` for
`https://databrowser.localhost/assets/main.js?v=1`, with its escapes such as `%20` decoded.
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
    ccall(method(request[], 2), UInt32, (Ptr{Cvoid},), request[])  # Release

    file = page_file(OPTIONS[].folder, request_path(address))
    status, bytes, type = file === nothing ? (404, UInt8[], "text/plain") : (200, read(file), mime_type(file))
    stream = ccall((:SHCreateMemStream, "shlwapi"), Ptr{Cvoid}, (Ptr{UInt8}, UInt32), bytes, length(bytes))
    response = Ref{Ptr{Cvoid}}(C_NULL)
    ccall(method(ENVIRONMENT[], 4), HRESULT,  # CreateWebResourceResponse
          (Ptr{Cvoid}, Ptr{Cvoid}, Cint, Ptr{UInt16}, Ptr{UInt16}, Ref{Ptr{Cvoid}}),
          ENVIRONMENT[], stream, status, wide(status == 200 ? "OK" : "Not Found"),
          wide("Content-Type: " * type * "\r\nCache-Control: no-store"), response)
    ccall(method(arguments, 5), HRESULT, (Ptr{Cvoid}, Ptr{Cvoid}), arguments, response[])  # put_Response
    ccall(method(response[], 2), UInt32, (Ptr{Cvoid},), response[])  # Release
    ccall(method(stream, 2), UInt32, (Ptr{Cvoid},), stream)  # Release
    return 0
end

function created_controller(handler::Ptr{Cvoid}, result::HRESULT, controller::Ptr{Cvoid})::HRESULT
    trace("created the controller: HRESULT " * string(result))
    if result != 0 || controller == C_NULL
        print_line(2, "Failed to create the WebView2 controller: HRESULT " * string(result))
        quit_application()
        return 0
    end
    ccall(method(controller, 1), UInt32, (Ptr{Cvoid},), controller)  # AddRef: the program keeps it
    CONTROLLER[] = controller
    options = OPTIONS[]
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
          webview[], com_object(IID_WEB_MESSAGE_RECEIVED, @cfunction(received_web_message, HRESULT, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}))), token)

    url = options.url
    if !isempty(options.folder)
        # Answer every request for an address of HOST with the files of the folder. The context 0
        # covers every kind of request: documents, scripts, fetches and the rest.
        ccall(method(webview[], 57), HRESULT, (Ptr{Cvoid}, Ptr{UInt16}, Cint),  # AddWebResourceRequestedFilter
              webview[], wide("https://" * HOST * "/*"), 0)
        ccall(method(webview[], 55), HRESULT, (Ptr{Cvoid}, Ptr{Cvoid}, Ref{Int64}),  # add_WebResourceRequested
              webview[], com_object(IID_WEB_RESOURCE_REQUESTED,
                                    @cfunction(requested_web_resource, HRESULT, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}))), token)
        url = "https://" * HOST * "/index.html"
    end
    fit_webview()
    navigated = ccall(method(webview[], 5), HRESULT, (Ptr{Cvoid}, Ptr{UInt16}), webview[], wide(url))  # Navigate
    trace("navigated to " * url * ": HRESULT " * string(navigated))
    return 0
end

function created_environment(handler::Ptr{Cvoid}, result::HRESULT, environment::Ptr{Cvoid})::HRESULT
    trace("created the environment: HRESULT " * string(result))
    if result != 0 || environment == C_NULL
        print_line(2, "Failed to start WebView2: HRESULT " * string(result))
        quit_application()
        return 0
    end
    ccall(method(environment, 1), UInt32, (Ptr{Cvoid},), environment)  # AddRef: the program keeps it
    ENVIRONMENT[] = environment
    ccall(method(environment, 3), HRESULT, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),  # CreateCoreWebView2Controller
          environment, WINDOW[], com_object(IID_CONTROLLER_COMPLETED, @cfunction(created_controller, HRESULT, (Ptr{Cvoid}, HRESULT, Ptr{Cvoid}))))
    return 0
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
    run_application(options::Options)

Open the window of `options` and run Windows' message loop on the main thread until the window
closes or the page sends `"quit"`.
"""
function run_application(options::Options)
    OPTIONS[] = options
    TRACE[] = haskey(ENV, "DATABROWSER_WINDOW_TRACE")
    library = webview2_library()
    trace("WebView2 library: " * library)
    if isempty(library) || !isfile(library)
        print_line(2, "WebView2 is not installed: get it from https://developer.microsoft.com/microsoft-edge/webview2/")
        return nothing
    end
    initialized = ccall((:CoInitializeEx, "ole32"), HRESULT, (Ptr{Cvoid}, UInt32), C_NULL, 0x2)  # apartment-threaded
    trace("initialized COM: HRESULT " * string(initialized))
    # Per-monitor DPI awareness: the window is sharp on every screen.
    ccall((:SetProcessDpiAwarenessContext, "user32"), Cint, (Ptr{Cvoid},), reinterpret(Ptr{Cvoid}, -4))

    instance = ccall((:GetModuleHandleW, "kernel32"), Ptr{Cvoid}, (Ptr{UInt16},), C_NULL)
    class_name = wide("DataBrowserWindow")
    cursor = ccall((:LoadCursorW, "user32"), Ptr{Cvoid}, (Ptr{Cvoid}, Ptr{Cvoid}), C_NULL, Ptr{Cvoid}(32512))
    procedure = @cfunction(window_procedure, Int, (Ptr{Cvoid}, UInt32, UInt, Int))
    GC.@preserve class_name begin
        class = WNDCLASSEXW(sizeof(WNDCLASSEXW), 0, procedure, 0, 0, instance, C_NULL, cursor, C_NULL,
                            C_NULL, pointer(class_name), C_NULL)
        ccall((:RegisterClassExW, "user32"), UInt16, (Ref{WNDCLASSEXW},), class)
    end
    default = Int32(-2147483648)  # CW_USEDEFAULT
    WINDOW[] = ccall((:CreateWindowExW, "user32"), Ptr{Cvoid},
                     (UInt32, Ptr{UInt16}, Ptr{UInt16}, UInt32, Int32, Int32, Int32, Int32,
                      Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
                     0, class_name, wide(options.title), 0x00CF0000, default, default,
                     round(Int32, options.width), round(Int32, options.height), C_NULL, C_NULL, instance, C_NULL)
    ccall((:ShowWindow, "user32"), Cint, (Ptr{Cvoid}, Cint), WINDOW[], 5)

    # WebView2 keeps its profile, such as its cache, in this folder.
    data = joinpath(get(ENV, "LOCALAPPDATA", tempdir()), "DataBrowserWindow")
    handle = ccall((:LoadLibraryW, "kernel32"), Ptr{Cvoid}, (Ptr{UInt16},), wide(library))
    create = ccall((:GetProcAddress, "kernel32"), Ptr{Cvoid}, (Ptr{Cvoid}, Cstring), handle,
                   "CreateWebViewEnvironmentWithOptionsInternal")
    # Arguments: check for a running instance, runtime type 0 (installed), the profile folder, no
    # options, and the handler that receives the environment.
    trace("window " * string(UInt(WINDOW[])) * ", library handle " * string(UInt(handle)) * ", function " * string(UInt(create)))
    started = ccall(create, HRESULT, (Bool, Cint, Ptr{UInt16}, Ptr{Cvoid}, Ptr{Cvoid}), true, 0, wide(data), C_NULL,
          com_object(IID_ENVIRONMENT_COMPLETED, @cfunction(created_environment, HRESULT, (Ptr{Cvoid}, HRESULT, Ptr{Cvoid}))))

    trace("started the environment: HRESULT " * string(started))
    message = zeros(UInt8, 64)  # Windows' MSG
    while ccall((:GetMessageW, "user32"), Cint, (Ptr{UInt8}, Ptr{Cvoid}, UInt32, UInt32), message, C_NULL, 0, 0) > 0
        ccall((:TranslateMessage, "user32"), Cint, (Ptr{UInt8},), message)
        ccall((:DispatchMessageW, "user32"), Int, (Ptr{UInt8},), message)
    end
    return nothing
end
