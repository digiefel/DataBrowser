# API

This page lists the public functions and types of DataBrowser.

The runtime, DataBrowserCore, reads the data of the sources of a project with its code, processes
the data and keeps the results. Code that uses the API is either a provider or a client:

- A *provider* is called by DataBrowser. A project is a provider: the runtime calls it to read and
  process data.
- A *client* calls DataBrowser. A script that asks the runtime for processed data is a client, and
  so is a program that shows the views of a workspace, such as DataBrowserLive.

The API is divided into surfaces: groups of functions and types that are used together. Each
surface is a provider surface or a client surface.

| Surface                           | Side     | Contents                                                                  | Package            |
|:----------------------------------|:---------|:--------------------------------------------------------------------------|:-------------------|
| [Type API](#Type-API)             | provider | Types and methods that describe a project: its items, processing and storage | DataBrowserAPI |
| [Sources](#Sources)               | provider | Types and methods that find source items and report their changes        | DataBrowserAPI, DataBrowserSources |
| [View types](#View-types)         | provider | Types that declare a view: its inputs, its outputs and its state         | DataBrowserAPI |
| [Workspace](#Workspace)           | client   | Functions that open a project, select items and return their data | DataBrowserCore |
| [Views](#Views)                   | client   | Types of views, and functions that follow and read their values          | DataBrowserCore |
| [Runtime interface](#Runtime-interface) | client | The function that offers a workspace to clients in other programs    | DataBrowser |

Three packages are built on these surfaces and add functions of their own:

| Package                           | Built on    | Contents                                                                    |
|:----------------------------------|:------------|:----------------------------------------------------------------------------|
| [DataBrowserRecipes](#Recipes)    | Type API    | Functions that describe a project with plain functions of data and metadata, without defining types |
| [DataBrowserPlots](#Plots)        | Workspace, Views | Functions that define plots in Grafico syntax, drawn with Makie, and the view that shows them |
| [DataBrowserWidgets](#Widgets)    | Workspace, Views | Functions that give a value in the code a view that changes it, such as a slider |

`using DataBrowser` loads every package of this page. It exports the functions of
[Recipes](#Recipes), the functions that you use most with a workspace, which open
and close it, find its items and follow its background work, and the types of its views and tags.
In the REPL, `?DataBrowser` lists them.
For the other names, load their package by name, as in
`using DataBrowser, DataBrowserCore`, or write the name with its package, as in
`DataBrowserCore.item_address`. Grafico also exports a function `data`, which starts a plot declaration:
a script that loads both picks one by name, as in `using DataBrowser: data`, and writes the other
as `Grafico.data`.

## Provider surfaces

### Type API

A project describes its data with Julia types and methods. DataBrowser calls the methods as soon
as their arguments are ready, and keeps their results.

#### Projects

```@docs
DataBrowserAPI.AbstractProject
DataBrowserAPI.sources
DataBrowserAPI.project_name
DataBrowserAPI.project_folder
DataBrowserAPI.config
```

#### Items

An item has an id, a label, data and metadata.

```@docs
DataBrowserAPI.AbstractDataItem
DataBrowserAPI.AbstractGroup
DataBrowserAPI.id
DataBrowserAPI.label
DataBrowserAPI.data
DataBrowserAPI.metadata
Base.isequal(::DataBrowserAPI.AbstractDataItem, ::DataBrowserAPI.AbstractDataItem)
DataBrowserAPI.members(::DataBrowserAPI.AbstractGroup)
DataBrowserAPI.groups(::DataBrowserAPI.AbstractDataItem)
DataBrowserAPI.groupby
Base.view(::DataBrowserAPI.AbstractDataItem, ::Any...)
DataBrowserAPI.SubItem
DataBrowserAPI.Selection
```

#### Reading and processing

`read` loads a source item, or makes a group of the source items that a source item holds; the read of the whole source makes the group of the source. `process` computes
values from an item, from a group with the values of its members, or from a member with its group.
DataBrowser calls `process` again for each value that it gives, so a chain of calls ends at a value
that no method takes.

```@docs
Base.read(::DataBrowserAPI.AbstractProject, ::DataBrowserAPI.AbstractDataSource, ::DataBrowserAPI.AbstractDataSourceItem)
Base.read(::DataBrowserAPI.AbstractProject, ::DataBrowserAPI.AbstractDataSource, ::AbstractVector{<:DataBrowserAPI.AbstractDataSourceItem})
DataBrowserAPI.SourceGroup
DataBrowserAPI.process
DataBrowserAPI.eager
DataBrowserAPI.reconstruct
```

#### Storage

```@docs
DataBrowserAPI.AbstractStore
DataBrowserAPI.storage
DataBrowserAPI.stored_size
```

### Sources

A source finds source items and reports when they change. A source item is one unit that `read`
loads, such as a file, a database record or one acquisition of an instrument. A source item can have
members, the source items that it holds, and its `read` can make a group of them. One source type can serve many projects.

```@docs
DataBrowserAPI.AbstractDataSource
DataBrowserAPI.AbstractDataSourceItem
DataBrowserAPI.open_source
DataBrowserAPI.close_source!
DataBrowserAPI.items
DataBrowserAPI.members(::DataBrowserAPI.AbstractDataSource, ::DataBrowserAPI.AbstractDataSourceItem)
DataBrowserAPI.watch_source
DataBrowserAPI.SourceChanges
DataBrowserAPI.SourceError
DataBrowserAPI.fingerprint
DataBrowserAPI.read(::DataBrowserAPI.AbstractDataSource, ::Vector{String})
```

#### Included sources

DataBrowserSources implements this contract for a directory of files.

```@docs
DataBrowserSources.DirectorySource
DataBrowserSources.SourceFile
DataBrowserSources.SourceDirectory
```

### View types

A view is a struct whose fields give its inputs, its outputs and its state, and `output` computes
what it shows. [Views](views.md) explains how to declare a view and where its inputs come from.

```@docs
DataBrowserAPI.AbstractView
DataBrowserAPI.AbstractDataView
DataBrowserAPI.kind
DataBrowserAPI.output
DataBrowserAPI.client_states
DataBrowserAPI.code
DataBrowserAPI.ViewInput
DataBrowserAPI.cast
```

## Client surfaces

### Workspace

`open_workspace(project)` opens your project and returns its *workspace*, the project while it is
open. A workspace holds the items, the views, the files and the tags of the project. `workspace[<address>]` reads any of them, and
`workspace[<address>] = value` changes it.

```@docs
DataBrowserCore.Workspace
DataBrowserCore.open_workspace
DataBrowserCore.close_workspace!
DataBrowserCore.wait_workspace_idle!
DataBrowserCore.WorkspaceStatus
```

#### Reading and writing by address

An *address* is a text that says where a value is in the workspace, such as `"items/<item id>/label"`. In an address, each `/` starts
a new word, so a `/` inside an id is written `%2F`, as `item_address` does.
[Reading and writing by address](code/lib/DataBrowserCore/src/Workspace/Addresses.md) lists every address.

```@docs
Base.getindex(::DataBrowserCore.Workspace, ::AbstractString)
Base.haskey(::DataBrowserCore.Workspace, ::AbstractString)
Base.delete!(::DataBrowserCore.Workspace, ::AbstractString)
DataBrowserCore.item_address
```

#### Items

`workspace.items` holds the items by their ids.

```@docs
Base.getindex(::DataBrowserCore.Contents{:items}, ::AbstractVector{<:AbstractString})
Base.setindex!(::DataBrowserCore.Contents{:items}, ::Union{DataBrowserAPI.SubItem,DataBrowserAPI.Selection}, ::AbstractString)
DataBrowserCore.query
```

#### Computations

A computation is a function call that the workspace runs when its value is needed, and whose
result it keeps.

```@docs
DataBrowserAPI.Computation
DataBrowserAPI.evaluate
DataBrowserAPI.computation
DataBrowserAPI.inputs
DataBrowserAPI.last_execution
DataBrowserAPI.ComputationExecution
DataBrowserAPI.cache_info
```

#### Tags

`workspace.tags` holds the tags by their names, and `workspace["tags/<tag name>/items"]` gives the ids of the items of a tag.

```@docs
DataBrowserCore.Tag
```

### Project config

A project gives its settings, and the workspace holds them at `workspace.config`, where the user
changes them. The settings screen of DataBrowserLive shows each one with its explanation.

```@docs
DataBrowserAPI.ProjectConfig
```

### Views

`workspace.views["<view id>"] = view` adds a view to a workspace, and `delete!(workspace.views, "<view id>")` removes it. The inputs, the
outputs and the state of a view have addresses, as [Views](views.md) explains. `selection` gives what is selected in a view, and `output`
what it shows. `send` sends a view a message, such as `Run()`, which computes its output once, and `messages` lists those that it takes.
`subscribe` follows the value at an address, and `read` gives a part of it.

```@docs
DataBrowserCore.describe_view!
DataBrowserCore.ClientView
DataBrowserCore.ViewHandle
DataBrowserCore.selection(::DataBrowserCore.ViewHandle)
DataBrowserCore.send
DataBrowserCore.messages
DataBrowserAPI.receive
DataBrowserAPI.Run
DataBrowserAPI.Start
DataBrowserAPI.Stop
DataBrowserCore.subscribe
Base.read(::DataBrowserCore.Workspace, ::AbstractString)
DataBrowserCore.TablePart
DataBrowserCore.MetadataTable
DataBrowserCore.TreeView
DataBrowserCore.SmartView
DataBrowserCore.TableView
DataBrowserCore.ImageView
DataBrowserCore.TextView
DataBrowserCore.PageView
DataBrowserCore.StructureView
```

### Commands

A command is an action of the project that a user starts from a client, or a script by its name.

```@docs
DataBrowserAPI.Command
DataBrowserAPI.commands
DataBrowserCore.run_command
```

### The desktop application

`open_browser` shows a workspace in DataBrowserLive. A workspace with no views gets a tree, a
table of the metadata of every item, a plot and a view of the data of the selected items; after that, the views are the ones kept in the workspace.

```@docs
DataBrowser.open_browser
```

### Runtime interface

`serve` lets clients in other programs follow, read and write the values of a workspace over a WebSocket, and `pair_device` lets a phone in.
[The runtime interface](runtime-interface.md) describes the messages.

```@docs
DataBrowser.serve
DataBrowser.web_address
DataBrowser.pair_device
DataBrowser.unpair_devices
```

## Built on the surfaces

### Recipes

A project made with functions: each function receives data and metadata, and DataBrowserRecipes
implements the type API for it.

```@docs
DataBrowserRecipes.define_project
DataBrowserRecipes.register_item!
DataBrowserRecipes.register_collection!
DataBrowserRecipes.register_csv!
DataBrowserRecipes.register_plot!
DataBrowserRecipes.register_command!
```

### Plots

A project gives the plots of a type of item with a method of `item_plots`, each an `ItemPlot`
drawn with Makie; `register_plot!` of DataBrowserRecipes defines them for a registration. A plot
declaration of Grafico, which `@plot` writes and `Figure` draws, also takes the selected items of a
workspace as its data, after `using Grafico`.

```@docs
Grafico.Makie.Figure(::Union{Grafico.ComposablePlot, Grafico.ObservablePlot}, ::Any...)
Grafico.@plot
Grafico.@invisible
DataBrowserPlots.ItemPlot
DataBrowserPlots.item_plots
DataBrowserPlots.Makie.Figure(::DataBrowserPlots.ItemPlot, ::DataBrowserCore.Workspace, ::AbstractVector{<:AbstractString})
DataBrowserPlots.AbstractPlotView
DataBrowserPlots.MakieView
DataBrowserPlots.GraficoView
DataBrowserPlots.PlottedPoints
DataBrowserPlots.Open
DataBrowserPlots.ResizeEditor
DataBrowserPlots.Input
DataBrowserPlots.Drawn
DataBrowserPlots.ShowEditor
DataBrowserPlots.Draw
DataBrowserPlots.Status
```

### Widgets

A click on a value in the code of a code view opens a widget, such as a slider for a number. DataBrowserWidgets gives these widgets through functions
of DataBrowserCore that other packages can use too. `workspace.modules["<module name>"] = false` switches a group of widgets off.

```@docs
DataBrowserWidgets
DataBrowserWidgets.widget
DataBrowserWidgets.choices
DataBrowserWidgets.sample
DataBrowserWidgets.click
DataBrowserCore.CodePart
DataBrowserCore.code_parts
DataBrowserCore.as_code
```
