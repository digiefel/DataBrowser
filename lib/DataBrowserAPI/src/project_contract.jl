"""
Supertype for projects: an analysis, with its code, its name, its sources and its saved data.

A project type defines [`sources`](@ref), and methods of `read` and `process` for its item types. It
may also define the other functions below. Its [`project_folder`](@ref) and [`project_name`](@ref)
identify a project, so it stays the same project when its script runs again or its sources change.
While a project is open, its workspace keeps the jobs and the state of the browser.
`DataBrowserRecipes.Project` is one project type.

```julia
struct MyProject <: AbstractProject
    name::String
    folder::String
    sources::Vector{AbstractDataSource}
end
DataBrowserAPI.project_name(project::MyProject) = project.name
DataBrowserAPI.project_folder(project::MyProject) = project.folder
DataBrowserAPI.sources(project::MyProject) = project.sources
```
"""
abstract type AbstractProject end

"""
    sources(project) -> Vector{<:AbstractDataSource}

The sources of `project`: the origins of its source items, such as a folder of files or a database.
`open_workspace(project)` opens each of them and reads its source items. Each source has an `id` of
its own, and each source item has an `id` that no other source item of the project has.

The workspace calls this function when the project opens and when the workspace is rebuilt. The
source items of a source that the project no longer has then leave, with their values. There is no
default.
"""
function sources end

"""
    project_name(project) -> String

The name of `project`, which no other project with the same [`project_folder`](@ref) has. The
default is the name of its type, so a type with several projects in one folder defines a method.
"""
project_name(project::AbstractProject)::String = string(nameof(typeof(project)))

"""
    project_folder(project) -> String

The folder that holds the saved data of `project`: its catalog, views and tags. The workspace asks
for it once, when the project opens. The default is the folder of the Julia environment that is
active at that moment, so a project that always opens in the same folder defines a method.
"""
project_folder(::AbstractProject)::String = dirname(Base.active_project())

"""Return a short human-readable description of a project."""
project_description(::AbstractProject)::String = ""

"""
The name that the browser shows for the item type whose `label` is `kind`. The default is
`string(kind)`.
"""
kind_label(::AbstractProject, kind::Symbol)::String = string(kind)

"""
    groupby(project, T::Type) -> Bool

Whether a tree view groups the items of `project` by the groups whose value has the type `T`: it
shows each of these groups with its members under it. The state `groupby` of a tree view chooses
for each kind of group, and a kind that it does not name takes the answer of this function. The
default is `false`, so the tree shows a flat list of the items. A method for a type makes the tree
group by every group of that type:

```julia
DataBrowserAPI.groupby(::MyProject, ::Type{<:Sample}) = true
```
"""
groupby(::AbstractProject, ::Type)::Bool = false

# TODO: no package reads `PROJECTS` or `DEFAULT_PROJECT`. Use them for the choice of a project in
# the browser, or delete them.
"""
The projects that the browser can offer when the caller gives none, and the project it offers first.
"""
const PROJECTS = AbstractProject[]
const DEFAULT_PROJECT = Ref{Union{AbstractProject,Nothing}}(nothing)
