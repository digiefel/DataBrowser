@testsetup module LegendTests

using Test, DataBrowserPlots, Grafico, Makie

# Each section of the figure's legend: its title and its entries' texts.
function sections(drawn)
    legend = only(filter(c -> c isa Legend, drawn.content))
    return [(title, [entry.label[] for entry in entries]) for (title, entries) in legend.entrygroups[]]
end

lines(pairs) = [(V=v, I=v / R, Chip=c, Site=s) for (c, s, R) in pairs for v in (0.0, 1.0)]

export Lines, R, Scales, Scatter, Theme, @plot, binned, bottom, data, figure, lines, mapping, plot, sections, visual

end

@testitem "roles share a legend section when one of them determines the others" setup=[LegendTests] begin
    paired = lines([("72b", "L", 1.0), ("719a", "R", 3.0)])
    plot = @plot data(paired) * mapping(:V, :I; color=binned(:Chip), linestyle=binned(:Site)) begin
        visual(Lines)
    end
    @test sections(Figure(plot)) == [("Chip, Site", ["72b, L", "719a, R"])]

    crossed = lines([("72b", "L", 1.0), ("72b", "R", 1.5), ("719a", "L", 2.0), ("719a", "R", 3.0)])
    plot = @plot data(crossed) * mapping(:V, :I; color=binned(:Chip), linestyle=binned(:Site)) begin
        visual(Lines)
    end
    @test sections(Figure(plot)) == [("Chip", ["72b", "719a"]), ("Site", ["L", "R"])]
end

@testitem "Theme(Legend = (; merge = ...)) puts roles in one section, with one entry per drawn combination" setup=[LegendTests] begin
    crossed = lines([("72b", "L", 1.0), ("72b", "R", 1.5), ("719a", "L", 2.0), ("719a", "R", 3.0)])
    plot = @plot data(crossed) * mapping(:V, :I; color=binned(:Chip), linestyle=binned(:Site)) begin
        visual(Lines)
        Theme(Legend = (; merge = true))
    end
    @test sections(Figure(plot)) == [("Chip, Site", ["72b, L", "72b, R", "719a, L", "719a, R"])]
    plot = @plot data(crossed) * mapping(:V, :I; color=binned(:Chip), linestyle=binned(:Site)) begin
        visual(Lines)
        Theme(Legend = (; merge = (:color, :linestyle), position = :bottom))
        Scales(color = (; labels = "$(:Chip) at $(:Site)"))
    end
    @test sections(Figure(plot))[1][2][1] == "72b at L"
    paired = lines([("72b", "L", 1.0), ("719a", "R", 3.0)])
    plot = @plot data(paired) * mapping(:V, :I; color=binned(:Chip), linestyle=binned(:Site)) begin
        visual(Lines)
        Theme(Legend = (; merge = false))
    end
    @test sections(Figure(plot)) == [("Chip", ["72b", "719a"]), ("Site", ["L", "R"])]
end

@testitem "roles that each piece cannot show share entries: markers of Scatter, line styles of Lines" setup=[LegendTests] begin
    rows = [(V=v, I=sign * v, Sign=sign > 0 ? "V > 0" : "V < 0") for sign in (1.0, -1.0) for v in (0.0, 1.0)]
    plot = @plot data(rows) * mapping(:V, :I; marker=binned(:Sign), linestyle=binned(:Sign)) begin
        visual(Scatter)
        visual(Lines)
        Theme(Legend = (; merge = (:marker, :linestyle)))
    end
    @test sections(Figure(plot)) == [("Sign", ["V < 0", "V > 0"])]
end

@testitem "a legend text reads a value that no role maps, when the entry determines it" setup=[LegendTests] begin
    rows = [(V=v, I=v / R, Chip=c, Wafer=w) for (c, w, R) in (("72b", "W1", 1.0), ("719a", "W2", 3.0)) for v in (0.0, 1.0)]
    plot = @plot data(rows) * mapping(:V, :I; color=binned(:Chip)) begin
        visual(Lines)
        Scales(color = (; labels = "$(:Chip) on $(:Wafer)"))
        Theme(Legend = (; position = :bottom))
    end
    @test sections(Figure(plot)) == [("Chip", ["72b on W1", "719a on W2"])]

    # Both chips are on one wafer, so the wafer's entry has two chips.
    @test_throws ErrorException Figure(@plot data([(r..., Wafer="W1") for r in rows]) * mapping(:V, :I; linestyle=binned(:Wafer)) begin
        visual(Lines)
        Scales(linestyle = (; labels = "$(:Chip)"))
    end)
end
