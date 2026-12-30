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
    store::Bool
    ## The module and the line of the project's code that registered the recipe.
    mod::Module
    registered::LineNumberNode
end

"""
One plot that `register_plot!` added: the `kind` of the items it draws, its `label`, and its
`setup` and `draw` callbacks.
"""
struct PlotRecipe
    kind::Symbol
    label::String
    setup::Function
    draw::Function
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
    store::Bool
end

"""
A project made of registrations: the `read` and `process` methods of its type run the callbacks
given to `register_item!` and `register_collection!`, `plots` holds the plots of
`register_plot!`, which DataBrowserPlots shows once it is loaded, and `commands` holds the commands
of `register_command!`.

`recipes` keeps the order of registration, in which `read` asks the `detect` callbacks: the first
that accepts a source item wins.

`folder` holds the saved data of the project, `sources` the origins of its source items, and `config`
the settings that it starts with.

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
    plots::Vector{PlotRecipe}
    commands::Vector{Command}
    config::ProjectConfig
end

# The values of the registrations with `store=true` go to the `DuckDBStore` of the project. Every other
# value has no store, so the workspace computes it again when something needs it later.
DataBrowserAPI.storage(project::Project, ::Type{<:RegisteredDataItem{K,S}}, folder) where {K,S<:Stage} =
    any(r -> r.kind === K && saves(r, S), project.recipes) ? values_store(project, folder) : nothing
DataBrowserAPI.storage(project::Project, ::Type{NamedCollection{L,S}}, folder) where {L,S<:Stage} =
    any(r -> r.level === L && saves(r, S), project.collections) ? values_store(project, folder) : nothing

values_store(project::Project, folder)::DuckDBStore = DuckDBStore(joinpath(folder, "$(project.name).values.duckdb"))

# Whether the registration `r` saves its values of a stage: those that its callbacks gave, or those of
# `read` when `process` runs no callbacks on them.
saves(r::Union{ItemRecipe,CollectionRecipe}, ::Type{<:Processed})::Bool = r.store
saves(r::ItemRecipe, ::Type{Read})::Bool = r.store && !has_callbacks(r)
saves(::Union{ItemRecipe,CollectionRecipe}, ::Type{<:Stage})::Bool = false

DataBrowserAPI.config(project::Project) = project.config
DataBrowserAPI.commands(project::Project)::Vector{Command} = copy(project.commands)
# A tree groups the items by their collections.
DataBrowserAPI.groupby(::Project, ::Type{<:NamedCollection}) = true
