# The window on macOS: AppKit's NSApplication, NSWindow and NSMenu, with WebKit's WKWebView.

"""Size and position of a rectangle on screen, as AppKit's `NSRect`."""
struct CGRect
    x::Float64
    y::Float64
    width::Float64
    height::Float64
end

const APPLICATION = Ref{id}(nil)
const APP_DELEGATE_CLASS = Ref{id}(nil)
const WINDOW_DELEGATE_CLASS = Ref{id}(nil)
const SCHEME_HANDLER_CLASS = Ref{id}(nil)
const MESSAGE_HANDLER_CLASS = Ref{id}(nil)

# The windows that are open, by number. Each window has a delegate, a handler of its page's files and
# a handler of its page's messages of its own, whose pointers lead back to the window. Only the main
# thread uses them.
struct NativeWindow
    window::id
    delegate::id
    scheme_handler::id
    message_handler::id
    options::Options
end
const WINDOWS = Dict{Int,NativeWindow}()

# The number of the window whose delegate, scheme handler or message handler is `object`, or 0.
function window_of(object::id)::Int
    for (window, native) in WINDOWS
        object in (native.delegate, native.scheme_handler, native.message_handler) && return window
    end
    return 0
end

# Methods of the classes that this program defines. Each one takes the object and the selector
# first, as every Objective-C method does.

# The program decides when to end, so it keeps running after its last window closes.
should_terminate_after_last_window_closed(self::id, cmd::Ptr{Cvoid}, application::id)::Bool = false

function did_finish_launching(self::id, cmd::Ptr{Cvoid}, notification::id)::Cvoid
    # A program with hidden windows alone leaves the keyboard to the app in front.
    all(native -> native.options.hidden, values(WINDOWS)) ||
        @msg Cvoid APPLICATION[] "activateIgnoringOtherApps:" true::Bool
    return nothing
end

function window_will_close(self::id, cmd::Ptr{Cvoid}, notification::id)::Cvoid
    window = window_of(self)
    window == 0 && return nothing
    delete!(WINDOWS, window)
    window_closed(window)
    return nothing
end

function received_script_message(self::id, cmd::Ptr{Cvoid}, controller::id, message::id)::Cvoid
    window = window_of(self)
    window == 0 || received_message(window, julia_string(@msg id message "body"))
    return nothing
end

"""
    quit_application()

End the program: AppKit closes the windows and exits the process.
"""
quit_application() = @msg Cvoid APPLICATION[] "terminate:" nil::id

const LIBSYSTEM = "/usr/lib/libSystem.B.dylib"

# Run the requests of the tasks; Grand Central Dispatch calls it on the main thread.
function dispatched_run_commands(context::Ptr{Cvoid})::Cvoid
    pool = ccall((:objc_autoreleasePoolPush, LIBOBJC), Ptr{Cvoid}, ())
    run_commands()
    ccall((:objc_autoreleasePoolPop, LIBOBJC), Cvoid, (Ptr{Cvoid},), pool)
    return nothing
end

"""
    wake_main_thread()

Make AppKit's event loop run the requests of the tasks, through the main queue of Grand Central
Dispatch, which any thread may use.
"""
function wake_main_thread()
    ccall((:dispatch_async_f, LIBSYSTEM), Cvoid, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}),
          cglobal((:_dispatch_main_q, LIBSYSTEM)), C_NULL,
          @cfunction(dispatched_run_commands, Cvoid, (Ptr{Cvoid},)))
    return nothing
end

# Answer a request of the web view for a file of the page.
function start_url_scheme_task(self::id, cmd::Ptr{Cvoid}, webview::id, task::id)::Cvoid
    pool = ccall((:objc_autoreleasePoolPush, LIBOBJC), Ptr{Cvoid}, ())
    url = @msg id (@msg id task "request") "URL"
    window = window_of(self)
    file = window == 0 ? nothing : served_file(WINDOWS[window].options, julia_string(@msg id url "path"))
    status, bytes, type = file === nothing ? (404, UInt8[], "text/plain") : (200, read(file), mime_type(file))
    headers = nsdictionary(["Content-Type" => type, "Content-Length" => string(length(bytes)),
                            "Cache-Control" => "no-store", "Access-Control-Allow-Origin" => "*"])
    response = @msg id (@msg id objc_class("NSHTTPURLResponse") "alloc") "initWithURL:statusCode:HTTPVersion:headerFields:" url::id status::Int nsstring("HTTP/1.1")::id headers::id
    @msg Cvoid task "didReceiveResponse:" response::id
    data = GC.@preserve bytes @msg id objc_class("NSData") "dataWithBytes:length:" pointer(bytes)::Ptr{UInt8} UInt(length(bytes))::UInt
    @msg Cvoid task "didReceiveData:" data::id
    @msg Cvoid task "didFinish"
    @msg Cvoid response "release"
    ccall((:objc_autoreleasePoolPop, LIBOBJC), Cvoid, (Ptr{Cvoid},), pool)
    return nothing
