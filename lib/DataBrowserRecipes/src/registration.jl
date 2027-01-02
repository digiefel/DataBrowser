"""Count with a pluralized noun, e.g. `1 plot`, `3 plots`."""
_plural(n::Integer, word::AbstractString)::String = "$n $word" * (n == 1 ? "" : "s")

Base.show(io::IO, project::Project) =
    print(io, "Project(\"$(project.name)\", ", _plural(length(project.recipes), "item kind"), ")")

function Base.show(io::IO, ::MIME"text/plain", project::Project)
    print(io, "Project \"$(project.name)\"")
    isempty(project.description) || print(io, " · ", project.description)

    print(io, "\n  ", _plural(length(project.recipes), "item kind"))
    isempty(project.recipes) || print(io, " (detection order):")
    pad = isempty(project.recipes) ? 0 : maximum(length(string(r.kind)) for r in project.recipes)
    for recipe in project.recipes
        optional = [name for (name, f) in
            (("expand", recipe.expand), ("process", recipe.process),
             ("analyze", recipe.analyze), ("label", recipe.label),
             ("collection", recipe.collection), ("id", recipe.id))
            if f !== nothing]
        recipe.store && push!(optional, "store")
        steps = isempty(optional) ? "" : " · " * join(optional, " · ")
        print(io, "\n    ", rstrip(rpad(string(recipe.kind), pad) * steps))
    end

    print(io, "\n  ", _plural(length(project.collections), "collection recipe"))
    isempty(project.collections) || print(io, ":")
    for recipe in project.collections
        callbacks = [name for (name, f) in (("process", recipe.process), ("analyze", recipe.analyze)) if f !== nothing]
        recipe.store && push!(callbacks, "store")
        members = recipe.members === nothing ? "" : " ($(recipe.members))"
        print(io, "\n    ", recipe.level, members, " · ", join(callbacks, " · "))
    end
end

"""
    define_project(name; sources, description="", config=ProjectConfig()) -> project

Create the project `name`, which reads its source items from `sources`. Each of them is the path of
a folder, or any other source, such as a [`DirectorySource`](@ref DataBrowserSources.DirectorySource)
with a name of its own. Register the items and the collections of the project afterwards, then open
it with `open_workspace`.

```julia
project = define_project("traces"; sources=["~/campaign/measurements", "~/campaign/simulations"])
register_item!(project, :trace; read=read_trace)
workspace = open_workspace(project)
```

The saved data of the project stays in the folder of the Julia environment that is active when the
project is defined, whichever environment is active later. Each project of that folder has a name of
its own.

The workspace saves the metadata of the items there, so the items appear at once when it opens again.
Their data is not saved: when a view or a script needs the data of an item, the workspace runs `read`
and `process` again. To save the results of a slow callback too, give its registration `store=true`.
They go to the file `<name>.values.duckdb` in the same folder.

With `config=ProjectConfig(save=false)`, the project saves nothing: each opening starts from the views
and the tags in the folder, and the changes last until the workspace closes. [`ProjectConfig`](@ref)
lists the other settings.

Each registration defines methods of `read`, `process` and `label` for the type of the project,
which holds the name of the project. So projects with the same name share these methods. Also, a
function that registers and then calls these methods itself needs `@invokelatest`, as for any
method defined while the function runs.
"""
function define_project(name::AbstractString; sources::AbstractVector, description::AbstractString="",
        config::ProjectConfig=ProjectConfig())::Project
    (isempty(name) || occursin(r"[/\\\0]", name)) &&
        throw(ArgumentError("The name of a project is part of the name of its file of values, so it cannot be $(repr(name))"))
    folder = dirname(Base.active_project())
    return Project{Symbol(name)}(
        String(name),
        String(description),
        folder,
        AbstractDataSource[source isa AbstractString ? DirectorySource(source) : source for source in sources],
        ItemRecipe[],
        CollectionRecipe[],
        PlotRecipe[],
        Command[],
        config,
    )
end

const UNNAMED_ITEM_REGISTRATION = Symbol("#unnamed")

