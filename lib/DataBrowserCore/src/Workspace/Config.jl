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
"""
mutable struct ProjectConfig
    cache_memory_limit::String
    ## The function that a workspace calls after each change.
    changed::Any
end
ProjectConfig(; cache_memory_limit="1 GB") = ProjectConfig(checked(Val(:cache_memory_limit), cache_memory_limit), Returns(nothing))

# The value of a setting, or an error that says what it takes.
checked(::Val{:cache_memory_limit}, value) = (byte_count(value); String(value))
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

# The bytes of a size such as "1 GB" or "512 MB".
function byte_count(text)::Int
    found = text isa AbstractString ? match(r"^\s*(\d+(?:\.\d+)?)\s*(KB|MB|GB)\s*$"i, text) : nothing
    found === nothing && throw(ArgumentError("`cache_memory_limit` takes a size such as \"1 GB\" or \"512 MB\", not $(repr(text))"))
    return round(Int, parse(Float64, found[1]) * 1024.0^findfirst(==(uppercase(found[2])), ("KB", "MB", "GB")))
end