end

# Every request is answered at once in `start_url_scheme_task`, so none is left to stop.
stop_url_scheme_task(self::id, cmd::Ptr{Cvoid}, webview::id, task::id)::Cvoid = nothing

"""
    nsdictionary(pairs::Vector{Pair{String, String}}) -> id

An `NSDictionary` of strings, such as the header fields of a response.
"""
function nsdictionary(pairs::Vector{Pair{String, String}})::id
    keys = id[nsstring(first(pair)) for pair in pairs]
    values = id[nsstring(last(pair)) for pair in pairs]
    return GC.@preserve keys values @msg id objc_class("NSDictionary") "dictionaryWithObjects:forKeys:count:" pointer(values)::Ptr{id} pointer(keys)::Ptr{id} UInt(length(keys))::UInt
end

"""
    define_classes()

Define the four classes that receive calls from AppKit and WebKit: the delegates of the
application and of a window, the handler of `nativewebviews://` requests and the handler of the
page's messages.
"""
function define_classes()
    APP_DELEGATE_CLASS[] = define_class("NativeWebViewsAppDelegate", "NSObject", "NSApplicationDelegate", [
        ("applicationShouldTerminateAfterLastWindowClosed:",
         @cfunction(should_terminate_after_last_window_closed, Bool, (id, Ptr{Cvoid}, id)), "B@:@"),
        ("applicationDidFinishLaunching:",
         @cfunction(did_finish_launching, Cvoid, (id, Ptr{Cvoid}, id)), "v@:@"),
    ])
    WINDOW_DELEGATE_CLASS[] = define_class("NativeWebViewsWindowDelegate", "NSObject", "NSWindowDelegate", [
        ("windowWillClose:", @cfunction(window_will_close, Cvoid, (id, Ptr{Cvoid}, id)), "v@:@"),
    ])
    SCHEME_HANDLER_CLASS[] = define_class("NativeWebViewsSchemeHandler", "NSObject", "WKURLSchemeHandler", [
        ("webView:startURLSchemeTask:",
         @cfunction(start_url_scheme_task, Cvoid, (id, Ptr{Cvoid}, id, id)), "v@:@@"),
        ("webView:stopURLSchemeTask:",
         @cfunction(stop_url_scheme_task, Cvoid, (id, Ptr{Cvoid}, id, id)), "v@:@@"),
    ])
    MESSAGE_HANDLER_CLASS[] = define_class("NativeWebViewsMessageHandler", "NSObject", "WKScriptMessageHandler", [
        ("userContentController:didReceiveScriptMessage:",
         @cfunction(received_script_message, Cvoid, (id, Ptr{Cvoid}, id, id)), "v@:@@"),
    ])
    return nothing
end

"""
    menu_item(menu::id, title::String, action::String, key::String)

Add an item to `menu` that sends `action` to the focused view, with the shortcut Command-`key`. An
upper-case key adds Shift.
"""
function menu_item(menu::id, title::String, action::String, key::String)
    @msg id menu "addItemWithTitle:action:keyEquivalent:" nsstring(title)::id selector(action)::Ptr{Cvoid} nsstring(key)::id
    return nothing
end

"""
    submenu(bar::id, title::String) -> id

Add a menu named `title` to the menu bar `bar`, and return it.
"""
function submenu(bar::id, title::String)::id
    item = new_object(objc_class("NSMenuItem"))
    @msg Cvoid bar "addItem:" item::id
    menu = @msg id (@msg id objc_class("NSMenu") "alloc") "initWithTitle:" nsstring(title)::id
    @msg Cvoid item "setSubmenu:" menu::id
    return menu
end

