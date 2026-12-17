# # The files of the project
#
# The address `file/<path>` holds the text of a file of the project, at `path` from the folder of
# `databrowser.toml`, such as `file/plots/plot.jl` for the code of a plot. A read gives the text, a
# write replaces it, and the address gets a new revision each time the file changes on disk, also
# when a text editor saves it:
#
# ```text
#     text editor ──saves──▶ plots/plot.jl ──▶ file/plots/plot.jl ──revision──▶ subscribers
#                                                      ▲
#                    client or plot editor ──write!────┘
# ```
#
# A file that does not exist reads as an empty text. A path that leaves the folder, such as
# `file/../x`, names no file. While a function subscribes to the address of a file, a task follows
# the changes of the folder of that file.
# TODO: a subscription follows changes only while the folder of its file exists.

# The path on disk of the file at `address`, or `nothing` when `address` names no file of the project.
function file_path(workspace::Workspace, address::AbstractString)::Union{Nothing,String}
    startswith(address, "file/") || return nothing
    relative = normpath(chopprefix(address, "file/"))
    (isempty(relative) || isabspath(relative) || relative == "." || startswith(relative, "..")) && return nothing
    return joinpath(workspace.folder, relative)
end

# The text of the file at `address`, or the part of it that `range` gives, as a read returns it.
function read_file(workspace::Workspace, address::AbstractString, at::Int; range=nothing, _...)
    path = file_path(workspace, address)
    text = isfile(path) ? Base.read(path, String) : ""
    return (; part(text, Val(:text); range)..., revision=at, working=false)
end

# Replace the text of the file at `address` with `value`.
function write_file(workspace::Workspace, address::AbstractString, value::AbstractString)::Nothing
    path = file_path(workspace, address)
    mkpath(dirname(path))
    ## A file written in place could be read half written, by a subscriber or by a text editor.
    temporary = tempname(dirname(path))
    Base.write(temporary, value)
    mv(temporary, path; force=true)
    return nothing
end

# Follow the changes of the folder of the file at `address`, unless a task follows them already.
# Each change of a file gives its address a new revision, while a function subscribes to it.
function follow_file(workspace::Workspace, address::AbstractString)::Nothing
    views, folder = workspace.views, dirname(file_path(workspace, address))
    monitor = @lock views.lock begin
        (haskey(views.monitors, folder) || !isdir(folder)) && return nothing
        views.monitors[folder] = FileWatching.FolderMonitor(folder)
    end
    errormonitor(Threads.@spawn try
        while true
            name, _ = wait(monitor)
            ## An address separates folders with `/` on every platform, also where `relpath` gives `\`, as on Windows.
            changed = "file/" * join(splitpath(relpath(joinpath(folder, name), workspace.folder)), "/")
            @lock views.lock haskey(views.subscriptions, changed) && raise!(views, changed)
            notify(views.event)
        end
    catch error
        ## `close` ends the wait with an `EOFError`.
        error isa EOFError || rethrow()
    end)
    return nothing
end

# Stop following the files, as the workspace closes.
unfollow_files(views::Views) = foreach(close, @lock(views.lock, collect(values(views.monitors))))
