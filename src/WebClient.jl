# How the server of a workspace also gives the web client, so that a browser on another device, such as a phone, shows
# the workspace without the desktop app:
#
#     phone                                       computer of the user
#     ─────                                       ────────────────────
#                       https                     http://127.0.0.1:4300
#     browser ──────────────────────▶ private ──▶ host
#        GET /<token>/web/            network        the files of the web client
#        GET /<token>/web/mods/…      (Tailscale)    the files of the project's folder `mods`
#        WebSocket /<token>                          the runtime interface
#
# The server itself listens only on the computer, and a private network such as Tailscale brings its port to the
# devices of the user, with encryption. The web client finds the WebSocket from its own address, so it works at any
# address that leads to the server. It has no terminals, since the desktop app runs them.

# The content type of a file, by its extension. A browser refuses a script or a WebAssembly module with another type.
const CONTENT_TYPES = Dict(
    ".html" => "text/html; charset=utf-8", ".js" => "text/javascript; charset=utf-8", ".mjs" => "text/javascript; charset=utf-8",
    ".css" => "text/css; charset=utf-8", ".json" => "application/json", ".wasm" => "application/wasm", ".svg" => "image/svg+xml",
    ".png" => "image/png", ".jpg" => "image/jpeg", ".jpeg" => "image/jpeg", ".gif" => "image/gif", ".webp" => "image/webp",
    ".woff2" => "font/woff2", ".ttf" => "font/ttf",
)

# The file of the web client that a browser asks for with the request path `target`, for the server whose token is `token`, or
# `nothing` for any other request.
function web_file(workspace, token::String, target::AbstractString)::Union{Nothing,String}
    path = first(split(target, '?'))
    words = split(chopprefix(path, "/"), '/'; limit=3)
    (length(words) == 3 && words[2] == "web" && allowed("/" * words[1], "", token)) || return nothing
    asked = HTTP.unescapeuri(words[3])
    (isempty(asked) || endswith(asked, '/')) && (asked *= "index.html")
    folder, name = startswith(asked, "mods/") ? (joinpath(workspace.folder, "mods"), chopprefix(asked, "mods/")) : (web_client(), asked)
    return joinpath(folder, name)
end

# Answer the request of a browser for `file`, a path that `web_file` gave.
# TODO: compress the files. The viewer of plots takes 5 MB, and a phone gets it again after each update.
function serve_file(workspace, file::String)
    ## `realpath` follows `..` and links, so nothing outside of the two folders goes out.
    inside(folder) = isdir(folder) && startswith(realpath(file), joinpath(realpath(folder), ""))
    (isfile(file) && (inside(web_client()) || inside(joinpath(workspace.folder, "mods")))) || return HTTP.Response(404, "No such file")
    ## The name of each file in `assets` changes with its content.
    fixed = basename(dirname(file)) == "assets" && inside(web_client())
    return HTTP.Response(200, [
        "Content-Type" => get(CONTENT_TYPES, lowercase(splitext(file)[2]), "application/octet-stream"),
        "Cache-Control" => fixed ? "private, max-age=31536000, immutable" : "no-store",
        ## The HTML document of a mod runs in a frame with an origin of its own, and loads its files from here.
        "Access-Control-Allow-Origin" => "*",
        ## The address of the web client holds the token, so no link in it may pass the address on.
        "Referrer-Policy" => "no-referrer",
    ], read(file))
end

# The token kept in the file `name`: `SERVER_TOKEN` for the servers whose port the user chose, and `PAIRING_TOKEN` for those
# of paired devices. It stays the same when Julia starts again, so that the web client
# can stay on the Home Screen of a phone. The file is in the first Julia depot, and only the user can read it. Without the file,
# the next server makes another token, and every address given out before stops working.
function kept_token(name::String)::String
    file = token_file(name)
    isfile(file) && return read(file, String)
    mkpath(dirname(file))
    token = new_token()
    ## The file gets its permissions before it holds the token.
    touch(file)
    chmod(file, 0o600)
    write(file, token)
    return token
end
const SERVER_TOKEN = "token"
const PAIRING_TOKEN = "pairing-token"
token_file(name::String) = joinpath(first(DEPOT_PATH), "databrowser", name)
forget_token(name::String) = rm(token_file(name); force=true)
