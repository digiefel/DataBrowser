# # The files of the project
#
# The address `files/<path>` holds the text of a file of the project, at `path` from the folder of
# `databrowser.toml`, such as `files/plots/plot.jl` for the code of a plot. A read gives the text, a
# write replaces it, and the address gets a new revision each time the file changes on disk, also
# when a text editor saves it:
#
# ```text
#     text editor ──saves──▶ plots/plot.jl ──▶ files/plots/plot.jl ──revision──▶ subscribers
#                                                      ▲
#                    client or plot editor ──writes────┘
# ```
#
# A file that does not exist reads as an empty text. An address has one form for each file, with
# `/` between folders: `files/plots//a.jl` and `files/plots/./a.jl` are `files/plots/a.jl`. A path that
# leaves the folder, such as `files/../x` or a symbolic link to a folder outside, names no file. A write
# replaces only a file, never a folder. While a function subscribes to the address of a file, or a view
# follows it, a task follows the changes of the folder of that file.
#
# An address that ends in `/` names a folder of the project, such as `files/mods/`. A read gives the
# names of the files and folders in it, sorted, each folder with a `/` at its end, such as
# `["note.js", "typst/"]`, and without names that start with `.`; a folder that does not exist has
# none. The address gets a new revision each time a file in the folder changes, appears or goes away. DataBrowserLive follows `files/mods/` this way, to load each mod of the
# project again when it is saved:
#
# ```text
#     mods/note.js saved ──▶ files/mods/ and files/mods/note.js ──revision──▶ DataBrowserLive loads it again
# ```
#
# An address can also name a file or a folder in a folder that does not exist yet. It gets a new revision once the folder appears.

# The address of the file that `address` names, in its one form, or `nothing` when `address` names
# no file of the project.
function file_address(address::AbstractString)::Union{Nothing,String}
    startswith(address, "files/") || return nothing
    endswith(address, "/") && return nothing
    relative = normpath(chopprefix(address, "files/"))
    (isempty(relative) || isabspath(relative) || relative == "." || first(splitpath(relative)) == "..") && return nothing
    return "files/" * join(splitpath(relative), "/")
end

# The address of the folder that `address` names, in its one form ending in `/`, such as
# `files/mods/`, or `nothing` when `address` names no folder of the project. `files/` is the folder of
# the project itself.
function folder_address(address::AbstractString)::Union{Nothing,String}
    (startswith(address, "files/") && endswith(address, "/")) || return nothing
    relative = normpath(chopprefix(address, "files/"))
    (isabspath(relative) || first(splitpath(relative)) == "..") && return nothing
    parts = filter(!=("."), splitpath(relative))
    return "files/" * join((part * "/" for part in parts))
end

# `address` in its one form when it names a file or a folder of the project, or a setting of a client,
# and else `address` itself.
one_form(address::AbstractString) = something(file_address(address), folder_address(address), setting_address(address), address)

# The path on disk of the folder at `address`, or `nothing` when `address` names no folder of the
# project, also through a symbolic link.
function folder_path(workspace::Workspace, address::AbstractString)::Union{Nothing,String}
    folder = folder_address(address)
    folder === nothing && return nothing
    ## The path of a file in the folder passes the same checks as a file.
    inside = file_path(workspace, folder * "_")
    return inside === nothing ? nothing : dirname(inside)
end

# The names of the files and folders in the folder at `address`.
function folder_names(workspace::Workspace, address::AbstractString)::Vector{String}
    path = folder_path(workspace, address)
    path === nothing && error("'$address' names no folder of the project")
    listed(name) = isdir(joinpath(path, name)) ? name * "/" : isfile(joinpath(path, name)) ? name : nothing
    return isdir(path) ? String[found for found in (listed(name) for name in readdir(path) if !startswith(name, ".")) if found !== nothing] : String[]
end

# The file or the folder at `path` from the folder of the project, whose address continues into the folder.
struct FileOf
    path::String
end
Base.keys(files_of::Contents{:files})::Vector{String} = folder_names(files_of.workspace, "files/")
Base.haskey(files_of::Contents{:files}, path::AbstractString)::Bool = (found = file_path(files_of.workspace, "files/$path"); found !== nothing && ispath(found))
field(::Contents{:files}, path::AbstractString) = FileOf(path)
entered(::Walk, x::FileOf, name::AbstractString) = Some(FileOf(joinpath_of(x, name)))
next_words(walk::Walk, x::FileOf) = is_folder(walk.workspace, x) ? folder_names(walk.workspace, "files/$(x.path)/") : String[]
has(walk::Walk, x::FileOf, name) = haskey(walk.workspace.files, joinpath_of(x, name))
reached(walk::Walk, x::FileOf) =
    Some(is_folder(walk.workspace, x) ? folder_names(walk.workspace, "files/$(x.path)/") : read_file(walk.workspace, "files/$(x.path)", 0).text)
