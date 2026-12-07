using BetterFileWatching
using CancellationTokens: CancellationToken, CancellationTokenSource, OperationCanceledException, get_token, is_cancellation_requested

using DataBrowserAPI:
    AbstractDataSource,
    AbstractDataSourceItem,
    SourceChanges,
    SourceError
import DataBrowserAPI:
    fingerprint,
    id,
    label,
    members,
    metadata,
    open_source,
    watch_source

"""
The fingerprint of a [`SourceFile`](@ref): its path, its size in bytes and its modification time in
nanoseconds. When the fingerprint of a file changes, the workspace reads the file again.
"""
struct FileFingerprint
    path::String
    size_bytes::Int64
    mtime_ns::Int64
end

"""
    DirectorySource(root_path; name=basename(root_path), recursive=true)

A data source that lists the files in the folder `root_path`. Its id is `name`, and the ids of its
source items start with it: the file `run1/a.csv` of the source `measurements` has the id
`measurements/run1/a.csv`. So the ids stay the same when the folder moves, and two sources of one
project can hold files with the same path, as long as their names differ. A name has no `/`.

Each file is one source item, a [`SourceFile`](@ref). With `recursive=true`, the files and folders
below `root_path` are source items too: each folder is a [`SourceDirectory`](@ref), whose members
are the files and folders directly in it. An empty folder is not a source item.

Hidden files and folders, whose names start with `.`, are not source items.

While a workspace has the source open, the source watches the folder. It reports files and folders
that are added, changed or removed. A folder changes when a member is added or removed.
"""
struct DirectorySource <: AbstractDataSource
    root_path::String
    name::String
    recursive::Bool
end

function DirectorySource(root_path::AbstractString; name::Union{Nothing,AbstractString}=nothing, recursive::Bool=true)::DirectorySource
    ## `dirname(joinpath(path, ""))` removes a trailing `/`, with which `basename` gives `""`.
    root = dirname(joinpath(abspath(expanduser(root_path)), ""))
    name = something(name, basename(root))
    isempty(name) && throw(ArgumentError("Give a name to the DirectorySource of '$root'"))
    occursin('/', name) && throw(ArgumentError("The name of a DirectorySource cannot contain '/', as in '$name'"))
    return DirectorySource(root, name, recursive)
end

"""
One file of a [`DirectorySource`](@ref).

`filepath` is the absolute path of the file, and `filename` is its name with the extension.
`relative_path` is the path below the folder of the source, and the `label` of the file. Its `id` is
the name of the source and this path, as `measurements/run1/a.csv`. The metadata of the file is its
`:filename`.
"""
struct SourceFile <: AbstractDataSourceItem
    id::String
    filepath::String
    filename::String
    relative_path::String
    fingerprint::FileFingerprint
end

id(file::SourceFile)::String = file.id
label(file::SourceFile)::String = file.relative_path
fingerprint(file::SourceFile)::FileFingerprint = file.fingerprint
metadata(file::SourceFile)::Dict = Dict{Symbol,Any}(:filename => file.filename)

"""
A folder below the folder of a [`DirectorySource`](@ref), with `recursive=true`. Its
[`members`](@ref) are the source items directly in it.

`path` is the absolute path of the folder. `relative_path` is its path below the folder of the
source, and the `label` of the folder. Its `id` is the name of the source and this path.
"""
struct SourceDirectory <: AbstractDataSourceItem
    id::String
    path::String
    relative_path::String
    members::Vector{AbstractDataSourceItem}
end

id(directory::SourceDirectory)::String = directory.id
label(directory::SourceDirectory)::String = directory.relative_path
# The fingerprint of a folder changes when a member is added, removed or renamed. A member that
# changes has a fingerprint of its own. Each id is hashed in turn: the `hash` of a long vector reads
# only some of its elements.
fingerprint(directory::SourceDirectory)::UInt64 = foldl((h, member) -> hash(id(member), h), directory.members; init=UInt64(0))
members(::DirectorySource, directory::SourceDirectory)::Vector{AbstractDataSourceItem} = directory.members

id(source::DirectorySource)::String = source.name
label(source::DirectorySource)::String = source.name

