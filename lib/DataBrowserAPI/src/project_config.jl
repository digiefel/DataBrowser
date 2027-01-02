# To add a setting, give `ProjectConfig` a field with a docstring, its default and the check of its value, and say in
# `apply_config!` of DataBrowserCore what the workspace does when it changes. The settings screen of a client then shows
# it, with its docstring: the first sentence says what the setting does, and a click shows the others.

"""
    ProjectConfig

The settings of a project. The project gives them with a method of [`config`](@ref), and
`define_project` of DataBrowserRecipes takes them as its keyword `config`:

```julia
ProjectConfig(; save=false, cache_memory_limit="2 GB")
```

While the workspace is open, its settings are at `workspace.config`. Change one there, and the
workspace follows it at once and saves it in the file `databrowser.toml`. At the next opening, a
setting in that file replaces the one that the project gives:

```julia-repl
julia> workspace.config
ProjectConfig:
  save = true
  cache_memory_limit = "1 GB"
  store_write_interval_s = 0.5
  store_write_item_limit = 10000
  store_write_memory_limit = "64 MB"
  plot_transition_s = 0.25

julia> workspace.config.cache_memory_limit = "2 GB"
```

`workspace.config["cache_memory_limit"]` is the same setting, for when its name is a text.

The settings, whose defaults are
`ProjectConfig(; save=true, cache_memory_limit="1 GB", store_write_interval_s=0.5, store_write_item_limit=10_000, store_write_memory_limit="64 MB", plot_transition_s=0.25)`:

$(TYPEDFIELDS)
"""
mutable struct ProjectConfig
    "Whether the workspace saves the project in its folder. With `false`, it only reads that folder, the [`project_folder`](@ref), so each opening starts from the views, the layout and the tags that are there. Until it closes, the workspace keeps its catalog and the values of its stores in a temporary folder. A file that the user saves on purpose, such as code or an exported plot, still goes where the user puts it."
    save::Bool
    "The most data that the *cache* holds: data that has no store, and that a view, a script or a `process` still has to take. When they need more, the workspace drops some of it, and makes it again when needed."
    cache_memory_limit::String
    "The most seconds that a value waits in memory before its `DuckDBStore` writes it to its file."
    store_write_interval_s::Float64
    "The most items whose values wait in memory to be written to the file of a `DuckDBStore`. When more come, the store writes them, and `process` waits meanwhile."
    store_write_item_limit::Int
    "The most memory that the data waiting to be written to the file of a `DuckDBStore` takes, and also the most that the metadata waiting takes. When more come, the store writes them, and `process` waits meanwhile. The labels and the metadata waiting to be written to `catalog.duckdb` have the same limit; when they reach it, the workspace writes them, and the engine waits meanwhile. While writes fail, as on a full disk, a store at the limit drops new data, which is computed again when needed, and an engine at the limit computes only what windows and scripts ask for."
    store_write_memory_limit::String
    "How many seconds a plot takes to turn into that of the next item that the user selects: its lines and axes move to their new places. With 0, the next plot appears at once."
    plot_transition_s::Float64
    ## The function that a workspace calls after each change.
    changed::Any
end
function ProjectConfig(; save=true, cache_memory_limit="1 GB", store_write_interval_s=0.5, store_write_item_limit=10_000,
        store_write_memory_limit="64 MB", plot_transition_s=0.25)
    return ProjectConfig(checked(Val(:save), save), checked(Val(:cache_memory_limit), cache_memory_limit),
        checked(Val(:store_write_interval_s), store_write_interval_s),
        checked(Val(:store_write_item_limit), store_write_item_limit),
        checked(Val(:store_write_memory_limit), store_write_memory_limit),
        checked(Val(:plot_transition_s), plot_transition_s), Returns(nothing))
end

# The value of a setting, or an error that says what it takes.
checked(name::Val{:cache_memory_limit}, value) = (byte_count(value, name); String(value))
checked(name::Val{:store_write_memory_limit}, value) = (byte_count(value, name); String(value))
checked(::Val{:save}, value) = value isa Bool ? value :
    throw(ArgumentError("`save` takes `true` or `false`, not $(repr(value))"))
