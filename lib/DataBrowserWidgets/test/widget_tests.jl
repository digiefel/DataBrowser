@testsetup module WidgetTests
using DataBrowserAPI, DataBrowserCore, DataBrowserWidgets
import DataBrowserCore as DBCore
using DataBrowserWidgets: ChoiceView, widget, choices
using DataBrowserWidgets.Numbers: NumberView
using DataBrowserWidgets.Switches: SwitchView
using DataBrowserWidgets.Calendar: DateView
export DataBrowserAPI, DataBrowserCore, DataBrowserWidgets, DBCore, ChoiceView, NumberView, SwitchView, DateView, widget, choices, parts, views
# The text of each part of `text` with a widget, its name and its view.
parts(text, mod) = [(join(collect(text)[part.first:part.last]), part.name, part.view) for part in DBCore.all_code_parts(text, mod)]
views(text, mod) = last.(parts(text, mod))
end

@testitem "the numbers, switches and dates in code have widgets" setup=[WidgetTests] begin
    using Dates
    found(text) = parts(text, @__MODULE__)
    number(text, name="") = (text, name, NumberView(text, name))
    @test found("σ = -1.5e-3; f(x; n=2) = x[1]; on = true; m = :column; id = 0x1f") == [number("-1.5e-3", "σ"), number("2", "n"), ("true", "on", SwitchView(true))]
    date(text, value) = (text, "", DateView(text, value))
    @test found("Date(2026, 12, 20), Dates.DateTime(\"2026-12-20T14:30:00\")") ==
        [date("Date(2026, 12, 20)", "2026-12-20"), date("Dates.DateTime(\"2026-12-20T14:30:00\")", "2026-12-20T14:30:00")]
    # A date that is known only when the code runs is no constant, so its numbers are.
    @test found("Date(year, 12, 20)") == [number("12"), number("20")]
    # The text of a string is no constant, and neither is what stands inside it.
    @test isempty(found("\"A docstring 5\"\nf() = (label=\"A \\\"b\\\"\", other=\"n = \$(3)\")"))
    @test isempty(found("")) && found("f(3") == [number("3")]
    # The code of a view that nobody changed is the code that it came from, and a click on `true` writes `false`.
    @test all(((text, _, view),) -> DataBrowserCore.as_code(view) == text, found("a = 1.50e-9; b = true; c = Date(2026, 12, 20)"))
    @test only(DBCore.all_code_parts("on = true", @__MODULE__)).click == "false"
    # The output of a view is the value that the code writes.
    text = "1.50e-9; 9; true; Date(2026, 12, 20); DateTime(2026, 12, 20, 14); Time(14, 30)"
    @test DataBrowserAPI.output.(Ref(nothing), views(text, @__MODULE__)) == [1.5e-9, 9, true, Date(2026, 12, 20), DateTime(2026, 12, 20, 14), Time(14, 30)]
end

@testitem "a project adds widgets for its types" setup=[WidgetTests] begin
    using Dates
    struct Pulse
        width::Float64
        height::Float64
    end
    Pulse(; width, height) = Pulse(width, height)
    struct Between end
    const .. = Between()
    fire() = error("The code view ran a function without a widget")
    struct PulseView <: DataBrowserAPI.AbstractView
        width::Float64
        height::Float64
    end
    struct ListView <: DataBrowserAPI.AbstractView
        values::Vector{Any}
    end
    Base.:(==)(a::ListView, b::ListView) = a.values == b.values
    DataBrowserWidgets.widget(::Type{Pulse}, width::Real, height::Real) = PulseView(width, height)
    DataBrowserWidgets.widget(::Type{Pulse}; width::Real, height::Real) = PulseView(width, height)
    DataBrowserWidgets.widget(::Between, first::Date, last::Date) = ListView([first, last])
    DataBrowserWidgets.widget(::typeof(Base.vect), pulses::Pulse...) = ListView(collect(pulses))
    DataBrowserWidgets.choices(::Val{:waveform}) = [:sine => "∿", :square => "⊓"]
    found(text) = parts(text, @__MODULE__)
    view(text) = only(views(text, @__MODULE__))

    @test found("pulse = Pulse(2, 0.8)") == [("Pulse(2, 0.8)", "pulse", PulseView(2, 0.8))]
    @test view("Pulse(; width=2, height=0.8)") == PulseView(2, 0.8)
    # Without a method for these arguments, the parts have the widgets. The left side of a definition is no call.
    @test first.(found("Pulse(2; height=0.8)")) == ["2", "0.8"] && first.(found("Pulse(width, 2) + Pulse(3, height)")) == ["2", "3"]
    @test first.(found("Pulse(; width=2, height=0.8) = nothing")) == ["2", "0.8"]
    # An argument can be a call that has a widget itself, and no other call runs.
    @test view("Date(2026, 1, 1) .. Date(2026, 2, 1)") == ListView([Date(2026, 1, 1), Date(2026, 2, 1)])
    @test view("[Pulse(2, 0.8), Pulse(3, 0.5)]") == ListView([Pulse(2, 0.8), Pulse(3, 0.5)])
    @test isempty(found("[fire()]; Pulse(fire(), fire())"))
    # A symbol of a list has the widget that chooses another one.
    @test found("shape = :sine; other = :cosine") == [(":sine", "shape", ChoiceView(":sine", "waveform"))]
    @test only(DBCore.all_code_parts("shape = :sine", @__MODULE__)).sample == "∿"
    # The error of a method shows at the constant.
    DataBrowserWidgets.widget(::Type{Pulse}, width::Integer, height::Integer) = error("too high")
    @test_throws "too high" DataBrowserAPI.output(nothing, view("Pulse(2, 8)"))
    @test [view.message for view in views("Pulse(2, 8), Date(2026, 2, 31)", @__MODULE__)] == ["too high", "ArgumentError: Day: 31 out of range (1:28)"]
