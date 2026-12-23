@testsetup module SecondaryAxisTests

using Test, DataBrowserPlots, Grafico, Makie

export Figure, Axes, Axis, Legend, Lines, Scatter, Theme, @invisible, @plot, content, data, dims, left, mapping, plots, right, scale, visual, widths, xlims!, ydims

end

@testitem "y2 scale controls its axis, with shared x" setup=[SecondaryAxisTests] begin
    p = @plot data((t=[0.,1.,2.], V=[0.,5.,0.], I=[0.,1e-6,0.])) * mapping(; x=:t, y=:V, y2=:I, color=ydims()) begin
        visual(Lines)
        Axes(x=(;label="Time (s)"), y=(;label="Voltage (V)"), y2=(;position=:right, label="Current (A)"))
    end
    f = Figure(p)
    axes = filter(a -> a isa Axis, f.content)
    @test length(axes) == 2
    left = only(filter(a -> a.yaxisposition[] == :left, axes))
    right = only(filter(a -> a.yaxisposition[] == :right, axes))
    @test left.ylabel[] == "Voltage (V)"
    @test right.ylabel[] == "Current (A)"
    @test left.xlabel[] == "Time (s)"
    @test last.(only(left.scene.plots)[1][]) == [0.,5.,0.]
    @test last.(only(right.scene.plots)[1][]) ≈ [0.,1e-6,0.]
    @test right.targetlimits[].widths[2] < 2e-6
    xlims!(left, 0.5, 1.5)
    @test right.targetlimits[].origin[1] ≈ 0.5
    @test right.targetlimits[].widths[1] ≈ 1.0
    @test right.targetlimits[].widths[2] < 2e-6
    @test only(left.scene.plots).color[] != only(right.scene.plots).color[]
    legend = only(filter(c -> c isa Legend, f.content))
    @test sort([entry.label[] for (_, entries) in legend.entrygroups[] for entry in entries]) == ["I", "V"]
end

@testitem "each axis takes the settings of its own name" setup=[SecondaryAxisTests] begin
    p = @plot data((x=[1.,2.,3.], v=[1.,2.,3.], i=[10.,100.,1000.])) * mapping(; x=:x, y=:v, y7=:i) begin
        visual(Lines)
        Axes(y=(;label="Left", reversed=true), y7=(;label="Right", scale=log10, position=:right, limits=(10.,1000.)))
    end
    axes = filter(a -> a isa Axis, Figure(p).content)
    @test length(axes) == 2
    left = only(filter(a -> a.yaxisposition[] == :left, axes))
    right = only(filter(a -> a.yaxisposition[] == :right, axes))
    @test left.ylabel[] == "Left"
    @test left.yscale[] === identity
    @test left.yreversed[]
    @test right.ylabel[] == "Right"
    @test right.yscale[] === log10
    @test !right.yreversed[]
    @test right.targetlimits[].origin[2] ≈ 10.
    @test right.targetlimits[].origin[2] + right.targetlimits[].widths[2] ≈ 1000.
end

@testitem "a list for y draws several columns on one axis" setup=[SecondaryAxisTests] begin
    p = @plot data((x=[1.,2.], a=[1.,10.], b=[10.,100.])) * mapping(; x=:x, y=[:a, :b], color=ydims()) begin
        visual(Scatter)
        Axes(y=(;scale=log10, label="Shared"))
    end
    axis = only(filter(a -> a isa Axis, Figure(p).content))
    @test axis.yscale[] === log10
    @test axis.ylabel[] == "Shared"
    @test sort(reduce(vcat, [last.(plot[1][]) for plot in axis.scene.plots])) == [1.,10.,10.,100.]
end

@testitem "separate layers can map y2, and hidden layers do not create axes" setup=[SecondaryAxisTests] begin
    p = @plot data((x=[0.,1.], y=[0.,1e-6])) * mapping(:x,:y) begin
        visual(Lines)
        @invisible mapping(; y2=:y) * visual(Scatter)
        Axes(y2=(;position=:right))
    end
    @test length(filter(a -> a isa Axis, Figure(p).content)) == 1
    rightonly = @plot data((x=[0.,1.], y=[0.,1e-6])) * mapping(; x=:x, y2=:y) begin
        visual(Lines)
        Axes(y2=(;position=:right))
    end
    axes = filter(a -> a isa Axis, Figure(rightonly).content)
    right = only(filter(a -> a.yaxisposition[] == :right, axes))
    @test last.(only(right.scene.plots)[1][]) ≈ [0.,1e-6]
    @test right.targetlimits[].widths[2] < 2e-6
    @test right.targetlimits[].widths[1] < 2
end

@testitem "color guides can be hidden with independent y scales" setup=[SecondaryAxisTests] begin
    hidden = @plot data((x=[1.,2.], a=[1.,2.], b=[3.,4.])) * mapping(;x=:x,y=:a,y2=:b,color=ydims()) begin
        visual(Lines)
        Axes(y2=(;position=:right))
        Theme(Legend=(;show=false))
    end
    @test !any(c -> c isa Legend, Figure(hidden).content)
end