checked(::Val{:store_write_item_limit}, value) = value isa Integer && value > 0 ? Int(value) :
    throw(ArgumentError("`store_write_item_limit` takes a positive whole number, not $(repr(value))"))
checked(::Val{:store_write_interval_s}, value) = value isa Real && !(value isa Bool) && 0 < value < Inf ? Float64(value) :
    throw(ArgumentError("`store_write_interval_s` takes a number of seconds above 0, not $(repr(value))"))
checked(::Val{:plot_transition_s}, value) = value isa Real && !(value isa Bool) && 0 <= value < Inf ? Float64(value) :
    throw(ArgumentError("`plot_transition_s` takes a number of seconds, 0 or more, not $(repr(value))"))
checked(::Val{name}, _) where {name} =
    throw(ArgumentError("The config of a project has no setting `$name`. It has: $(join(fieldnames(ProjectConfig)[1:end-1], ", "))"))

Base.propertynames(::ProjectConfig) = fieldnames(ProjectConfig)[1:end-1]
function Base.setproperty!(config::ProjectConfig, name::Symbol, value)
    setfield!(config, name, checked(Val(name), value))
    config.changed()
    return value
end
Base.getindex(config::ProjectConfig, name::AbstractString) = getproperty(config, Symbol(name))
Base.setindex!(config::ProjectConfig, value, name::AbstractString) = (setproperty!(config, Symbol(name), value); config)

function Base.show(io::IO, ::MIME"text/plain", config::ProjectConfig)
    print(io, "ProjectConfig:")
    foreach(name -> print(io, "\n  ", name, " = ", repr(getproperty(config, name))), propertynames(config))
end

# A copy, which each workspace changes without changing the config that the project gave.
Base.copy(config::ProjectConfig)::ProjectConfig = ProjectConfig(; (name => getproperty(config, name) for name in propertynames(config))...)

Base.Docs.getdoc(::ProjectConfig) = Base.Docs.doc(ProjectConfig)

# The settings by their names, as `databrowser.toml` takes them.
settings(config::ProjectConfig) = Dict{String,Any}(String(name) => getproperty(config, name) for name in propertynames(config))

# The docstring of the setting `name`, and that of the module `mod` without its first line, which repeats the name. Each is
# empty when there is none.
explanation(::ProjectConfig, name::Symbol)::String = get(only(values(written(@__MODULE__, :ProjectConfig).docs)).data[:fields], name, "")
function explanation(mod::Module)::String
    found = written(mod, nameof(mod), parentmodule(mod))
    found === nothing && return ""
    return strip(replace(join(first(values(found.docs)).text), Regex("^\\s*$(nameof(mod))\\s*\\n") => ""))
end
# What Julia keeps of the docstrings of `name`, a name of the module `owner`, in the module `mod`.
written(mod::Module, name::Symbol, owner::Module=mod) = get(something(Base.Docs.meta(mod; autoinit=false), Dict()), Base.Docs.Binding(owner, name), nothing)

"""
    config(project) -> ProjectConfig

The settings that `project` starts with. The workspace asks for them once, when the project opens.
The default gives every setting its default value. For example, a project that saves nothing defines:

```julia
DataBrowserAPI.config(::MyProject) = ProjectConfig(save=false)
```
"""
config(::AbstractProject)::ProjectConfig = ProjectConfig()

# The bytes of a size such as "1 GB" or "512 MB", the value of the setting `name`.
function byte_count(text, ::Val{name}=Val(:cache_memory_limit))::Int where {name}
    found = text isa AbstractString ? match(r"^\s*(\d+(?:\.\d+)?)\s*(KB|MB|GB)\s*$"i, text) : nothing
    bytes = found === nothing ? 0 : round(Int, parse(Float64, found[1]) * 1024.0^findfirst(==(uppercase(found[2])), ("KB", "MB", "GB")))
    bytes > 0 || throw(ArgumentError("`$name` takes a size above zero, such as \"1 GB\" or \"512 MB\", not $(repr(text))"))
    return bytes
end
