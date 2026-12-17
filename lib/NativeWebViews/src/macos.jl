# The window on macOS: AppKit's NSApplication, NSWindow and NSMenu, with WebKit's WKWebView.

"""Size and position of a rectangle on screen, as AppKit's `NSRect`."""
struct CGRect
    x::Float64
    y::Float64
    width::Float64
    height::Float64
end

const OPTIONS = Ref{Options}()
const APPLICATION = Ref{id}(nil)
const APP_DELEGATE_CLASS = Ref{id}(nil)
const SCHEME_HANDLER_CLASS = Ref{id}(nil)
const MESSAGE_HANDLER_CLASS = Ref{id}(nil)

# Methods of the classes that this program defines. Each one takes the object and the selector
# first, as every Objective-C method does.

# Close the program with its last window.
should_terminate_after_last_window_closed(self::id, cmd::Ptr{Cvoid}, application::id)::Bool = true

function did_finish_launching(self::id, cmd::Ptr{Cvoid}, notification::id)::Cvoid
    open_window(OPTIONS[])
    @msg Cvoid APPLICATION[] "activateIgnoringOtherApps:" true::Bool
    return nothing
end

function received_script_message(self::id, cmd::Ptr{Cvoid}, controller::id, message::id)::Cvoid
    received_message(julia_string(@msg id message "body"))
    return nothing
end

"""
    quit_application()

End the program: AppKit closes the windows and exits the process.
"""
quit_application() = @msg Cvoid APPLICATION[] "terminate:" nil::id

# Answer a request of the web view for a file of the page.
function start_url_scheme_task(self::id, cmd::Ptr{Cvoid}, webview::id, task::id)::Cvoid
    pool = ccall((:objc_autoreleasePoolPush, LIBOBJC), Ptr{Cvoid}, ())
    url = @msg id (@msg id task "request") "URL"
    file = page_file(OPTIONS[].folder, julia_string(@msg id url "path"))
    status, bytes, type = file === nothing ? (404, UInt8[], "text/plain") : (200, read(file), mime_type(file))
    headers = nsdictionary(["Content-Type" => type, "Content-Length" => string(length(bytes)),
                            "Cache-Control" => "no-store"])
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

Define the three classes that receive calls from AppKit and WebKit: the delegate of the
application, the handler of `nativewebviews://` requests and the handler of the page's messages.
"""
function define_classes()
    APP_DELEGATE_CLASS[] = define_class("NativeWebViewsAppDelegate", "NSObject", "NSApplicationDelegate", [
        ("applicationShouldTerminateAfterLastWindowClosed:",
         @cfunction(should_terminate_after_last_window_closed, Bool, (id, Ptr{Cvoid}, id)), "B@:@"),
        ("applicationDidFinishLaunching:",
         @cfunction(did_finish_launching, Cvoid, (id, Ptr{Cvoid}, id)), "v@:@"),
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
    open_window(options::Options) -> id

Open a window with a web view that shows the page of `options`, and return the `NSWindow`.
"""
function open_window(options::Options)::id
    configuration = new_object(objc_class("WKWebViewConfiguration"))
    if !isempty(options.folder)
        handler = new_object(SCHEME_HANDLER_CLASS[])
        @msg Cvoid configuration "setURLSchemeHandler:forURLScheme:" handler::id nsstring(SCHEME)::id
    end
    controller = @msg id configuration "userContentController"
    # Injection time 0 is the start of the document, before the page's own scripts.
    source = page_script(options, WEBKIT_POST)
    script = @msg id (@msg id objc_class("WKUserScript") "alloc") "initWithSource:injectionTime:forMainFrameOnly:" nsstring(source)::id 0::Int true::Bool
    @msg Cvoid controller "addUserScript:" script::id
    @msg Cvoid controller "addScriptMessageHandler:name:" new_object(MESSAGE_HANDLER_CLASS[])::id nsstring(MESSAGE_HANDLER_NAME)::id
    # Web Inspector, opened with the context menu or from Safari's Develop menu.
    preferences = @msg id configuration "preferences"
    yes = @msg id objc_class("NSNumber") "numberWithBool:" true::Bool
    @msg Cvoid preferences "setValue:forKey:" yes::id nsstring("developerExtrasEnabled")::id

    frame = CGRect(0, 0, options.width, options.height)
    webview = @msg id (@msg id objc_class("WKWebView") "alloc") "initWithFrame:configuration:" frame::CGRect configuration::id
    if @msg Bool webview "respondsToSelector:" selector("setInspectable:")::Ptr{Cvoid}
        @msg Cvoid webview "setInspectable:" true::Bool
    end
    # The style is titled, closable, miniaturizable and resizable; the backing is buffered.
    window = @msg id (@msg id objc_class("NSWindow") "alloc") "initWithContentRect:styleMask:backing:defer:" frame::CGRect UInt(1 | 2 | 4 | 8)::UInt UInt(2)::UInt false::Bool
    @msg Cvoid window "setTitle:" nsstring(options.title)::id
    @msg Cvoid window "setContentView:" webview::id
    @msg Cvoid window "center"

    url = isempty(options.folder) ? options.url : SCHEME * "://localhost/index.html"
    request = @msg id objc_class("NSURLRequest") "requestWithURL:" (@msg id objc_class("NSURL") "URLWithString:" nsstring(url)::id)::id
    @msg id webview "loadRequest:" request::id
    @msg Cvoid window "makeKeyAndOrderFront:" nil::id
    return window
end

"""
    run_application(options::Options)

Start the application, open the window of `options`, and run the event loop on the main thread
until the window closes or the page sends `"quit"`; then the process exits.
"""
function run_application(options::Options)
    load_framework("AppKit")
    load_framework("WebKit")
    OPTIONS[] = options
    pool = ccall((:objc_autoreleasePoolPush, LIBOBJC), Ptr{Cvoid}, ())
    define_classes()
    application = @msg id objc_class("NSApplication") "sharedApplication"
    APPLICATION[] = application
    # A program outside an .app bundle gets no Dock icon and no menu bar unless it asks for them.
    @msg Bool application "setActivationPolicy:" 0::Int
    @msg Cvoid application "setMainMenu:" main_menu(options.title)::id
    @msg Cvoid application "setDelegate:" new_object(APP_DELEGATE_CLASS[])::id
    @msg Cvoid application "run"
    ccall((:objc_autoreleasePoolPop, LIBOBJC), Cvoid, (Ptr{Cvoid},), pool)
    return nothing
end
