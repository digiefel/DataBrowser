@testitem "a rectangle selects the data that the plots of an axis draw there, whatever the kind of plot" begin
    using DataBrowserAPI, DataBrowserPlots, Makie
    using DataBrowserAPI: data
    using DataBrowserPlots: PlottedPoints, selected_data
    struct Measured <: AbstractDataItem
        name::String
        data::Any
    end
    DataBrowserAPI.id(x::Measured) = x.name
    DataBrowserAPI.data(x::Measured) = x.data
    ## Voltage and current of two measurements at the same voltages.
    volt = [0.0, 0.1, 0.2, 0.3]
    a, b = Measured("a", [volt [1.0, 2.0, 4.0, 8.0]]), Measured("b", [volt [3.0, 9.0, 1.0, 0.0]])
    V, I, J = a.data[:, 1], a.data[:, 2], b.data[:, 2]
    ## What the rectangle from x0 to x1 and y0 to y1 selects.
    function selected(draw!, (x0, x1, y0, y1); items=[a, b])
        axis = Axis(Figure()[1, 1])
        draw!(axis)
        return [x isa PlottedPoints ? data(x) : parent(x) => x.indices for x in selected_data(axis, Rect2d(x0, y0, x1 - x0, y1 - y0), items)]
    end
    middle = (0.05, 0.25, 0, 5)
    of_a = ["a" => ([2, 3], :)]
    of_both = ["a" => ([2, 3], :), "b" => ([3], :)]
    for draw! in (scatter!, lines!, scatterlines!, barplot!, stem!, hexbin!)
        @test selected(axis -> draw!(axis, V, I), middle) == of_a
    end
    @test selected(axis -> (lines!(axis, V, I); lines!(axis, V, J)), middle) == of_both
    ## A plot made by `@plot` draws all items in one plot. A line can have gaps between them.
    @test selected(axis -> scatter!(axis, [V; V], [I; J]), middle) == of_both
    @test selected(axis -> lines!(axis, [V; NaN; V], [I; NaN; J]), middle) == of_both
    ## Some rows, drawn without a copy.
    @test selected(axis -> scatter!(axis, view(V, 3:4), view(I, 3:4)), middle) == ["a" => ([3], :)]
    ## The values of a histogram are along one axis, and the bars show how many there are.
    @test selected(axis -> hist!(axis, I), (1.5, 5, 0, 0.1)) == of_a
    @test selected(axis -> hist!(axis, I; direction=:x), (0, 0.1, 1.5, 5)) == of_a
    @test selected(axis -> density!(axis, I), (1.5, 5, 0, 0.1)) == of_a
    @test selected(axis -> boxplot!(axis, fill(1, 4), I), (0, 2, 1.5, 5)) == of_a
    ## Lines that the code adds, such as a guide or a fit, change nothing.
    @test selected(axis -> (scatter!(axis, V, I); hlines!(axis, 2); lines!(axis, V, 30 .* V)), middle) == of_a
    ## An average is in no item.
    @test selected(axis -> lines!(axis, V, (I .+ J) ./ 2), (0.15, 0.4, 0, 5)) == [(x=[0.2, 0.3], y=[2.5, 4.0])]
    @test isempty(selected(axis -> scatter!(axis, V, I), (0.11, 0.19, 0, 5)))

    map = Measured("map", [i + 10j for i in 1:5, j in 1:4])
    for draw! in (heatmap!, contour!, contourf!)
        @test selected(axis -> draw!(axis, map.data), (1.6, 3.4, 1.6, 2.4); items=[map]) == ["map" => (2:3, 2:2)]
    end
    @test selected(axis -> heatmap!(axis, 2 .* map.data), (1.6, 3.4, 1.6, 2.4); items=[map]) == [(x=[2, 3], y=[2, 2], value=[44, 46])]
end