"""
    register_item!(project, [kind]; read, detect, expand, process, analyze, label, id, collection, eager=false, store=false) -> project

Register or replace one item pipeline: the callbacks that make the items of `kind` from source
items, such as files. `read` is the only required callback. The callbacks after `read` receive the
data and the metadata of an item.

- `detect(source_item)` returns whether the pipeline reads the source item. The default accepts
  every source item. The first pipeline in the order of registration whose `detect` accepts a source
  item reads it. A source item that no pipeline accepts gives no item.
- `read(source_item)` returns the data of the source item, or `(data=..., metadata=...)`. The
  metadata of the item also holds the metadata of the source item, such as `:filename` for a file.
  The item has the id of the source item, such as `measurements/a.csv`.
- `expand(data, metadata)` returns a vector of entries, each data or `(data=..., metadata=...)`, for
  a source item that holds several items, such as a file with a table for each channel. Each entry
  is an item, with the metadata of `read` and its own, and the source item is no item. `expand` runs
  right after `read`.
- `id(data, metadata)` returns the key of an entry, such as its channel number, so that the entry
  keeps its id when the order of the entries changes. The default is the position of the entry.
  The id of an entry is the id of its source item, the kind and the key, such as
  `measurements/a.csv#trace:2`.
- `process(data, metadata)` returns new data for the item.
- `analyze(data, metadata)` runs right after `process` on the processed data, and returns metadata
  that the processed item gets.
- `label(data, metadata)` returns the label of the item. It runs when the item is created, and again
  after `process` and `analyze` with the metadata they added, so a label can show analysis results
  once they exist.
- `collection(data, metadata)` returns a named tuple that names the collections of the item from the
  top level down, such as `(wafer = metadata[:wafer], device = metadata[:device])`.
  [`register_collection!`](@ref) registers the callbacks that run in the collections of a level.
  Without `collection`, the item is in no collection. The collections of the top level are in the
  group of the source. A tree view groups the items by their collections.

With `eager=true`, the `process` and `analyze` callbacks run as soon as the item is read, and the
items take the results of their collections at once. Otherwise they run when the browser shows an
item or a script asks for it.

With `store=true`, the workspace saves the processed items in a file, so a slow `process` doesn't run
again when the workspace opens again:

```julia
register_item!(project, :map; read=read_map, process=slow_fit, store=true)
```

Without `process` and `analyze`, the workspace saves the items that `read` gives. An item whose data
can't be saved, such as an open file, shows an error. A changed `store` takes effect when the
workspace opens again.

Returned metadata may be a dictionary, named tuple, single pair, or any iterable accepted
by `Dict`. Keys are converted to symbols and values must be supported metadata values.

Calling the unnamed form again replaces the project's unnamed registration. Calling the named form
again with the same name replaces that registration in place.
"""
function register_item!(
    project::Project,
    kind::Symbol;
    read,
    detect=Returns(true),
    expand=nothing,
    process=nothing,
    analyze=nothing,
    label=nothing,
    id=nothing,
    collection=nothing,
    eager::Bool=false,
    store::Bool=false,
)::Project
    mod, line = caller()
    recipe = ItemRecipe(
        kind, detect, read, expand, process, analyze, label, collection, id, eager, store, mod, line)
    index = findfirst(r -> r.kind === kind, project.recipes)
    index === nothing ? push!(project.recipes, recipe) : (project.recipes[index] = recipe)
    define!(project, recipe)
    define!(project, mod, line)
    return project
end

function register_item!(project::Project; kwargs...)::Project
    return register_item!(project, UNNAMED_ITEM_REGISTRATION; kwargs...)
end

"""
    register_collection!(project, level; members=nothing, process=nothing, analyze=nothing, eager=false, store=false) -> project

Register the callbacks that run in every collection of one level, such as `:device`: a level that
the `collection` callback of [`register_item!`](@ref) names.

`process(data, metadata)` receives the data and the metadata of the items below the collection, as
vectors, and returns new data for each item, in the same order. `analyze(data, metadata)` receives
the data that `process` returned and the metadata of the items, and returns metadata for each item,
in the same order. A value that is the same for every item, such as the number of items, is
repeated in each item's metadata. When collections of two levels give an item new data, or
metadata under the same name, the higher level wins.

`members` limits both callbacks to the items of one registration, such as `:trace`; by default they
receive every item below the collection. Registering the same level and `members` again replaces
the callbacks.

With `eager=true`, the callbacks run as soon as the items below the collection are ready, and in
the collections of the level as soon as the collection above has its results. Otherwise they run
when the browser shows the collection or an item below it, or a script asks for it.

With `store=true`, the workspace saves the results of the callbacks for the items below each
collection. Without it, when the workspace opens again and a view or a script asks for one of these
items, the callbacks run again, and they need the data of every item below the collection.

Each collection is a group whose members are the collections and the items directly below it. Its id
names its levels from the top down: `wafer:W1/device:A` for `(wafer = "W1", device = "A")`.
"""
function register_collection!(
    project::Project,
    level::Symbol;
    members::Union{Nothing,Symbol}=nothing,
    process=nothing,
    analyze=nothing,
    eager::Bool=false,
    store::Bool=false,
)::Project
    mod, line = caller()
    recipe = CollectionRecipe(level, members, process, analyze, eager, store)
    index = findfirst(r -> r.level === level && r.members === members, project.collections)
    index === nothing ? push!(project.collections, recipe) : (project.collections[index] = recipe)
    define!(project, mod, line)
    return project
