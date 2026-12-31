@testsetup module RecipeTests

using DataBrowserAPI: AbstractDataSource, AbstractDataSourceItem, process, reconstruct, id, label, data, metadata, members
using Test, DataBrowserRecipes, DataBrowserAPI
using DataFrames: DataFrame
import DataBrowserSources
import DataBrowserCache
using DataBrowserSources: DirectorySource
using DataBrowserCore: open_workspace, close_workspace!, wait_workspace_idle!, select, TreeView, query

struct RecipeSource <: AbstractDataSource end
struct RecipeFile <: AbstractDataSourceItem
    filepath::String
end
DataBrowserAPI.id(f::RecipeFile) = basename(f.filepath)
DataBrowserAPI.label(f::RecipeFile) = basename(f.filepath)

export DataBrowserAPI, DataBrowserCache, DataBrowserSources, DataFrame, DirectorySource, RecipeFile, RecipeSource, TreeView, close_workspace!, data, eager, id, label, members, metadata, open_source, open_workspace, output, process, query, reconstruct, wait_workspace_idle!

end

@testitem "metadata accepts dictionary-compatible callback results" setup=[RecipeTests] begin
    for result in (Dict(:length => 5), (; length=5), :length => 5,
        [:length => 5], (:length => 5,), (("length", 5),),
        (key => value for (key, value) in ((:length, 5),)))
        project = define_project("metadata"; sources=[])
        register_item!(project; read=_ -> (data=[1], metadata=result),
            expand=(data, _) -> [(; data, metadata=result)],
            analyze=(_, _) -> result)
        # A registration defines methods, which a running function calls with `@invokelatest`. The
        # read gives the item of the entry, then the group of the file that lists it.
        value = first(@invokelatest read(project, RecipeSource(), RecipeFile("trace.dat")))
        @test metadata(value)[:length] == 5
        @test metadata(@invokelatest process(project, value))[:length] == 5
    end
end

@testitem "registered callbacks implement the type API" setup=[RecipeTests] begin
    project = define_project("recipe"; sources=[])
    register_item!(project, :trace;
        read=_ -> (data=[1, 2], metadata=Dict(:scale => 3)),
        expand=(data, _) -> [(data=(x=data,), metadata=Dict(:channel => n)) for n in 1:2],
        id=(_, meta) -> meta[:channel],
        process=(data, meta) -> (x=data.x .* meta[:scale],),
        analyze=(data, _) -> Dict(:total => sum(data.x)))
    values = read(project, RecipeSource(), RecipeFile("trace.dat"))
    # The read gives the items that `expand` makes, and no item for the file.
    @test id.(values) == ["trace.dat#trace:1", "trace.dat#trace:2"]
    items = [process(project, item) for item in values]
    for item in items
        @test data(item).x == [3, 6]
        @test metadata(item)[:total] == 9
        restored = reconstruct(typeof(item), id(item), data(item), metadata(item))
        @test metadata(restored) == metadata(item)
    end
end

@testitem "CSV recipe reads the files of a directory source" setup=[RecipeTests] begin
    mktempdir() do dir
        write(joinpath(dir, "sample.csv"), "x,y\n1,2\n3,4\n")
        source = open_source(DirectorySource(dir))
        file = DataBrowserSources.index_source_file(source, joinpath(dir, "sample.csv"))
        # A registration defines methods, which a running function calls with `@invokelatest`.
        project = register_csv!(define_project("csv"; sources=[source]))
        item = @invokelatest read(project, source, file)
        @test data(item).x == [1, 3]
        @test data(item).y == [2, 4]
        @test @invokelatest(label(project, item)) == file.filename

        register_csv!(project; label=(_, meta) -> splitext(meta[:filename])[1])
        renamed = @invokelatest read(project, source, file)
        @test @invokelatest(label(project, renamed)) == splitext(file.filename)[1]
        @test id(renamed) == id(item)

        register_csv!(project; label=nothing)
        @test @invokelatest(label(project, item)) == id(item)
    end
end

@testitem "read gives the callback value as the data of the item" setup=[RecipeTests] begin
    project = define_project("native read output"; sources=[])
    signal = (signal=[1.0, 2.0],)
    register_item!(project, :trace; read=_ -> signal)
    file = RecipeFile("trace.dat")
    @test data(read(project, RecipeSource(), file)) === signal
    register_item!(project, :trace; read=_ -> (data=signal, metadata=Dict(:scale => 2)))
    item = read(project, RecipeSource(), file)
    @test data(item) === signal
    @test metadata(item)[:scale] == 2
end

