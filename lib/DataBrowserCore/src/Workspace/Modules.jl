# # Modules that switch on and off
#
# A mod with Julia code is a module that adds methods to the functions of DataBrowser, such as a view type with its `output`. The user can switch such a
# module off and on while the workspace is open. Two kinds of module have a switch:
#
# ```text
#     a package gives some of its modules a switch      add_module!("Colors", Colors)          loads with the package
#     a file of the project in the folder `mods`        mods/pulse.jl, with this file name     loads when the workspace opens, or when it is saved for the first time
# ```
#
# `databrowser.toml` keeps which ones are off:
#
# ```toml
# [<name of the project>.modules]
# Colors = false
# ```
#
# ## What off means
#
# Julia can't remove a module, but it can delete methods. So a module that is off keeps its types, functions and data, and none of the methods that it added
# to functions of other modules: nobody else calls its code.
#
# ```text
#     on      widget(RGBf, 1, 0, 0) ──▶ the method of the module Colors ──▶ a color view
#     off     widget(RGBf, 1, 0, 0) ──▶ the method for any function     ──▶ nothing
#     on      the same methods return, and nothing loads again
# ```
#
# A task or a timer that the module started goes on while the module is off, and its data stays in memory.
#
# When a workspace closes, the files in its `mods` switch off, so that the next project of this Julia runs without their methods.
#
# TODO: methods belong to the whole Julia process. If two open workspaces want different modules, the last switch counts for both.

# A module with a switch. `mod` is `nothing` for a file that was not loaded yet, `file` is `nothing` for a module of a package, and `deleted` has the methods
# that return when the user switches the module on. `failed` is true after an error of the file, until a save of the file.
mutable struct Switchable
    mod::Union{Nothing,Module}
    const file::Union{Nothing,String}
    deleted::Vector{Method}
    on::Bool
    failed::Bool
end
# The modules for all workspaces of this Julia: those of packages by their names, and those of projects by the paths of their files.
const MODULES = Base.Lockable(Dict{String,Switchable}())

"""
    add_module!(name, mod)

Give the module `mod` of a package a switch with the name `name`. A package calls this in its `__init__`. The module is on until a workspace has it off.
"""
function add_module!(name::AbstractString, mod::Module)::Nothing
    found = @lock MODULES get!(() -> Switchable(mod, nothing, [], true, false), MODULES[], name)
    found.mod === mod || error("The package of $(found.mod) has a module with the name '$name' already")
    return nothing
end

# `workspace.modules` holds the modules that a user can switch off, each with whether it is on: those of the loaded packages by their
# names, and each Julia file in the folder `mods` of the project by its file name, such as `"pulse.jl"`:
#
# ```julia
# workspace.modules                      # "Colors" => true, "Numbers" => true, ...
# workspace.modules["Colors"] = false    # :crimson has no color picker now
# ```
Base.keys(modules_of::Contents{:modules})::Vector{String} = sort!(collect(keys(modules(modules_of.workspace.folder))))
field(modules_of::Contents{:modules}, name::AbstractString)::Bool = modules(modules_of.workspace.folder)[name]

# The modules of the project in `folder`, with whether each is on.
function modules(folder::String)::Dict{String,Bool}
    mods = joinpath(folder, "mods")
    return @lock MODULES begin
        ## A file that went away before it loaded.
        filter!(((_, found),) -> found.mod !== nothing || isfile(found.file), MODULES[])
        for file in (isdir(mods) ? readdir(mods; join=true) : [])
            endswith(file, ".jl") && get!(() -> Switchable(nothing, file, [], false, false), MODULES[], file)
        end
        Dict(basename(key) => found.on for (key, found) in MODULES[] if found.file === nothing || dirname(found.file) == mods)
    end
end

# Switch off the modules of a project in `folder` whose names are in `off`, and the others of `names` on, which loads their files in `mods`.
function open_modules!(folder::String, off::Set{String}, names=keys(modules(folder)))::Nothing
    for name in sort!(collect(names))
        try
            switch!(folder, name, !(name in off))
        catch error
            @error "The module $name of $folder failed to load" exception = (error, catch_backtrace())
        end
    end
    return nothing
end

# Switch the files in `mods` off when the workspace of `folder` closes. The settings stay, so they are on again in the next session.
close_modules!(folder::String)::Nothing = foreach(name -> endswith(name, ".jl") && switch!(folder, name, false), keys(modules(folder)))