"""
    index_source_file(source, path) -> SourceFile

The source item of the file at `path`, a path below the folder of `source`.
"""
function index_source_file(source::DirectorySource, path::AbstractString)::SourceFile
    filepath = abspath(expanduser(path))
    relative_path = relpath(filepath, source.root_path)
    info = stat(filepath)
    return SourceFile(
        "$(source.name)/$relative_path",
        filepath,
        basename(filepath),
        relative_path,
        FileFingerprint(filepath, info.size, Int64(info.mtime * 1_000_000_000)),
    )
end

# The source items below `folder`, added to `found`, each folder before its members, so that the
# workspace reads first the folders, which make the groups of the tree; and the source items directly
# in `folder`. A folder holds its members, so it is made after them. An empty folder holds nothing,
# so it is not a source item.
function walk!(found::Vector{AbstractDataSourceItem}, source::DirectorySource, folder::String, cancel_token::CancellationToken)::Vector{AbstractDataSourceItem}
    folder_members = AbstractDataSourceItem[]
    for name in readdir(folder)
        is_cancellation_requested(cancel_token) && throw(OperationCanceledException(cancel_token))
        ## Hidden files and folders, such as `.git`, hold no source files.
        startswith(name, ".") && continue
        path = joinpath(folder, name)
        ## A link to a folder can point to a folder above it, so links are not followed.
        if isdir(path) && source.recursive && !islink(path)
            below = AbstractDataSourceItem[]
            inside = walk!(below, source, path, cancel_token)
            isempty(inside) && continue
            relative_path = relpath(path, source.root_path)
            directory = SourceDirectory("$(source.name)/$relative_path", path, relative_path, inside)
            push!(folder_members, directory)
            push!(found, directory)
            append!(found, below)
        elseif isfile(path)
            file = index_source_file(source, path)
            push!(folder_members, file)
            push!(found, file)
        end
    end
    return folder_members
end

# The source items with the ids `ids`, as the walk of the folder makes them now: a file, or a folder
# with its members; `nothing` for an id whose file or folder is gone, hidden, or empty.
function Base.read(source::DirectorySource, ids::Vector{String})::Vector{Union{Nothing,AbstractDataSourceItem}}
    return map(ids) do x
        startswith(x, source.name * "/") || return nothing
        relative_path = x[ncodeunits(source.name)+2:end]
        path = joinpath(source.root_path, relative_path)
        any(startswith('.'), splitpath(relative_path)) && return nothing
        isfile(path) && return index_source_file(source, path)
        (isdir(path) && source.recursive && !islink(path)) || return nothing
        inside = walk!(AbstractDataSourceItem[], source, path, get_token(CancellationTokenSource()))
        return isempty(inside) ? nothing : SourceDirectory(x, path, relative_path, inside)
    end
end

function open_source(source::DirectorySource)::DirectorySource
    isdir(source.root_path) || throw(ArgumentError(
        "Cannot open DirectorySource '$(source.root_path)': directory does not exist",
    ))
    return source
end

# Report every source item of the folder, in batches of 256, the last batch complete; then walk the
# folder again and report everything at each change of a file.
# TODO(scale): each change walks the whole folder; report from the paths that the events name.
function watch_source(source::DirectorySource, on_change::Function; cancel_token::CancellationToken)::Nothing
    function report()
        found = AbstractDataSourceItem[]
        walk!(found, source, source.root_path, cancel_token)
        foreach(batch -> on_change(SourceChanges(collect(batch))), Iterators.partition(found, 256))
        on_change(SourceChanges(AbstractDataSourceItem[]; complete=true))
    end
    report()
    ## Ignore what the walk does not read: hidden files and folders, and the folders below a source
    ## that is not recursive.
    ignore(path::AbstractString)::Bool =
        any(startswith('.'), split(path, '/')) || (!source.recursive && occursin('/', path))
    watch_folder(source.root_path, cancel_token; ignore) do _
        try
            report()
        catch error
            error isa OperationCanceledException && return
            ## A file that leaves during the walk, for example: the next change walks again.
            on_change(SourceError(sprint(showerror, error)))
        end
    end
    return nothing
end