@testitem "collection callbacks give the items below them new data and metadata" setup=[RecipeTests] begin
    mktempdir() do root
        write(joinpath(root, "a.dat"), "1 2")
        mkdir(joinpath(root, "sub"))
        write(joinpath(root, "sub", "b.dat"), "3")
        ## A file whose read fails has no collection.
        write(joinpath(root, "bad.dat"), "x")
        ## A file read as one item, whose id is the id of the file.
        write(joinpath(root, "c.one"), "5")
        project = define_project("collections"; sources=[DirectorySource(root; name="files")], config=DataBrowserAPI.ProjectConfig(save=false))
        ## `detect` takes only files: a folder has no field `filename`.
        register_item!(project, :trace; detect=file -> endswith(file.filename, ".dat"),
            read=file -> parse.(Int, split(read(file.filepath, String))),
            expand=(data, _) -> [(data=(x=[n],), metadata=Dict(:channel => n)) for n in data],
            id=(_, meta) -> meta[:channel],
            collection=(_, meta) -> (wafer="W1", device=meta[:filename]), eager=true)
        register_item!(project, :single; detect=file -> endswith(file.filename, ".one"),
            read=file -> parse(Int, read(file.filepath, String)), collection=(_, meta) -> (wafer="W1", device=meta[:filename]))
        register_collection!(project, :wafer; analyze=(data, _) -> [Dict(:wafer_count => length(data)) for _ in data], eager=true)
        register_collection!(project, :device; members=:trace, eager=true,
            process=(data, _) -> [(x=d.x .+ length(data),) for d in data],
            analyze=(data, meta) -> [(count=length(data), rank=count(n -> n[:channel] < m[:channel], meta) + 1) for m in meta])
        workspace = open_workspace(project)
        try
            wait_workspace_idle!(workspace; timeout=60)
            @test read(workspace, "errors").total == 1
            @test Set(query(workspace, "SELECT member_id FROM members WHERE group_id = 'files/wafer:W1'").member_id) == Set(["files/wafer:W1/device:a.dat", "files/wafer:W1/device:b.dat", "files/wafer:W1/device:c.one"])
            ## The depth of each line of the tree, once the workspace has placed the items under
            ## their groups, a batch at a time after a read; the group of the source is left out.
            function placed()
                read(workspace, "views/tree/output")
                wait_workspace_idle!(workspace; timeout=60)
                tree = read(workspace, "views/tree/output").output.items
                return Dict(x => depth for (x, depth) in zip(tree.id, tree.depth) if x != "files")
            end
            ## The tree shows the collections, with the items under them: the folder `sub` and the
            ## files that `expand` splits are no items, and the file that failed is a failed read.
            workspace.views["tree"] = TreeView()
            workspace["views/tree/state/expanded"] =
                ["files/wafer:W1", "files/wafer:W1/device:a.dat", "files/wafer:W1/device:b.dat", "files/wafer:W1/device:c.one"]
            @test placed() == Dict("files/wafer:W1" => 0,
                "files/wafer:W1/device:a.dat" => 1, "files/a.dat#trace:1" => 2, "files/a.dat#trace:2" => 2,
                "files/wafer:W1/device:b.dat" => 1, "files/sub/b.dat#trace:3" => 2, "files/wafer:W1/device:c.one" => 1, "files/c.one" => 2)
            @test read(workspace, "failed").table.id == ["files/bad.dat"] && read(workspace, "inbox").total == 0
            entries = workspace.items[["files/a.dat#trace:1", "files/a.dat#trace:2", "files/sub/b.dat#trace:3"]]
            @test [data(entry).x for entry in entries] == [[3], [4], [4]]
            @test [metadata(entry)[:count] for entry in entries] == [2, 2, 1]
            @test [metadata(entry)[:rank] for entry in entries] == [1, 2, 1]
            @test all(metadata(entry)[:wafer_count] == 4 for entry in entries)
        finally
            close_workspace!(workspace)
        end
    end
end

@testitem "a script gets the data that the collections give an item, whatever is eager" setup=[RecipeTests] begin
    mktempdir() do root
        foreach(n -> write(joinpath(root, "$n.dat"), "$n"), 1:3)
        for items in (false, true), devices in (false, true), wafers in (false, true)
            project = define_project("eager $items $devices $wafers"; sources=[DirectorySource(root; name="files")], config=DataBrowserAPI.ProjectConfig(save=false))
            register_item!(project, :trace; read=file -> parse(Int, read(file.filepath, String)), process=(x, _) -> 10x,
                collection=(x, _) -> (wafer="W", device=isodd(x) ? "odd" : "even"), eager=items)
            register_collection!(project, :device; process=(xs, _) -> [(x, device=sum(xs)) for x in xs], eager=devices)
            register_collection!(project, :wafer; analyze=(xs, _) -> [Dict(:wafer => sum(xs)) for _ in xs], eager=wafers)
            workspace = open_workspace(project)
            try
                wait_workspace_idle!(workspace; timeout=60)
                item = only(workspace.items[["files/1.dat"]])
                @test data(item) == (x=10, device=40)
                @test metadata(item)[:wafer] == 60
                @test isempty(workspace.errors)
            finally
                close_workspace!(workspace)
            end
        end
    end
