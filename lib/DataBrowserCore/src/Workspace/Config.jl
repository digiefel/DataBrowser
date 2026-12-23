# The config of a project holds its settings. The workspace saves those that differ from the config
# that the project gives in the table `config` of the project, in `databrowser.toml`:
#
# ```toml
# [wafers.config]
# cache_memory_limit = "2 GB"
# ```
#
# A workspace reads them when it opens.

# The config of `project`, with the settings that the `databrowser.toml` of `folder` has for it. When
# the file has a value that a setting does not take, the setting stays as the project gives it.
function saved_config(project::AbstractProject, folder::String)::ProjectConfig
    config = copy(project_call(DataBrowserAPI.config, project))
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

# The folder where the workspace of a project with `config` saves its catalog and the values of its
# stores: the folder of the project, or a temporary one when the project saves nothing.
saved_folder(config::ProjectConfig, folder::String)::String = config.save ? folder : mktempdir(; prefix="databrowser-")

# The write limits of the `DuckDBStore`s of a project with `config`.
write_limits(config::ProjectConfig) = DataBrowserCache.WriteLimits(seconds(config.store_write_interval),
    config.store_write_item_limit, byte_count(config.store_write_memory_limit, Val(:store_write_memory_limit)))