end

@testitem "the colors and symbols of a plot have widgets" setup=[WidgetTests] begin
    using Makie, Makie.Colors
    using DataBrowserAPI: output, selection
    color(text) = (view = only(views(text, @__MODULE__)); (nameof(typeof(view)), view.color))
    # Every way to write a color gives the same kind of value: red, green, blue and the opacity.
    @test color("\"#f80\"") == color("\"#ff8800\"") == color("colorant\"#ff8800\"") == (:ColorView, "#ff8800ff")
    @test color(":red") == color("RGBf(1, 0, 0)") == color("RGBAf(1, 0, 0, 1)") == (:ColorView, "#ff0000ff")
    @test color("(:red, 0.5)") == color("(\"#ff0000\", 0.5)") == (:ColorView, "#ff000080")
    @test isempty(views("\"a text\"; :column", @__MODULE__)) && parts("(:column, 0.5)", @__MODULE__) == [("0.5", "", NumberView("0.5", ""))]
    # `:gold` is a color and a colormap.
    @test first(color(":gold")) === :ColorView && any(==(:gold) ∘ first, choices(Val(:colormap)))
    @test views(":dash; :viridis; :star5", @__MODULE__) == [ChoiceView(":dash", "linestyle"), ChoiceView(":viridis", "colormap"), ChoiceView(":star5", "marker")]
    # A list gives its values as the output, and the chosen one as the selection.
    chosen(text) = selection(nothing, only(views(text, @__MODULE__)))
    @test chosen(":dash") === :dash
    @test chosen("(:red, 0.5)") ≈ RGBAf(1, 0, 0, 0.5) atol = 0.01
    @test ":dash" in [choice.text for choice in output(nothing, only(views(":dash", @__MODULE__)))]
    # Makie takes every symbol of the lists.
    @test all(((name, _),) -> Makie.to_colormap(name) isa Vector, choices(Val(:colormap)))
    interval = only(views("0.50 .. 3", @__MODULE__))
    @test output(nothing, interval) == 0.5 .. 3
    @test (interval.low, interval.high) == ("0.50", "3") && DBCore.rewritten("0.50 .. 3", DataBrowserCore.as_code(typeof(interval)("0.50", "4")), @__MODULE__) == "0.50 .. 4"
end

@testitem "each group of widgets switches off and on" setup=[WidgetTests] begin
    using Makie
    struct Empty <: DataBrowserAPI.AbstractProject end
    DataBrowserAPI.sources(::Empty) = []
    folder = mktempdir()
    DataBrowserAPI.project_folder(::Empty) = folder
    workspace = DBCore.open_workspace(Empty())
    text = "on = true; width = 9; color = :crimson; line = :dash"
    kinds() = [nameof(typeof(view)) for view in views(text, @__MODULE__)]
    all_kinds = [:SwitchView, :NumberView, :ColorView, :ChoiceView]
    try
        @test keys(DBCore.modules(workspace)) == Set(["Numbers", "Switches", "Calendar", "Colors", "PlotSymbols"]) && kinds() == all_kinds
        for (name, gone) in ("Switches" => :SwitchView, "Numbers" => :NumberView, "Colors" => :ColorView, "PlotSymbols" => :ChoiceView), _ in 1:2
            DBCore.write!(workspace, "modules", Dict(name => false))
            @test kinds() == filter(!=(gone), all_kinds)
            DBCore.write!(workspace, "modules", Dict(name => true))
            @test kinds() == all_kinds
        end
    finally
        DBCore.close_workspace!(workspace)
    end
end
