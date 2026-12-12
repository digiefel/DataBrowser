"""
One registered item pipeline: the callbacks given to `register_item!`, and the module and the line
of the code that registered them. `define!` makes the methods of the registration from it, and
registering the same kind again replaces the recipe and its methods.
"""
struct ItemRecipe
    kind::Symbol
    detect
    read
    expand
    process
    analyze
    label
    collection
    id
    eager::Bool
    ## The module and the line of the project's code that registered the recipe.
    mod::Module
    registered::LineNumberNode
end

"""
The callbacks that run in every collection of one level, over the items below it of one kind, or of
every kind when `members` is `nothing`.
"""
struct CollectionRecipe
    level::Symbol
    members::Union{Nothing,Symbol}
    process
    analyze
    eager::Bool
end

"""
A project made of registrations: the `read` and `process` methods of its type run the callbacks
given to `register_item!` and `register_collection!`. Plots are registered with `DataBrowserPlots`.

`recipes` keeps the order of registration, in which `read` asks the `detect` callbacks: the first
that accepts a source item wins.

`folder` holds the saved data of the project, and `sources` the origins of its source items.

`values` is the file of the `DuckDBStore` that keeps the values of the project, so they stay
available when the workspace opens again. An item that `read` gives is not kept, unless the
`process` or `analyze` of an `eager` registration takes it: a view that needs it reads its source
item again.

`Name` is the name of the project as a `Symbol`. The registrations define methods for
`Project{Name}`, so projects with different names have methods of their own, while projects with
the same name share them: the latest registration into any of them decides what they run.
"""
mutable struct Project{Name} <: AbstractProject
    name::String
    description::String
    folder::String
    sources::Vector{AbstractDataSource}
    recipes::Vector{ItemRecipe}
    collections::Vector{CollectionRecipe}
    values::String
end

DataBrowserAPI.storage(project::Project, ::Type) = DuckDBStore(project.values)
# An item that `read` gives is not kept: a `:made` item of a registration without `process` and
# `analyze`, and a `:read` item, unless an `eager` registration processes it during the scan.
# TODO: not even that one, once the engine runs the `process` that takes it while it is in memory;
# today a scan reads every source item first, so the `process` would read it again.
function DataBrowserAPI.storage(project::Project, ::Type{<:RegisteredDataItem{K,S}}) where {K,S}
    at = findfirst(r -> r.kind === K, project.recipes)
    at === nothing && return DuckDBStore(project.values)
    recipe = project.recipes[at]
    from_read = S === :read ? !recipe.eager : S === :made && recipe.process === recipe.analyze === nothing
    return from_read ? nothing : DuckDBStore(project.values)
end
# The groups of the source and of its source items take nothing to make again.
DataBrowserAPI.storage(::Project, ::Type{<:Union{SourceGroup,SourceItemGroup}}) = nothing
# A tree groups the items by their collections at first, and a person can also group them by the
# folders and the files that hold them.
DataBrowserAPI.groupby(::Project, ::Type{<:NamedCollection}) = true
