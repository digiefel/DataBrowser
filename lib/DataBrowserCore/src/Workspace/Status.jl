"""
    workspace_status(workspace) -> WorkspaceStatus

The current [`WorkspaceStatus`](@ref) of a workspace. The status is recomputed only when the
workspace has changed since the last call, so watchers can call this every frame. It never waits:
it reads the errors and counts of the latest version of the table `items`, and the work counts.
"""
function workspace_status(workspace::Workspace)::WorkspaceStatus
    ## Read the generation first: a change during the computation then triggers the next one.
    current = generation(workspace)
    seen, previous = @atomic workspace.status
    current == seen && return previous
    version = @atomic workspace.items.version
    status = WorkspaceStatus(activity(workspace, version.counts, !isempty(version.errors))..., version.counts,
        sort!(collect(values(version.errors)); by=first))
    ## If another caller stored an older pair meanwhile, the next call sees the mismatch and recomputes.
    @atomic workspace.status = current => status
    return status
end

Base.show(io::IO, status::WorkspaceStatus) = print(io, "WorkspaceStatus(", status.label, ")")

# In the REPL, a status shows its counts and the first errors.
function Base.show(io::IO, ::MIME"text/plain", status::WorkspaceStatus)
    (; counts, errors) = status
    print(io, "WorkspaceStatus: ", status.label, " · ", status.detail,
        "\n  source items  ", counts.read, " read of ", counts.sources,
        "\n  items         ", counts.items,
        "\n  processed     ", counts.processed,
        "\n  errors        ", length(errors))
    for (failed, message) in first(errors, 10)
        print(io, "\n    ", failed, ": ", first(split(message, '\n')))
    end
    length(errors) > 10 && print(io, "\n    … and ", length(errors) - 10, " more in `errors`")
end

Base.Docs.getdoc(::WorkspaceStatus) = Base.Docs.doc(WorkspaceStatus)

"""
Fold the work of a workspace, the failures of its sources and of its `tags.txt`, and whether some
work `failed` into the `level`, `label`, `detail`, `busy` and `progress` of a
[`WorkspaceStatus`](@ref). It takes no time that grows with the work or the errors.
"""
function activity(workspace::Workspace, counts::WorkspaceCounts, failed::Bool)::Tuple{Symbol,String,String,Bool,Union{Nothing,Float32}}
    ## A bookkeeper that failed leaves the work unfinished for good.
    workspace.failure isa CapturedException &&
        return (:error, "Engine Error", "The workspace stopped. See the console for full details.", false, nothing)
    completed, total, active = work_counts(workspace)
    active > 0 && return (:busy, "Working", @sprintf("Processing %d/%d tasks", completed, total),
        true, total > 0 ? Float32(clamp(completed / total, 0, 1)) : nothing)
    ## A source reports its source items until it sends a complete batch.
    sources_listed(workspace) || return (:busy, "Working", @sprintf("Finding source items… (%d found)", counts.sources), true, nothing)
    failures = [opened.label * ": " * opened.error for opened in workspace.sources if !isempty(opened.error)]
    isempty(failures) || return (:error, "Source Error", join(failures, "\n"), false, nothing)
    ## The workspace reads tags.txt only when it opens, so this error stays until it opens again.
    tags_error = (@atomic workspace.shared).tags_error
    isempty(tags_error) || return (:error, "Tags Error", "Failed to read tags.txt: " * tags_error, false, nothing)
    failed && return (:error, "Errors", "Some work failed.", false, nothing)
    return (:fresh, "Ready", "Every item is up to date.", false, nothing)
end

"""
What a failed computation computes, for a reader: the source item it reads, or the source for the
source group, the value its `process` takes, or else its computation, with the ids of the values
among its arguments, as in `fit("a/1")`.
"""
function subject(workspace::Workspace, c::ComputationKey)::String
    catalog = workspace.catalog
    return catalog.kind[c] == EVALUATE ? id(readable(workspace, catalog.computation[c])) : catalog.ids[catalog.target[c]]
end

"""
The call of the computation `c`, as the message of its failure names it: the `read` of a source
item, or of the source for the group of the source; the `process` of a value, of a group with the
values of its members, or of a member with the value of its group; or the computation given to
`evaluate`. For example, `Failed to read a.csv from DirectorySource("data")`.
"""
function failed_call(workspace::Workspace, c::ComputationKey)::String
    catalog, x = workspace.catalog, subject(workspace, c)
    kind = catalog.kind[c]
    kind == READ && return "Failed to read $x from $(let opened = opened_source(workspace, catalog.target[c]); DataBrowserAPI.source_description(opened.source, opened.label) end)"
    kind == GROUP && return "Failed to process the group $x with the values of its members"
    kind == MEMBER && return "Failed to process $x with the value of its group $(catalog.ids[catalog.group[c]])"
    kind in (EVALUATE, ASSIGNED) && return "Failed to compute $x"
    return "Failed to process $x"
end

# A computation as people read it: the key of a computation among its arguments becomes that
# computation, and the `ItemKey` of a value becomes its id.
readable(workspace::Workspace, x::ComputationKey) = readable(workspace, public(workspace, x))
readable(workspace::Workspace, x::ItemKey) = workspace.catalog.ids[workspace.catalog.idkey[x]]
readable(workspace::Workspace, x::Computation) = Computation(x.f, map(v -> readable(workspace, v), x.args), x.settings)
readable(workspace::Workspace, x::Tuple) = map(v -> readable(workspace, v), x)
readable(workspace::Workspace, x::AbstractVector) = holds_keys(x) ? map(v -> readable(workspace, v), x) : x
readable(::Workspace, x) = x
# Whether `x` is a key, or a tuple or a vector that holds one.
holds_keys(x) = x isa Union{ComputationKey,ItemKey}
holds_keys(x::Tuple) = any(holds_keys, x)
holds_keys(x::AbstractVector{T}) where {T} =
    !(isconcretetype(T) && !(T <: Union{ComputationKey,ItemKey,Tuple,AbstractVector})) && any(holds_keys, x)