joinpath_of(x::FileOf, name) = x.path * "/" * name
is_folder(workspace::Workspace, x::FileOf)::Bool = (path = folder_path(workspace, "files/$(x.path)/"); path !== nothing && isdir(path))
change!(workspace::Workspace, ::Contents{:files}, path::AbstractString, value)::Nothing = write_file(workspace, "files/$path", value)
change!(workspace::Workspace, folder::FileOf, name::AbstractString, value)::Nothing = write_file(workspace, "files/" * joinpath_of(folder, name), value)

# The path on disk of the file at `address`, or `nothing` when `address` names no file of the
# project, also through a symbolic link.
function file_path(workspace::Workspace, address::AbstractString)::Union{Nothing,String}
    file = file_address(address)
    file === nothing && return nothing
    path = joinpath(workspace.folder, splitpath(chopprefix(file, "files/"))...)
    ## The nearest part of the path that exists, with its links followed, has to stay in the folder.
    existing = path
    while !ispath(existing) && !islink(existing)
        existing = dirname(existing)
    end
    root = realpath(workspace.folder)
    resolved = ispath(existing) ? realpath(existing) : existing
    (resolved == root || startswith(resolved, joinpath(root, ""))) || return nothing
    return path
end

# How long to wait for the text of a file that an editor writes in several steps, in seconds.
const FILE_SETTLES = 0.1

# The text of the file at `address`, or the part of it that `range` gives, as a read returns it.
function read_file(workspace::Workspace, address::AbstractString, at::Int; range=nothing, _...)
    path = file_path(workspace, address)
    path === nothing && error("'$address' names no file of the project")
    text = isfile(path) ? Base.read(path, String) : ""
    ## Many text editors empty a file before they write its new text. A client that saw the empty file would close the widgets in the code.
    if isempty(text) && isfile(path)
        sleep(FILE_SETTLES)
        isfile(path) && (text = Base.read(path, String))
    end
    return (; part(text, Val(:text); range)..., version=text_version(text), revision=at, working=false)
end
# Another text has another version. Text and not a number, since a client in JavaScript would round a number of this size.
text_version(text::AbstractString)::String = string(hash(text); base=16)

# Replace the text of the file at `address` with `value`.
function write_file(workspace::Workspace, address::AbstractString, value::AbstractString)::Nothing
    path = file_path(workspace, address)
    path === nothing && error("'$address' names no file of the project")
    ispath(path) && !isfile(path) && error("'$address' is a folder, and a write replaces only a file")
    mkpath(dirname(path))
    ## A file written in place could be read half written, by a subscriber or by a text editor.
    temporary = tempname(dirname(path))
    Base.write(temporary, value)
    mv(temporary, path; force=true)
    end_trials!(workspace, address)
    return nothing
end

# Follow the changes of the folder of the file at `address`, or of the folder at `address`, unless a
# task follows them already. Each change of a file gives its address, and the address of its folder, a
# new revision, while a function subscribes to them or a view follows them. If the folder does not exist yet, follow the
# nearest one above it that does. When a folder appears there, `follow_file` runs again for the addresses in it.
function follow_file(workspace::Workspace, address::AbstractString)::Nothing
    path = file_path(workspace, address)
    folder = path === nothing ? folder_path(workspace, address) : dirname(path)
    folder === nothing && return nothing
    while !isdir(folder) && folder != dirname(folder)
        folder = dirname(folder)
    end
    views = workspace.view_table
    monitor = @lock views.lock begin
        ## `unfollow_files` takes this lock after the workspace closed, so it finds each monitor made before.
        ((@atomic views.closed) || haskey(views.monitors, folder) || !isdir(folder)) && return nothing
        views.monitors[folder] = FileWatching.FolderMonitor(folder)
    end
    errormonitor(Threads.@spawn try
        while true
            name, _ = wait(monitor)
            ## An address separates folders with `/` on every platform, also where `relpath` gives `\`, as on Windows.
            changed = one_form("files/" * join(splitpath(relpath(joinpath(folder, name), workspace.folder)), "/"))
            listed = one_form("files/" * join(splitpath(relpath(folder, workspace.folder)), "/") * "/")
            ## The new folder is followed before its addresses get a revision, so a file saved in between is not missed.
            inside = isdir(joinpath(folder, name)) ? @lock(views.lock, filter(startswith(changed * "/"), collect(keys(views.subscriptions)))) : String[]
            foreach(address -> follow_file(workspace, address), inside)
            is_code = @lock views.lock begin
                for address in (changed, listed, inside...)
                    (haskey(views.subscriptions, address) || address in values(views.follows) || any(view -> address in followed_files(view), values(views.views))) && raise!(views, address)
                end
                ## The file is the code of a view, as for a `GraficoView`.
                for (x, files) in views.code_files
                    changed in files && raise!(views, string(ViewAddress(x, :code)))
                end
                any(files -> changed in files, values(views.code_files))
            end
            notify(views.event)
            is_code && check_outputs!(workspace)
            module_saved!(workspace, joinpath(folder, name))
        end
    catch error
        ## `close` ends the wait with an `EOFError`.
        error isa EOFError || rethrow()
    end)
    return nothing
end

# Stop following the files, as the workspace closes or stops for a rebuild.
unfollow_files(views::Views)::Nothing = @lock views.lock (foreach(close, values(views.monitors)); empty!(views.monitors); nothing)
