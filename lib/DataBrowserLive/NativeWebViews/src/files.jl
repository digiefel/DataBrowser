# The files of the page, served to the web view at `nativewebviews://localhost/`.

"""
    page_file(folder::String, path::String) -> Union{String, Nothing}

The file of `folder` at the path of a request, such as `/assets/index.js`, or `nothing` when no such
file exists or the path leads out of `folder`. The path `/` is `index.html`.
"""
function page_file(folder::String, path::String)::Union{String, Nothing}
    relative = lstrip(path, '/')
    isempty(relative) && (relative = "index.html")
    root = joinpath(abspath(folder), "")
    file = normpath(joinpath(root, relative))
    startswith(file, root) && isfile(file) || return nothing
    return file
end

"""
    mime_type(file::String) -> String

The media type that the web view needs for `file`. WebAssembly needs `application/wasm` to compile
while it downloads, and JavaScript modules need a JavaScript type to load at all.
"""
function mime_type(file::String)::String
    extension = lowercase(splitext(file)[2])
    extension == ".html" && return "text/html; charset=utf-8"
    extension in (".js", ".mjs") && return "text/javascript; charset=utf-8"
    extension == ".css" && return "text/css; charset=utf-8"
    extension == ".wasm" && return "application/wasm"
    extension == ".json" && return "application/json"
    extension == ".svg" && return "image/svg+xml"
    extension == ".png" && return "image/png"
    extension in (".jpg", ".jpeg") && return "image/jpeg"
    extension == ".gif" && return "image/gif"
    extension == ".webp" && return "image/webp"
    extension == ".woff2" && return "font/woff2"
    extension == ".ttf" && return "font/ttf"
    return "application/octet-stream"
end
