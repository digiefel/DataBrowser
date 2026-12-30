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

# The tags of one item in `state`, with the highest priority first.
function tags(state::TagState, item::AbstractString)::Vector{Tag}
    names = get(state.assignments, item, ())
    return isempty(names) ? Tag[] : sort!(filter(tag -> tag.name in names, state.catalog); by=tag -> -tag.priority)
end

# ## Reading and changing tags
#
# `workspace.tags` holds the tags of a workspace by their names, and each assignment changes the tags in every client too:
#
# ```julia
# workspace.tags["<tag name>"] = Tag("<tag name>"; color="ffaa00")    # adds the tag, or gives it another color and priority
# workspace["tags/<tag name>/items"] = ["<item id>", "<item id>"]     # puts it on these items, and takes it off all others
# workspace["items/<item id>/tags"] = ["<tag name>"]                  # gives one item these tags, and takes off all others
# delete!(workspace.tags, "<tag name>")                               # removes the tag, also from the items
# ```

# A tag in the workspace, whose address continues to its items.
struct TagOf
    name::String
end
tag_state(workspace::Workspace)::TagState = (@atomic workspace.shared).tags
Base.keys(tags_of::Contents{:tags})::Vector{String} = [tag.name for tag in tag_state(tags_of.workspace).catalog]
field(tags_of::Contents{:tags}, name::AbstractString) = (check_tags(tag_state(tags_of.workspace), [name]); TagOf(name))
reached(walk::Walk, x::TagOf) = Some(only(filter(tag -> tag.name == x.name, tag_state(walk.workspace).catalog)))
function entered(walk::Walk, x::TagOf, name::AbstractString)
    name == "items" || return Some(field(something(reached(walk, x)), name))
    assignments = tag_state(walk.workspace).assignments
    return Some(filter(id -> x.name in get(assignments, id, ()), keys(walk.workspace.items)))
end

function change!(workspace::Workspace, ::Contents{:tags}, name::AbstractString, tag::Tag)::Nothing
    tag.name == name || error("The tag at 'tags/$name' cannot have the name '$(tag.name)'")
    change_tags!(workspace) do state
        index = findfirst(defined -> defined.name == name, state.catalog)
        index === nothing ? push!(state.catalog, tag) : (state.catalog[index] = tag)
    end
end
# The items of a tag, and the tags of an item.
function change!(workspace::Workspace, tag::TagOf, part::AbstractString, ids::AbstractVector{<:AbstractString})::Nothing
    part == "items" || error("'$part' of a tag cannot change alone")
    change_tags!(workspace) do state
        take_off!(state, tag.name)
        foreach(id -> push!(get!(Set{String}, state.assignments, id), tag.name), ids)
    end
end
function change!(workspace::Workspace, item::ItemOf, part::AbstractString, names::AbstractVector{<:AbstractString})::Nothing
    part == "tags" || error("The '$part' of an item cannot change: the project gives it")
    change_tags!(workspace) do state
        check_tags(state, names)
        isempty(names) ? delete!(state.assignments, item.id) : (state.assignments[item.id] = Set{String}(names))
    end
end
function Base.delete!(tags_of::Contents{:tags}, name::AbstractString)
    change_tags!(tags_of.workspace) do state
        check_tags(state, [name])
        filter!(tag -> tag.name != name, state.catalog)
        take_off!(state, name)
    end
    return tags_of
end
function take_off!(state::TagState, name::AbstractString)
    foreach(names -> delete!(names, name), values(state.assignments))
    return filter!(row -> !isempty(last(row)), state.assignments)
end
check_tags(state::TagState, names) = for name in names
    any(tag -> tag.name == name, state.catalog) || error("The workspace has no tag '$name'")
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