end

@testitem "items below a level without a registration get the values of the collections above" setup=[RecipeTests] begin
    mktempdir() do root
        write(joinpath(root, "a.dat"), "1 2")
        project = define_project("unregistered level"; sources=[DirectorySource(root; name="files")], config=DataBrowserAPI.ProjectConfig(save=false))
        register_item!(project, :trace; read=file -> parse.(Int, split(read(file.filepath, String))),
            expand=(data, _) -> [(data=(x=[n],), metadata=Dict(:channel => n)) for n in data],
            id=(_, meta) -> meta[:channel],
            collection=(_, meta) -> (wafer="W1", device=meta[:filename]), eager=true)
        # Only the level `wafer` has a registration: `device` has none.
        register_collection!(project, :wafer; analyze=(data, _) -> [Dict(:wafer_count => length(data)) for _ in data], eager=true)
        workspace = open_workspace(project)
        try
            wait_workspace_idle!(workspace; timeout=60)
            entries = workspace.items[["files/a.dat#trace:1", "files/a.dat#trace:2"]]
            @test all(metadata(entry)[:wafer_count] == 2 for entry in entries)
        finally
            close_workspace!(workspace)
        end
    end
end

@testitem "a collection registration that the script no longer makes leaves no methods" setup=[RecipeTests] begin
    function registered(levels)
        # The script runs again: it defines the project anew and registers what it holds now.
        project = define_project("reloaded"; sources=[])
        register_item!(project, :trace; read=identity, collection=(_, meta) -> (wafer="W1",))
        for level in levels
            register_collection!(project, level; analyze=(data, _) -> [Dict(:n => length(data)) for _ in data], eager=true)
        end
        return typeof(project)
    end
    # Whether `f` has a method of the project type `P` for the arguments `types`.
    own(f, P, types...) = any(m -> m.sig.parameters[2] === P, @invokelatest(methods(f, Tuple{P,types...})))
    P = registered([:wafer])
    wafer = DataBrowserRecipes.NamedCollection{:wafer,DataBrowserRecipes.Read}
    group_process(P) = own(process, P, wafer, AbstractVector)
    wafer_eager(P) = own(DataBrowserAPI.eager, P, wafer)
    @test group_process(P) && wafer_eager(P)
    P = registered(Symbol[])
    @test !group_process(P) && !wafer_eager(P)
end

@testitem "a DuckDBStore keeps items and collections in columns, as they were" setup=[RecipeTests] begin
    mktempdir() do root
        project = define_project("stored"; sources=[])
        ## The data of an item: a table and numbers.
        register_item!(project, :sweep; read=_ -> (data=DataFrame(V=[0.0, 0.5], I=[1.0, missing]), vstart=0.0, vend=0.5))
        item = @invokelatest read(project, RecipeSource(), RecipeFile("sweep.dat"))
        C = DataBrowserRecipes.NamedCollection{:device,DataBrowserRecipes.Processed{1}}
        empty, full = C("wafer:W1/device:A", "A", "wafer:W1"), C("wafer:W1/device:B", "B", "wafer:W1")
        full.data["a.dat"], full.data["b.dat"] = [1, 2], (x=[3.0],)
        full.member_metadata["a.dat"] = Dict{Symbol,Any}(:count => 2, :name => "a")
        store = DataBrowserCache.DuckDBStore(joinpath(root, "values.duckdb"))
        write(store, 1, empty)
        write(store, 2, full)
        write(store, 3, item)
        close(store)
        store = DataBrowserCache.DuckDBStore(joinpath(root, "values.duckdb"))
        try
            a, b = read(store, C, [1, 2])
            @test (id(a), label(a), data(a)) == ("wafer:W1/device:A", "A", nothing)
            @test (label(b), data(b)) == ("B", data(full))
            @test isequal(data(read(store, typeof(item), 3)), data(item))
        finally
            close(store)
        end
    end
end

@testitem "projects with different names keep their own registrations" setup=[RecipeTests] begin
    mktempdir() do root
        write(joinpath(root, "a.dat"), "1")
        projects = map(name -> register_item!(define_project(name; sources=[DirectorySource(root; name="files")],
            config=DataBrowserAPI.ProjectConfig(save=false)), :trace;
            read=_ -> 1, label=(_, _) -> name), ("first", "second"))
        workspaces = [open_workspace(project) for project in projects]
        try
            foreach(workspace -> wait_workspace_idle!(workspace; timeout=20), workspaces)
            @test [workspace["items/files%2Fa.dat/label"] for workspace in workspaces] == ["first", "second"]
        finally
            foreach(close_workspace!, workspaces)
        end
    end