end

"""
    register_plot!(project, kind; label, setup, draw) -> project

Add a plot for the items of `kind`, a kind of `register_item!` or a level of `register_collection!`,
shown in the browser as `label`. With DataBrowserPlots loaded, as `using DataBrowser` does, a plot
view offers it for these items.

`setup(data, metadata)` creates the figure, and `draw(data, metadata, figure)` draws into it. As in
the callbacks of `register_collection!`, `data` and `metadata` are vectors with one entry for each
item to plot, in the order of the selection. `metadata[i]` is the metadata of the item as a
`Dict{Symbol,Any}`.

This example draws one line per item, using the `x` and `y` columns of its data and the metadata
`device` of each item:

```julia
register_plot!(project, :series; label="X–Y",
    setup = (data, metadata) -> Figure(),
    draw = function (data, metadata, figure)
        axis = Axis(figure[1, 1])
        for (d, m) in zip(data, metadata)
            lines!(axis, d.x, d.y; label=m[:device])
        end
    end)
```

A plot that shows the label of an item calls the project's own label function, such as the `label`
callback given to `register_item!`, with the data and the metadata of the item.

Registering the same `kind` and `label` again replaces the plot. A window that shows the plot
draws it again when the code of `setup` or `draw` changes, or the code of the project functions
they call, for example when Revise updates a file.
"""
function register_plot!(project::Project, kind::Symbol; label::AbstractString, setup::Function, draw::Function)::Project
    recipe = PlotRecipe(kind, String(label), setup, draw)
    index = findfirst(r -> r.kind === kind && r.label == recipe.label, project.plots)
    index === nothing ? push!(project.plots, recipe) : (project.plots[index] = recipe)
    announce(project, caller()...)
    return project
end

"""
    register_command!(project, name; title=name, run) -> project

Add a command, an action that the user starts from the command palette of DataBrowserLive or with a
key. The palette shows it as `title`, and `run(workspace, view)` does the work. `view` is the view in the
focused window, or `nothing` when that window shows a terminal or a REPL.

This example tags the items that are selected in the view:

```julia
using DataBrowser
using DataBrowser: Tag, members, selection

function tag_good(workspace, view)
    workspace.tags["good"] = Tag("good")
    workspace["tags/good/items"] = union(workspace["tags/good/items"], members(selection(view)))
end
register_command!(project, "tag-good"; title="Tag as good", run=tag_good)
```

To run the command with a key, choose the key with the command "Change keys" of the palette, or
write it in `databrowser.toml`:

```toml
[traces.clients.DataBrowserLive.keys]
"Alt+G" = "tag-good"
```

In Julia, `run_command(workspace, "tag-good"; view)` runs the command, and `workspace.commands`
lists the commands of the project. Registering the same `name` again replaces the command, also
while the workspace is open.
"""
function register_command!(project::Project, name::AbstractString; title::AbstractString=name, run)::Project
    command = Command(name; title, run)
    index = findfirst(c -> c.name == command.name, project.commands)
    index === nothing ? push!(project.commands, command) : (project.commands[index] = command)
    announce(project, caller()...)
    return project
end

# The module and the line of the project's code that called a `register_*!` function: the first
# frame outside this package and Julia's own code. The code at the top level of a script is in
# `Main`.
# TODO: the code at the top level of another module, such as a package, also gives `Main`.
function caller()::Tuple{Module,LineNumberNode}
    for frame in stacktrace(backtrace())
        file = String(frame.file)
        (startswith(file, @__DIR__) || !isabspath(file)) && continue
        x = frame.linfo
        while x isa Union{Core.CodeInstance,Core.MethodInstance}
            x = x.def
        end
        return (x isa Method ? x.module : Main, LineNumberNode(frame.line, frame.file))
    end
    return (Main, LineNumberNode(0, :unknown))
end