# Switch a module on or off, as the user or a client asks, and keep it for the next session.
function change!(workspace::Workspace, modules_of::Contents{:modules}, name::AbstractString, on::Bool)::Nothing
    views = workspace.view_table
    haskey(modules_of, name) || error("The workspace has no module '$name'")
    try
        switch!(workspace.folder, String(name), on)
        @lock views.lock begin
            on ? delete!(views.modules_off, String(name)) : push!(views.modules_off, String(name))
            views.unsaved = true
        end
    finally
        modules_changed!(views)
        notify(views.changed)
    end
    return nothing
end

# A module can hold the kind and the label of a view, so the table `views` can read otherwise too.
modules_changed!(views::Views)::Nothing = (@lock(views.lock, foreach(address -> raise!(views, address), ("modules", "views"))); notify(views.event); nothing)

# Follow the folder `mods`, so that a new Julia file in it loads when it is saved. Until this folder exists, follow the folder of the project, where it can appear.
function follow_modules(workspace::Workspace)::Nothing
    mods = joinpath(workspace.folder, "mods")
    isdir(mods) || follow_file(workspace, "files/")
    isdir(mods) || return nothing
    follow_file(workspace, "files/mods/")
    ## These files can be older than the following, as when the user saves one while the workspace opens.
    track_task!(workspace, Threads.@spawn load_new_modules!(workspace))
    return nothing
end

# The file or the folder at `path` changed. If it is the folder `mods` or a Julia file in it, load the files that did not load yet. Revise loads a later change of a file.
function module_saved!(workspace::Workspace, path::String)::Nothing
    views, mods = workspace.view_table, joinpath(workspace.folder, "mods")
    if path == mods && isdir(mods)
        follow_modules(workspace)
        @lock views.lock raise!(views, "files/mods/")
        notify(views.event)
    elseif dirname(path) == mods && endswith(path, ".jl")
        @lock MODULES haskey(MODULES[], path) && (MODULES[][path].failed = false)
        load_new_modules!(workspace)
    end
    return nothing
end

# Load the files in `mods` that did not load yet, except those that the user switched off and those that failed since their last save.
function load_new_modules!(workspace::Workspace)::Nothing
    views, folder = workspace.view_table, workspace.folder
    off = @lock views.lock copy(views.modules_off)
    is_new(name) = endswith(name, ".jl") && !(name in off) && !MODULES[][joinpath(folder, "mods", name)].failed
    new = @lock MODULES String[name for (name, on) in modules(folder) if !on && is_new(name)]
    isempty(new) && return nothing
    ## A text editor can write a file in several steps.
    sleep(FILE_SETTLES)
    (@atomic views.closed) && return nothing
    Base.invokelatest(open_modules!, folder, off, new)
    modules_changed!(views)
    return nothing
end

# Switch the module `name` of the project in `folder` on or off.
function switch!(folder::String, name::String, on::Bool)::Nothing
    @lock MODULES begin
        found = MODULES[][endswith(name, ".jl") ? joinpath(folder, "mods", name) : name]
        found.on == on && return nothing
        if on && found.mod === nothing
            found.failed = true
            found.mod = load_module(found.file)
            found.failed = false
        elseif on
            keep_off!()
            ## Julia has no public function for this. The method keeps its compiled code.
            foreach(method -> ccall(:jl_method_table_insert, Cvoid, (Any, Any, Ptr{Cvoid}), Core.methodtable, method, C_NULL), found.deleted)
            empty!(found.deleted)
        else
            found.deleted = take_methods!(found.mod)
        end
        found.on = on
    end
    ## Each workspace checks its code at once, and draws its views again.
    Threads.atomic_add!(CODE_LOADS, 1)
    return nothing
end

# Delete the methods that a module got while it is off, as after a save of its file. They return with the module, in place of those with the same signature.
# TODO: a method that the user removes from the file of a module that is off returns with the module, until Julia restarts.
function keep_off!()::Nothing
    @lock MODULES begin
        OFF_CHECKED[] == Base.get_world_counter() && return nothing
        for found in values(MODULES[])
            (found.on || found.mod === nothing) && continue
            new = take_methods!(found.mod)
            filter!(old -> all(method -> method.sig != old.sig, new), found.deleted)
            append!(found.deleted, new)
        end
        OFF_CHECKED[] = Base.get_world_counter()
    end
    return nothing