"""
    main_menu(title::String) -> id

The menu bar, whose first menu is named `title`. Its items also give the window the usual shortcuts: without an Edit menu, Command-C
and Command-V do nothing in a web view.
"""
function main_menu(title::String)::id
    bar = new_object(objc_class("NSMenu"))
    application = submenu(bar, title)
    menu_item(application, "Hide " * title, "hide:", "h")
    menu_item(application, "Quit " * title, "terminate:", "q")
    edit = submenu(bar, "Edit")
    menu_item(edit, "Undo", "undo:", "z")
    menu_item(edit, "Redo", "redo:", "Z")
    menu_item(edit, "Cut", "cut:", "x")
    menu_item(edit, "Copy", "copy:", "c")
    menu_item(edit, "Paste", "paste:", "v")
    menu_item(edit, "Select All", "selectAll:", "a")
    window = submenu(bar, "Window")
    menu_item(window, "Minimize", "performMiniaturize:", "m")
    menu_item(window, "Close", "performClose:", "w")
    menu_item(window, "Enter Full Screen", "toggleFullScreen:", "f")
    return bar
end

"""
    open_native_window(window::Int, options::Options)

Open the window numbered `window`, with a web view that shows the page of `options`.
"""
function open_native_window(window::Int, options::Options)
    configuration = new_object(objc_class("WKWebViewConfiguration"))
    scheme_handler = new_object(SCHEME_HANDLER_CLASS[])
    if !isempty(options.folder)
        @msg Cvoid configuration "setURLSchemeHandler:forURLScheme:" scheme_handler::id nsstring(SCHEME)::id
    end
    message_handler = new_object(MESSAGE_HANDLER_CLASS[])
    controller = @msg id configuration "userContentController"
    # Injection time 0 is the start of the document, before the page's own scripts.
    source = page_script(window, options, WEBKIT_POST)
    script = @msg id (@msg id objc_class("WKUserScript") "alloc") "initWithSource:injectionTime:forMainFrameOnly:" nsstring(source)::id 0::Int true::Bool
    @msg Cvoid controller "addUserScript:" script::id
    @msg Cvoid controller "addScriptMessageHandler:name:" message_handler::id nsstring(MESSAGE_HANDLER_NAME)::id
    # Web Inspector, opened with the context menu or from Safari's Develop menu.
    preferences = @msg id configuration "preferences"
    yes = @msg id objc_class("NSNumber") "numberWithBool:" true::Bool
    @msg Cvoid preferences "setValue:forKey:" yes::id nsstring("developerExtrasEnabled")::id

    frame = CGRect(0, 0, options.width, options.height)
    webview = @msg id (@msg id objc_class("WKWebView") "alloc") "initWithFrame:configuration:" frame::CGRect configuration::id
    if @msg Bool webview "respondsToSelector:" selector("setInspectable:")::Ptr{Cvoid}
        @msg Cvoid webview "setInspectable:" true::Bool
    end
    if options.hidden
        # A hidden window lies far outside every screen. WebKit gives the page of a window that nobody can see no animation
        # frames, unless this setting, which WebKit does not document, turns that off before the page loads.
        frame = CGRect(-20000, -20000, options.width, options.height)
        if @msg Bool webview "respondsToSelector:" selector("_setWindowOcclusionDetectionEnabled:")::Ptr{Cvoid}
            @msg Cvoid webview "_setWindowOcclusionDetectionEnabled:" false::Bool
        end
    end
    # The style is titled, closable, miniaturizable and resizable, and macOS moves a window with a title onto the screen, so
    # a hidden one has style 0, without a title. The backing is buffered.
    style = options.hidden ? UInt(0) : UInt(1 | 2 | 4 | 8)
    native = @msg id (@msg id objc_class("NSWindow") "alloc") "initWithContentRect:styleMask:backing:defer:" frame::CGRect style::UInt UInt(2)::UInt false::Bool
    # The program keeps no reference to a closed window, so AppKit may release it when it closes.
    delegate = new_object(WINDOW_DELEGATE_CLASS[])
    @msg Cvoid native "setDelegate:" delegate::id
    @msg Cvoid native "setTitle:" nsstring(options.title)::id
    @msg Cvoid native "setContentView:" webview::id
    # The window now holds the web view, so the web view and its page end when the window closes.
    # Without this release, the page of a closed window stays connected, and the program never ends.
    @msg Cvoid webview "release"
    options.hidden || @msg Cvoid native "center"
    WINDOWS[window] = NativeWindow(native, delegate, scheme_handler, message_handler, options)

    url = isempty(options.folder) ? options.url : SCHEME * "://localhost/index.html"
    request = @msg id objc_class("NSURLRequest") "requestWithURL:" (@msg id objc_class("NSURL") "URLWithString:" nsstring(url)::id)::id
    @msg id webview "loadRequest:" request::id
    if options.hidden
        @msg Cvoid native "orderBack:" nil::id
        return nothing
    end
    # The policy 0 gives the program its Dock icon and its menu bar.
    @msg Bool APPLICATION[] "setActivationPolicy:" 0::Int
    @msg Cvoid native "makeKeyAndOrderFront:" nil::id
    @msg Cvoid APPLICATION[] "activateIgnoringOtherApps:" true::Bool
    return nothing
