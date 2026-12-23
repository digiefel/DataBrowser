# Tags on the items of a workspace.
#
# The tags live in `tags.txt` in the folder of the workspace, in the sections of its project, and
# every change is written to that file at once, under the lock of the shared state. The file names
# an item by its public id.

# The tags of `project` in the `tags.txt` of `folder`, and why the file could not be read, if so.
function tags(project::AbstractProject, folder::String)::@NamedTuple{tags::TagState, tags_error::String}
    state = try
        Tags.load(folder, project_name(project))
    catch error
        error isa Union{Tags.TagsParseError,Base.IOError} || rethrow()
        return (tags=TagState(), tags_error=sprint(showerror, error))
    end
    ## A name that the file assigns without defining it becomes a tag with the default properties.
    assigned = Set{String}()
    foreach(names -> union!(assigned, names), values(state.assignments))
    defined = Set(tag.name for tag in state.catalog)
    append!(state.catalog, Tag.(sort!(collect(setdiff(assigned, defined)))))
    return (tags=state, tags_error="")
end

"""
    tags(workspace) -> Vector{Tag}
    tags(workspace, item) -> Vector{Tag}

The tags defined in a workspace, or the tags of one item, with the highest priority first. Give an
item as its public id, or as a data item.
"""
tags(workspace::Workspace)::Vector{Tag} = copy((@atomic workspace.shared).tags.catalog)
tags(workspace::Workspace, item::Union{AbstractString,AbstractDataItem})::Vector{Tag} =
    tags((@atomic workspace.shared).tags, item)

# The tags of one item in `state`, with the highest priority first.
function tags(state::TagState, item::Union{AbstractString,AbstractDataItem})::Vector{Tag}
    names = get(state.assignments, tag_key(item), ())
    return isempty(names) ? Tag[] : sort!(filter(tag -> tag.name in names, state.catalog); by=tag -> -tag.priority)
end

"""
    items(workspace, tag::Tag) -> Vector{String}
    items(workspace, !tag) -> Vector{String}

The ids of the values of a workspace that have a tag, or with `!`, of the values that do not have
it.

    items(workspace, !Tag("bad"))
"""
function items(workspace::Workspace, tag::Tag)::Vector{String}
    name = tag_name(workspace, tag)
    return filter(x -> any(found -> found.name == name, tags(workspace, x)), items(workspace))
end

function items(workspace::Workspace, condition::Untagged)::Vector{String}
    name = tag_name(workspace, condition.tag)
    return filter(x -> !any(found -> found.name == name, tags(workspace, x)), items(workspace))
end

"""The name of an item in `tags.txt`: its public id. An item is given as its id, or a data item."""
tag_key(item::AbstractString)::String = String(item)
tag_key(item::AbstractDataItem)::String = id(item)

"""The name of a defined tag, given the tag or its name."""
function tag_name(workspace::Workspace, tag::Union{Tag,AbstractString})::String
    name = tag isa Tag ? tag.name : String(tag)
    defined = [tag.name for tag in (@atomic workspace.shared).tags.catalog]
    name in defined || error(
        "This workspace has no tag named \"$name\". Define it with `tag!(workspace, Tag(\"$name\"))`." *
        (isempty(defined) ? "" : " Its tags are: " * join(defined, ", ") * "."))
    return name
end

"""Apply `change` to a copy of the tags of a workspace, write it to `tags.txt` when the workspace saves, and share it."""
function change_tags!(change::Function, workspace::Workspace)::Nothing
    share!(workspace) do shared
        isempty(shared.tags_error) ||
            error("Tags cannot change until tags.txt is fixed: $(shared.tags_error)")
        state = deepcopy(shared.tags)
        change(state)
        saves(workspace) && Tags.save(workspace.folder, project_name(workspace.project), state)
        (; tags=state)
    end
end

"""
    tag!(workspace, tag::Tag)
    tag!(workspace, keys, tag)

Define a tag in a workspace, or put a defined tag on items.

`tag!(workspace, Tag("leaky"; color="ffaa00"))` defines the tag, or replaces the colour and
priority of the tag with that name.

`tag!(workspace, keys, tag)` puts the tag on one item, or on each one of a list. Give an item as its
public id, or as a data item. Give the tag or its name.
"""
function tag!(workspace::Workspace, tag::Tag)::Nothing
    change_tags!(workspace) do state
        index = findfirst(defined -> defined.name == tag.name, state.catalog)
        index === nothing ? push!(state.catalog, tag) : (state.catalog[index] = tag)
    end
end

function tag!(workspace::Workspace, keys::AbstractVector, tag::Union{Tag,AbstractString})::Nothing
    name = tag_name(workspace, tag)
    change_tags!(workspace) do state
        for key in keys
            push!(get!(() -> Set{String}(), state.assignments, tag_key(key)), name)
        end
    end
end

tag!(
    workspace::Workspace, key::Union{AbstractString,AbstractDataItem},
    tag::Union{Tag,AbstractString},
)::Nothing = tag!(workspace, [key], tag)

"""
    untag!(workspace, keys, tag)
    untag!(workspace, tag)

Take a tag off items, or remove a tag from a workspace.

`untag!(workspace, keys, tag)` takes the tag off one key or off each key of a list.

`untag!(workspace, tag)` removes the definition of the tag and takes it off everything.
"""
function untag!(workspace::Workspace, keys::AbstractVector, tag::Union{Tag,AbstractString})::Nothing
    name = tag_name(workspace, tag)
    change_tags!(workspace) do state
        for key in keys
            row = tag_key(key)
            names = get(state.assignments, row, nothing)
            names === nothing && continue
            delete!(names, name)
            isempty(names) && delete!(state.assignments, row)
        end
    end
end

untag!(
    workspace::Workspace, key::Union{AbstractString,AbstractDataItem},
    tag::Union{Tag,AbstractString},
)::Nothing = untag!(workspace, [key], tag)

function untag!(workspace::Workspace, tag::Union{Tag,AbstractString})::Nothing
    name = tag_name(workspace, tag)
    change_tags!(workspace) do state
        filter!(defined -> defined.name != name, state.catalog)
        foreach(names -> delete!(names, name), values(state.assignments))
        filter!(row -> !isempty(last(row)), state.assignments)
    end
end