@testitem "the rectangle in a plot selects data for other views, in every window and for new items" setup=[PlotWindows] begin
    import DataBrowserAPI, DataBrowserCore, DataBrowserRecipes
    using DataBrowserCore: close_workspace!, open_workspace, selection, wait_workspace_idle!
    using DataBrowserPlots, Makie, WgpuMakie
    folder = mktempdir()
    write(joinpath(folder, "a.txt"), "1.5")
    write(joinpath(folder, "b.txt"), "10")
    project = DataBrowserRecipes.define_project("a rectangle in a plot"; sources=[folder], config=DataBrowserAPI.ProjectConfig(save=false))
    DataBrowserRecipes.register_item!(project, :iv; read=file -> [1.0 2.0 3.0; parse(Float64, read(file.filepath, String)) .* [1.0 2.0 3.0]]')
    DataBrowserRecipes.register_plot!(project, :iv; label="Line", setup=(data, metadata) -> Figure(),
        draw=(data, metadata, figure) -> (axis = Axis(figure[1, 1]); foreach(d -> lines!(axis, d[:, 1], d[:, 2]), data)))
    DataBrowserRecipes.register_plot!(project, :iv; label="Mean", setup=(data, metadata) -> Figure(),
        draw=(data, metadata, figure) -> lines(figure[1, 1], sum(d[:, 1] for d in data), sum(d[:, 2] for d in data) .+ 0.5))
    waits(f) = timedwait(f, 60; pollint=0.01) === :ok
    workspace = open_workspace(project)
    try
        wait_workspace_idle!(workspace)
        a, b = sort!(filter(x -> DataBrowserAPI.data(workspace.items[x]) isa AbstractMatrix, keys(workspace.items)); by=x -> workspace[DataBrowserCore.item_address(x) * "/label"])
        workspace.views["table"] = DataBrowserCore.MetadataTable()
        workspace["views/table/state/selection"] = [a]
        workspace.views["plot"] = MakieView()
        workspace["views/plot/input/items"] = "views/table/output/selection"
        view = workspace.views["plot"]
        chosen() = workspace.items[selection(view).members]
        rows() = [parent(x) => x.indices[1] for x in chosen() if x isa DataBrowserAPI.SubItem]
        rectangle(window) = WgpuMakie.selection(window.window.host.plot.figure)
        ## A script can give the rectangle while no window shows the plot.
        workspace["views/plot/state/selection"] = Dict("1,1" => [1.5, 0.0, 3.5, 5.0])
        @test rows() == [a => [2, 3]]
        one, two = open_window(workspace), open_window(workspace)
        @test waits(() -> figure(one) !== nothing && figure(two) !== nothing)
        ## A script can select too, and the plot leaves it.
        workspace["views/plot/state/selection"] = [Base.view(workspace.items[a], [1], :)]
        @test rows() == [a => [1]]

        ## The user draws a rectangle in one window. x from 1.5 to 3.5, y from 0 to 5.
        @lock WgpuMakie.FIGURE_LOCK rectangle(one)[] = (; axis=only(blocks(one)), limits=Rect2d(1.5, 0, 2, 5))
        @test waits(() -> rows() == [a => [2, 3]])
        @test workspace["views/plot/state/selection"] == Dict("1,1" => [1.5, 0.0, 3.5, 5.0])
        ## The same rectangle comes again after a script selected something else, before the plot takes the selection of the script.
        @lock WgpuMakie.FIGURE_LOCK begin
            workspace["views/plot/state/selection"] = [Base.view(workspace.items[a], [1], :)]
            workspace["views/plot/state/selection"] = Dict("1,1" => [1.5, 0.0, 3.5, 5.0])
        end
        @test waits(() -> rows() == [a => [2, 3]])
        ## Another item is drawn too, and a larger rectangle holds one of its rows.
        workspace["views/table/state/selection"] = [a, b]
        workspace["views/plot/state/selection"] = Dict("1,1" => [1.5, 0.0, 3.5, 25.0])
        @test waits(() -> sort(rows()) == sort([a => [2, 3], b => [2]]))
        @test waits(() -> rectangle(two)[] !== nothing && rectangle(two)[].limits == Rect2d(1.5, 0, 2, 25))

        ## The mean of the items is in no item, so its points are the selection.
        workspace["views/plot/state/choice"] = Dict("iv" => "Mean")
        @test waits(() -> selection(view).members == ["views/plot/output/selection/points"])
        @test DataBrowserAPI.data(only(chosen())) == (x=[2.0], y=[12.0])
        ## The end of the selection.
        @lock WgpuMakie.FIGURE_LOCK rectangle(one)[] = nothing
        @test waits(() -> isempty(selection(view).members))
        @test !haskey(workspace.items, "views/plot/output/selection/points")
    finally
        close_workspace!(workspace)
    end
end