end

"""
    close_native_window(window::Int)

Close the window numbered `window`, if it is open.
"""
function close_native_window(window::Int)
    native = get(WINDOWS, window, nothing)
    native === nothing || @msg Cvoid native.window "close"
    return nothing
end

# The block of each picture that WebKit has not given yet, by the number of the picture. Only the main thread uses it.
const SNAPSHOTS = Dict{Int,Base.RefValue{Block}}()

function took_snapshot(called::Ptr{Block}, image::id, error::id)::Cvoid
    # AppKit frees what this call makes only at the next event, and a hidden window gets none.
    pool = ccall((:objc_autoreleasePoolPush, LIBOBJC), Ptr{Cvoid}, ())
    for (picture, kept) in SNAPSHOTS
        Base.unsafe_convert(Ptr{Block}, kept) == called || continue
        delete!(SNAPSHOTS, picture)
        picture_taken(picture, png(image))
        break
    end
    ccall((:objc_autoreleasePoolPop, LIBOBJC), Cvoid, (Ptr{Cvoid},), pool)
    return nothing
end

"""
    take_native_picture(window::Int, picture::Int, area::Area)

Ask WebKit for a picture of the part `area` of the page in the window numbered `window`, which `took_snapshot` receives.
"""
function take_native_picture(window::Int, picture::Int, area::Area)
    webview = @msg id WINDOWS[window].window "contentView"
    configuration = new_object(objc_class("WKSnapshotConfiguration"))
    @msg Cvoid configuration "setRect:" CGRect(area.x, area.y, area.width, area.height)::CGRect
    SNAPSHOTS[picture] = block(@cfunction(took_snapshot, Cvoid, (Ptr{Block}, id, id)))
    @msg Cvoid webview "takeSnapshotWithConfiguration:completionHandler:" configuration::id Base.unsafe_convert(Ptr{Block}, SNAPSHOTS[picture])::Ptr{Block}
    @msg Cvoid configuration "release"
    return nothing
end

"""
    png(image::id) -> Vector{UInt8}

An `NSImage` as a PNG file, or no bytes for `nil`.
"""
function png(image::id)::Vector{UInt8}
    image == nil && return UInt8[]
    # `TIFFRepresentation` is the usual way, but macOS keeps up to 512 MB of the memory that its files took.
    pixels = @msg id image "CGImageForProposedRect:context:hints:" C_NULL::Ptr{Cvoid} nil::id nil::id
    pixels == nil && return UInt8[]
    bitmap = @msg id (@msg id objc_class("NSBitmapImageRep") "alloc") "initWithCGImage:" pixels::id
    @msg id bitmap "autorelease"
    # File type 4 is PNG.
    data = @msg id bitmap "representationUsingType:properties:" UInt(4)::UInt (@msg id objc_class("NSDictionary") "dictionary")::id
    data == nil && return UInt8[]
    bytes = Vector{UInt8}(undef, @msg UInt data "length")
    GC.@preserve bytes @msg Cvoid data "getBytes:length:" pointer(bytes)::Ptr{UInt8} UInt(length(bytes))::UInt
    return bytes
end

"""
    start_application(name::String) -> Bool

Load AppKit and WebKit, define the classes of the program and prepare the application, with a menu bar
whose first menu has the items "Hide `name`" and "Quit `name`". Its first visible window brings the Dock
icon and shows the menu bar.
"""
function start_application(name::String)::Bool
    load_framework("AppKit")
    load_framework("WebKit")
    define_classes()
    application = @msg id objc_class("NSApplication") "sharedApplication"
    APPLICATION[] = application
    # A program with hidden windows alone has no Dock icon and no menu bar: 1 is the policy of an accessory.
    @msg Bool application "setActivationPolicy:" 1::Int
    @msg Cvoid application "setMainMenu:" main_menu(name)::id
    @msg Cvoid application "setDelegate:" new_object(APP_DELEGATE_CLASS[])::id
    return true
end

"""
    event_loop()

Run AppKit's event loop on the main thread until [`quit_application`](@ref) ends the process. While
AppKit waits for events, the thread is marked safe for garbage collection, so that the collector need not
wait for it.
"""
function event_loop()
    application = APPLICATION[]
    run = selector("run")
    @ccall gc_safe=true LIBOBJC.objc_msgSend(application::id, run::Ptr{Cvoid})::Cvoid
    return nothing
end