end

@testitem "the error of a callback says which callback threw, on which item" setup=[RecipeTests] begin
    mktempdir() do root
        write(joinpath(root, "a.dat"), "1")
        project = register_item!(define_project("failing"; sources=[root], config=DataBrowserAPI.ProjectConfig(save=false)), :pulses;
            read=_ -> 1, expand=(_, _) -> error("found 4 pulses"))
        workspace = open_workspace(project)
        try
            wait_workspace_idle!(workspace; timeout=20)
            message = last(only(workspace.errors))
            @test all(name -> occursin(name, message), ("a.dat", "`expand`", "`pulses`", "found 4 pulses"))
        finally
            close_workspace!(workspace)
        end
    end
end

@testitem "a tree shows the items that expand makes without a collection" setup=[RecipeTests] begin
    mktempdir() do root
        write(joinpath(root, "a.dat"), "1 2")
        project = define_project("expanded"; sources=[DirectorySource(root; name="files")], config=DataBrowserAPI.ProjectConfig(save=false))
        register_item!(project, :trace; read=file -> parse.(Int, split(read(file.filepath, String))),
            expand=(data, _) -> [(x=[n],) for n in data])
        workspace = open_workspace(project)
        try
            wait_workspace_idle!(workspace; timeout=60)
            workspace.views["tree"] = TreeView()
            read(workspace, "views/tree/output")
            wait_workspace_idle!(workspace; timeout=60)
            @test Set(read(workspace, "views/tree/output").output.items.id) ⊇ Set(["files/a.dat#trace:1", "files/a.dat#trace:2"])
        finally
            close_workspace!(workspace)
        end
    end
end

@testitem "a registered command runs on a view, and registering its name again replaces it" setup=[RecipeTests] begin
    using DataBrowserCore: run_command
    project = define_project("commands"; sources=[], config=DataBrowserAPI.ProjectConfig(save=false))
    register_command!(project, "greet"; title="Greet", run=(workspace, view) -> "hello")
    workspace = open_workspace(project)
    try
        @test run_command(workspace, "greet") == "hello"
        register_command!(project, "greet"; title="Greet the view", run=(workspace, view) -> "hello $(id(view))")
        @test only(workspace.commands).title == "Greet the view"
        workspace.views["tree"] = TreeView()
        @test run_command(workspace, "greet"; view=workspace.views["tree"]) == "hello tree"
    finally
        close_workspace!(workspace)
    end
end

@testitem "only registrations with store=true keep their data when a workspace opens again" setup=[RecipeTests] begin
    mktempdir() do root
        folder = mkpath(joinpath(root, "files"))
        foreach(name -> write(joinpath(folder, name), "1"), ("a.fast", "a.slow", "b.slow", "a.raw", "a.lot", "b.lot"))
        runs = Channel{String}(Inf)
        ran(call, value) = (put!(runs, call); value)
        type(extension) = file -> endswith(file.filename, extension)
        project = define_project("stored"; sources=[DirectorySource(folder; name="files")])
        project.folder = root
        register_item!(project, :fast; detect=type(".fast"), read=_ -> ran("read fast", 1), process=(x, _) -> ran("process fast", [x 2]))
        register_item!(project, :slow; detect=type(".slow"), read=_ -> ran("read slow", 1), process=(x, _) -> ran("process slow", [x 2]), store=true)
        register_item!(project, :raw; detect=type(".raw"), read=_ -> ran("read raw", [1 2]), store=true)
        register_item!(project, :part; detect=type(".lot"), read=_ -> ran("read part", 1), collection=(_, _) -> (lot="L",), eager=true)
        register_collection!(project, :lot; process=(xs, _) -> ran("process lot", [[x 2] for x in xs]), eager=true, store=true)
        # What the first request for the data of `file` runs in a new opening of the workspace.
        function runs_for(file)
            workspace = open_workspace(project)
            wait_workspace_idle!(workspace; timeout=60)
            while isready(runs); take!(runs); end
            @test data(only(workspace.items[["files/$file"]])) == [1 2]
            wait_workspace_idle!(workspace; timeout=60)
            close_workspace!(workspace)
            return sort!([take!(runs) for _ in 1:Base.n_avail(runs)])
        end
        files = ("a.fast", "a.slow", "a.raw", "a.lot")
        foreach(runs_for, files)
        @test runs_for("a.fast") == ["process fast", "read fast"]
        @test runs_for("a.slow") == []
        @test runs_for("a.raw") == []
        ## The results of a collection are kept for all its items.
        @test !("process lot" in runs_for("b.lot"))
    end
end
