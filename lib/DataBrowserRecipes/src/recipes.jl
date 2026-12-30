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
One plot that `register_plot!` added: the `kind` of the items it draws, its `label`, its
`setup` and `draw` callbacks, and the line of the call that `registered` it.
"""
struct PlotRecipe
    kind::Symbol
    label::String
    setup::Function
    draw::Function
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

# What `process` gives is kept in the `DuckDBStore` of the project, so it stays available when the
# workspace opens again. What `read` gives, and every other value, is kept in the default store.
DataBrowserAPI.storage(project::Project, ::Type{<:Union{RegisteredDataItem{<:Any,<:Processed},NamedCollection{<:Any,<:Processed}}}, folder) =
    DuckDBStore(joinpath(folder, "$(project.name).values.duckdb"))
DataBrowserAPI.config(project::Project) = project.config
DataBrowserAPI.commands(project::Project)::Vector{Command} = copy(project.commands)
# A tree groups the items by their collections.
DataBrowserAPI.groupby(::Project, ::Type{<:NamedCollection}) = true
