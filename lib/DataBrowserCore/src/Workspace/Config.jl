# The config of a project holds its settings, which `databrowser.toml` keeps in the table `config` of
# the project:
#
# ```toml
# [wafers.config]
# cache_memory_limit = "2 GB"
# ```
#
# A workspace reads them when it opens. To add a setting, give `ProjectConfig` a field, its default
# and the check of its value, and say in `apply_config!` what the workspace does when it changes.

"""
    ProjectConfig

The settings of a project, at `workspace.config`. Change one while the workspace is open, and the
workspace follows it at once and keeps it in the file `databrowser.toml`:

```julia-repl
julia> workspace.config
ProjectConfig:
  cache_memory_limit = "1 GB"

julia> workspace.config.cache_memory_limit = "2 GB"
```

| Setting | Default | Meaning |
|:---|:---|:---|
| `cache_memory_limit` | `"1 GB"` | The most data that the *cache* holds: data that has no store, and that a view, a script or a `process` still has to take. When they need more, the workspace drops some of it, and makes it again when needed. |
| `store_write_interval` | `"0.5 s"` | The longest that a value waits in memory before its `DuckDBStore` writes it to its file. |
| `store_write_item_limit` | `10000` | The most items whose values wait in memory to be written to the file of a `DuckDBStore`. When more come, the store writes them, and `process` waits meanwhile. |
| `store_write_memory_limit` | `"64 MB"` | The most memory that the data waiting to be written to the file of a `DuckDBStore` takes, and also the most that the metadata waiting takes. When more come, the store writes them, and `process` waits meanwhile. The labels and the metadata waiting to be written to `catalog.duckdb` have the same limit; when they reach it, the workspace writes them, and the engine waits meanwhile. |
"""
mutable struct ProjectConfig
    cache_memory_limit::String
    store_write_interval::String
    store_write_item_limit::Int
    store_write_memory_limit::String
    ## The function that a workspace calls after each change.
    changed::Any
end
function ProjectConfig(; cache_memory_limit="1 GB", store_write_interval="0.5 s", store_write_item_limit=10_000,
        store_write_memory_limit="64 MB")
    return ProjectConfig(checked(Val(:cache_memory_limit), cache_memory_limit),
        checked(Val(:store_write_interval), store_write_interval),
        checked(Val(:store_write_item_limit), store_write_item_limit),
        checked(Val(:store_write_memory_limit), store_write_memory_limit), Returns(nothing))
end

# The value of a setting, or an error that says what it takes.
checked(name::Val{:cache_memory_limit}, value) = (byte_count(value, name); String(value))
checked(name::Val{:store_write_memory_limit}, value) = (byte_count(value, name); String(value))
checked(::Val{:store_write_interval}, value) = (seconds(value); String(value))
checked(::Val{:store_write_item_limit}, value) = value isa Integer && value > 0 ? Int(value) :
    throw(ArgumentError("`store_write_item_limit` takes a positive whole number, not $(repr(value))"))
checked(::Val{name}, _) where {name} =
    throw(ArgumentError("The config of a project has no setting `$name`. It has: $(join(fieldnames(ProjectConfig)[1:end-1], ", "))"))

Base.propertynames(::ProjectConfig) = fieldnames(ProjectConfig)[1:end-1]
function Base.setproperty!(config::ProjectConfig, name::Symbol, value)
    setfield!(config, name, checked(Val(name), value))
    config.changed()
    return value
end

function Base.show(io::IO, ::MIME"text/plain", config::ProjectConfig)
    print(io, "ProjectConfig:")
    foreach(name -> print(io, "\n  ", name, " = ", repr(getproperty(config, name))), propertynames(config))
end

Base.Docs.getdoc(::ProjectConfig) = Base.Docs.doc(ProjectConfig)

# The settings by their names, as `databrowser.toml` and the clients take them.
settings(config::ProjectConfig) = Dict{String,Any}(String(name) => getproperty(config, name) for name in propertynames(config))

# The config of `project` in the `databrowser.toml` of `folder`. A setting with a value that it does
# not take keeps its default.
function ProjectConfig(project::AbstractProject, folder::String)
    config = ProjectConfig()
    path = joinpath(folder, SETTINGS_FILENAME)
    saved = isfile(path) ? get(get(TOML.parsefile(path), project_name(project), Dict()), "config", Dict()) : Dict()
    for (name, value) in saved
        try
            setproperty!(config, Symbol(name), value)
        catch error
            @warn "The setting `$name` in $path is not used: $(sprint(showerror, error))"
        end
    end
    return config
end

# The bytes of a size such as "1 GB" or "512 MB", the value of the setting `name`.
function byte_count(text, ::Val{name}=Val(:cache_memory_limit))::Int where {name}
    found = text isa AbstractString ? match(r"^\s*(\d+(?:\.\d+)?)\s*(KB|MB|GB)\s*$"i, text) : nothing
    bytes = found === nothing ? 0 : round(Int, parse(Float64, found[1]) * 1024.0^findfirst(==(uppercase(found[2])), ("KB", "MB", "GB")))
    bytes > 0 || throw(ArgumentError("`$name` takes a size above zero, such as \"1 GB\" or \"512 MB\", not $(repr(text))"))
    return bytes
end

# The seconds of a time such as "0.5 s" or "500 ms".
function seconds(text)::Float64
    found = text isa AbstractString ? match(r"^\s*(\d+(?:\.\d+)?)\s*(ms|s)\s*$", text) : nothing
    (found === nothing || parse(Float64, found[1]) <= 0) &&
        throw(ArgumentError("`store_write_interval` takes a time such as \"0.5 s\" or \"200 ms\", not $(repr(text))"))
    return parse(Float64, found[1]) / (found[2] == "ms" ? 1000 : 1)
end

# The write limits of the `DuckDBStore`s of a project with `config`.
write_limits(config::ProjectConfig) = DataBrowserCache.WriteLimits(seconds(config.store_write_interval),
    config.store_write_item_limit, byte_count(config.store_write_memory_limit, Val(:store_write_memory_limit)))