end
# The world age of Julia at the last call of `keep_off!`: a new method raises it. The lock of `MODULES` guards it.
const OFF_CHECKED = Ref{UInt}(0)

# Delete the methods that `mod` added to functions of other modules, and return the newest one of each signature. After an
# edit of a method, the old one stays in Julia's table, and once the new one is deleted, Julia calls the old one again.
# So this deletes methods until none is left.
function take_methods!(mod::Module)::Vector{Method}
    taken = Method[]
    while true
        live = added_methods(mod)
        isempty(live) && return taken
        foreach(Base.delete_method, live)
        append!(taken, filter(method -> all(newer -> newer.sig != method.sig, taken), live))
    end
end

# The methods that `mod`, or a module in it, added to functions of other modules.
function added_methods(mod::Module)::Vector{Method}
    inside(other) = other === mod || (parentmodule(other) !== other && inside(parentmodule(other)))
    world, found = Base.get_world_counter(), Method[]
    Base.visit(Core.methodtable) do method
        inside(method.module) || return
        ## A type of the module has a function of its own: its constructors stay.
        T = Base.unwrap_unionall(first(Base.unwrap_unionall(method.sig).parameters))
        T = T isa DataType && T.name === Base.typename(Type) ? Base.unwrap_unionall(first(T.parameters)) : T
        T isa DataType && inside(T.name.module) && return
        live = Base._methods_by_ftype(method.sig, -1, world)
        live !== nothing && any(match -> match.method === method, live) && push!(found, method)
    end
    ## Julia's table holds a method again each time it returns.
    return unique!(found)
end

# Load the module in `file`. Revise then follows the file, so a saved edit counts at once.
function load_module(file::String)::Module
    ## A function sees the modules that other files define only in a new call.
    before = Base.invokelatest(modules_in, Main)
    added() = setdiff(Base.invokelatest(modules_in, Main), before)
    try
        ## `includet` of Revise prints an error of the file instead of throwing it.
        Base.include(Main, file)
        found = added()
        length(found) == 1 || error("$file has $(length(found)) new modules, and a file in `mods` holds one")
        Revise.track(Main, file)
        return only(found)
    catch
        ## The methods from before the error go away again. The next save loads the whole file.
        foreach(take_methods!, added())
        rethrow()
    end
end
modules_in(mod::Module) = Module[x for name in names(mod; all=true) if isdefined(mod, name) for x in (getglobal(mod, name),) if x isa Module && x !== mod && parentmodule(x) === mod]

# One row for each module, sorted by name: its name, whether it is on, and its docstring, which is empty for a file that did not load yet.
function read_address(workspace::Workspace, ::Val{:modules}; range=nothing, columns=nothing, _...)
    found = sort!(collect(modules(workspace.folder)))
    about(name) = @lock MODULES let mod = MODULES[][endswith(name, ".jl") ? joinpath(workspace.folder, "mods", name) : name].mod
        mod === nothing ? "" : explanation(mod)
    end
    return part((; name=String[first(row) for row in found], on=Bool[last(row) for row in found], about=String[about(first(row)) for row in found]); rows=range, columns)
end

# ## The JavaScript of a package
#
# The views of a package have renderers in JavaScript, as a mod in the folder `mods` has. The package gives its file here, and each client loads it as such a mod.

# The path of the file of each package, by the name of the package.
const PACKAGE_RENDERERS = Base.Lockable(Dict{String,String}())

"""
    add_renderers!(name, path)

Let every client load the JavaScript file at `path`, which draws the views of the package `name`, as it loads a mod of the project. A package calls this in its `__init__`. The
default export of the file is a mod, or a list of mods.
"""
add_renderers!(name::AbstractString, path::AbstractString)::Nothing = (@lock PACKAGE_RENDERERS PACKAGE_RENDERERS[][name] = path; nothing)

function read_address(::Workspace, ::Val{:mods}; range=nothing, columns=nothing, _...)
    mods = @lock PACKAGE_RENDERERS sort!(collect(PACKAGE_RENDERERS[]))
    return part((; name=String[name for (name, _) in mods], source=String[Base.read(path, String) for (_, path) in mods]); rows=range, columns)
end
