@testset "Motion authoring and repeatable seeking" begin
    value = Observable(2.0)
    notifications = Ref(0)
    listener = on(value) do _
        notifications[] += 1
    end
    motion = sequence(
        to(value => 10.0; duration = 2, ease = identity),
        hold(0.5),
        to(value => -5.0; duration = 3, ease = identity),
        to(value => 7.0; duration = 1, ease = identity),
    )
    planned = Grafico.plan(motion)
    @test value[] == 2.0
    @test notifications[] == 0
    @test Grafico.duration(planned) == Grafico.duration(motion) == 6.5
    for (time, expected) in ((4.3, 1.0), (0.3, 3.2), (5.75, -2.0),
                             (2.2, 10.0), (6.5, 7.0), (-3, 2.0), (50, 7.0))
        Grafico.seek!(planned, time)
        @test value[] ≈ expected
        @test planned.time[] == clamp(time, 0, 6.5)
    end
    @test_throws ArgumentError Grafico.seek!(planned, NaN)
    @test_throws ArgumentError Grafico.seek!(planned, Inf)
    off(listener)

    # A closed path contains information that its identical endpoints cannot encode.
    path = Observable(0.37)
    custom = Grafico.plan(along(path, (start, u) -> start + 0.25sinpi(8u); duration = 4))
    for time in (0.17, 3.131, 0.7, 4.0, 1.11, 0.0)
        Grafico.seek!(custom, time)
        @test path[] ≈ 0.37 + 0.25sinpi(2time)
    end

    # Values are captured when planned, including mutable starts and destinations.
    initial = [1.0, 2.0]
    target = [5.0, 8.0]
    points = Observable(initial)
    description = to(points => target; duration = 2, ease = identity)
    initial[1] = 2.0
    captured = Grafico.plan(description)
    initial[1] = 100.0
    target[1] = 200.0
    Grafico.seek!(captured, 0.5)
    @test points[] == [2.75, 3.5]
    points[][1] = -100.0
    Grafico.seek!(captured, 2)
    @test points[] == [5.0, 8.0]
    Grafico.seek!(captured, 0)
    @test points[] == [2.0, 2.0]
end

@testset "Motion composition" begin
    x, y = Observable(0.0), Observable(10.0)
    description = together(
        to(x => 8.0; duration = 4, ease = identity),
        sequence(hold(1), to(y => -2.0; duration = 2, ease = identity)),
    )
    planned = Grafico.plan(retime(description; duration = 8))
    Grafico.seek!(planned, 3.0)
    @test (x[], y[]) == (3.0, 7.0)
    Grafico.seek!(planned, 7.0)
    @test (x[], y[]) == (7.0, -2.0)

    sources = [Observable(0.0) for _ in 1:3]
    cascade = Grafico.plan(stagger([to(s => 1.0; duration = 2, ease = identity) for s in sources]; gap = 0.5))
    @test Grafico.duration(cascade) == 3.0
    Grafico.seek!(cascade, 0.75)
    @test getindex.(sources) == [0.375, 0.125, 0.0]
    Grafico.seek!(cascade, 2.75)
    @test getindex.(sources) == [1.0, 1.0, 0.875]
    @test Grafico.duration(sequence()) == 0
    @test Grafico.duration(together()) == 0
    @test Grafico.duration(stagger()) == 0
    held = Grafico.plan(hold(2))
    Grafico.seek!(held, 0.7)
    @test held.time[] == 0.7

    @test_throws ArgumentError hold(-1)
    @test_throws ArgumentError to(x => 1; duration = Inf)
    @test_throws ArgumentError stagger(hold(1); gap = -1)
    @test_throws ArgumentError retime(hold(0); duration = 1)
    @test_throws ArgumentError retime(hold(1); duration = 0)
end

@testset "Conflicting writes are rejected before publication" begin
    value = Observable(0.0)
    @test_throws ArgumentError to(value => 1, value => 2)
    @test_throws ArgumentError to(1 => 2)
    @test_throws ArgumentError to()
    for (a, b) in ((2, 3), (3, 2), (0, 2), (2, 0), (0, 0))
        @test_throws ArgumentError Grafico.plan(together(
            to(value => 1; duration = a), to(value => 2; duration = b)))
    end
    @test_throws ArgumentError Grafico.plan(stagger(
        to(value => 1; duration = 2), to(value => 2; duration = 2); gap = 1))
    @test value[] == 0

    serial = Grafico.plan(sequence(
        to(value => 1; duration = 0), to(value => 2; duration = 0),
        to(value => 4; duration = 2, ease = identity),
        to(value => 10; duration = 0),
        to(value => 14; duration = 2, ease = identity)))
    Grafico.seek!(serial, 0)
    @test value[] == 2
    Grafico.seek!(serial, 1)
    @test value[] == 3
    Grafico.seek!(serial, 2)
    @test value[] == 10
    Grafico.seek!(serial, 3)
    @test value[] == 12
    Grafico.seek!(serial, 0)
    @test value[] == 2
end

@testset "Native Makie values" begin
    values = [
        (Observable(0), 10, 5),
        (Observable(false), true, false),
        (Observable(:a), :b, :a),
        (Observable((0.0, 2.0)), (4.0, 8.0), (2.0, 5.0)),
        (Observable((x = 0.0, y = 2.0)), (x = 4.0, y = 8.0), (x = 2.0, y = 5.0)),
        (Observable(zeros(2, 2)), ones(2, 2), fill(0.5, 2, 2)),
        (Observable(Point2f[(0, 0), (1, 1)]), Point2f[(2, 4), (3, 5)], Point2f[(1, 2), (2, 3)]),
        (Observable(RGBAf(1, 0, 0, 1)), RGBAf(0, 0, 1, 0), RGBAf(0.5, 0, 0.5, 0.5)),
        (Observable(Rect2f(0, 0, 2, 2)), Rect2f(2, 4, 6, 8), Rect2f(1, 2, 4, 5)),
    ]
    for (observable, target, middle) in values
        planned = Grafico.plan(to(observable => target; duration = 2, ease = identity))
        Grafico.seek!(planned, 1)
        @test observable[] == middle
        Grafico.seek!(planned, 2)
        @test observable[] == target
    end
    ragged = Observable([1.0, 2.0])
    planned = Grafico.plan(to(ragged => [3.0]; duration = 2))
    Grafico.seek!(planned, 1)
    @test ragged[] == [1.0, 2.0]
    Grafico.seek!(planned, 2)
    @test ragged[] == [3.0]
end

@testset "The same motion drives ordinary Grafico Observables" begin
    angle, stretch = Observable(0.0), Observable(1.0)
    source = Point2d[(1, 0), (0, 1), (-1, 0)]
    rows = lift(angle, stretch) do a, s
        (; x = [cos(a) * s * p[1] - sin(a) * p[2] for p in source],
           y = [sin(a) * s * p[1] + cos(a) * p[2] for p in source])
    end
    alpha = Observable(1.0)
    window = Observable((-2.0, 2.0))
    calls = Ref(0)
    counted = transformation(p -> (calls[] += 1; p))
    graph = data(rows) * mapping(:x, :y) * counted * visual(Scatter; alpha, color = Cycled(1)) *
            Axes(x = (limits = window,), y = (limits = (-2., 2.),))
    fig = Figure(graph)
    axis, points = only(axes_of(fig)), only(plots_of(fig, Scatter))
    planned = Grafico.plan(sequence(
        together(to(angle => π / 2, stretch => 1.5; duration = 2, ease = identity)),
        to(alpha => 0.25, window => (-1.0, 1.0); duration = 1, ease = identity)))
    Grafico.seek!(planned, 2)
    @test points[1][] ≈ Point2d[(0, 1.5), (-1, 0), (0, -1.5)] atol = 1e-12
    before = calls[]
    Grafico.seek!(planned, 2.5)
    @test points.alpha[] == 0.625
    @test axis.limits[][1] == (-1.5, 1.5)
    @test calls[] == before
    @test only(axes_of(fig)) === axis
    @test only(plots_of(fig, Scatter)) === points
    @test size(colorbuffer(fig), 1) > 0
    Grafico.seek!(planned, 0)
    @test points[1][] ≈ source
end

@testset "Coupled motion publishes one consistent set of source values" begin
    x, y = Observable(0.0), Observable(0.0)
    planned = Grafico.plan(to(x => 1.0, y => 2.0; duration = 1, ease = identity))
    observed = Tuple{Float64,Float64,Float64}[]
    listeners = [on(source) do _
        push!(observed, (x[], y[], planned.time[]))
    end for source in (x, y, planned.time)]
    Grafico.seek!(planned, 0.25)
    @test observed == fill((0.25, 0.5, 0.25), 3)
    empty!(observed)
    Grafico.seek!(planned, 0)
    @test observed == fill((0.0, 0.0, 0.0), 3)
    foreach(off, listeners)

    # Changing both column lengths must never expose a mismatched table.
    horizontal = Observable([0.0, 1.0])
    vertical = Observable([1.0, 2.0])
    fig = Figure(data((x = horizontal, y = vertical)) * mapping(:x, :y) * visual(Lines))
    line = only(plots_of(fig, Lines))
    lengths = Grafico.plan(to(horizontal => [0.0, 1.0, 2.0], vertical => [3.0, 4.0, 5.0]))
    Grafico.seek!(lengths, Grafico.duration(lengths))
    @test only(plots_of(fig, Lines)) === line
    @test line[1][] == Point2d[(0, 3), (1, 4), (2, 5)]
    Grafico.seek!(lengths, 0)
    @test line[1][] == Point2d[(0, 1), (1, 2)]
end

# A figure as if a window showed it. `refresh` stands for a refresh of the screen.
function figure_in_window(plot)
    fig = Figure(plot)
    events(fig).window_open[] = true
    return fig, () -> notify(events(fig).tick)
end
waits_for(condition) = timedwait(condition, 20; pollint = 0.005) === :ok
# What `display` prints.
function printed(value)
    io = IOBuffer()
    pushdisplay(TextDisplay(io))
    try
        display(value)
    finally
        popdisplay()
    end
    return String(take!(io))
end

@testset "To display a timeline plays it from its present time to its end" begin
    value = Observable(0.0)
    timeline = Grafico.plan(sequence(to(value => 1.0; duration = 0.6, ease = identity), to(value => 3.0; duration = 0.4, ease = identity)))
    ## Without a window, it is printed.
    @test startswith(printed(timeline), "Timeline(2 changes")
    @test timeline.time[] == 0 && value[] == 0

    fig, refresh = figure_in_window(data((x = 1:3, y = 1:3)) * mapping(:x, :y) * visual(Lines))
    seen = Tuple{Float64, Float64}[]
    on(time -> push!(seen, (time, value[])), timeline.time)
    @test printed(timeline) == ""
    ## The first steps can compile.
    @test waits_for(() -> timeline.time[] > 0)
    before = length(seen)
    foreach(_ -> (refresh(); sleep(0.01)), 1:10)
    @test length(seen) >= before + 8
    ## A window that nobody sees tells of no refresh. The timeline goes on all the same.
    @test waits_for(() -> timeline.time[] == 1)
    @test value[] == 3 && issorted(seen)
    @test all(((time, value),) -> value ≈ (time < 0.6 ? time / 0.6 : 1 + 5(time - 0.6)), seen)
    ## At its end, nothing is left to play.
    @test startswith(printed(timeline), "Timeline(2 changes") && timeline.time[] == 1

    ## `seek!` stops it, and to display it goes on from there.
    longer = Grafico.plan(to(value => 0.0; duration = 60, ease = identity))
    display(longer)
    @test occursin("playing", string(longer))
    @test waits_for(() -> longer.time[] > 0)
    Grafico.seek!(longer, 30)
    refresh()
    sleep(0.1)
    @test longer.time[] == 30 && !occursin("playing", string(longer))
    display(longer)
    @test waits_for(() -> longer.time[] > 30)
    @test longer.time[] < 50
    Grafico.seek!(longer, 60)
    events(fig).window_open[] = false
end

# Julia needs 1.5 seconds to compile this.
@generated slow_to_compile(::Val{N}) where N = (Libc.systemsleep(1.5); N)

@testset "A timeline stands still while Julia compiles what it shows" begin
    fig, _ = figure_in_window(data((x = 1:3, y = 1:3)) * mapping(:x, :y) * visual(Lines))
    value = Observable(0.0)
    timeline = Grafico.plan(to(value => 1.0; duration = 1))
    on(value) do value
        value > 0 && Base.invokelatest(slow_to_compile, Val(1))
    end
    seen = Float64[]
    on(time -> push!(seen, time), timeline.time)
    display(timeline)
    @test waits_for(() -> timeline.time[] == 1)
    @test count(0.1 .< seen .< 0.9) > 5
    events(fig).window_open[] = false
end

@testset "A viewer plays the change of a whole plot, and Julia all else" begin
    line(y) = data((x = 1:3, y = y)) * mapping(:x, :y) * visual(Lines)
    fig, _ = figure_in_window(line([1, 2, 3]))
    markersize = Observable(1.0)
    timeline = Grafico.plan(sequence(to(markersize => 5.0; duration = 0.2), to(fig => line([3, 2, 1]); duration = 0.4, ease = u -> u^2)))
    played, finished = Any[], Ref(0)
    shown() = only(plots_of(fig, Lines))[1][]
    before = Grafico.VIEWER[]
    Grafico.VIEWER[] = (change!, plot, seconds, ease) -> begin
        @test Grafico.shows_plot(fig, plot)
        push!(played, (; seconds, shares = ease.((0, 1)), times = Float64[]))
        change!()
        times = last(played).times
        on(time -> push!(times, time), timeline.time)
        change! -> (finished[] += 1; change!())
    end
    try
        display(timeline)
        @test waits_for(() -> timeline.time[] == timeline.stop)
        change = only(played)
        @test markersize[] == 5
        @test 0.2 < change.seconds <= 0.4 && all(change.shares .≈ (0, 1))
        @test length(change.times) > 2 && issorted(change.times)
        @test shown() == Point2d[(1, 3), (2, 2), (3, 1)]
        @test finished[] == 0

        ## If the user stops it, the viewer gets the figure of that time.
        slower = Grafico.plan(to(fig => line([1, 2, 3]); duration = 60, ease = identity))
        display(slower)
        @test waits_for(() -> length(played) == 2 && slower.time[] > 0)
        @test shown() == Point2d[(1, 1), (2, 2), (3, 3)]
        Grafico.seek!(slower, 30)
        @test finished[] == 1 && fig isa Figure
        @test Grafico._figure_compilation(fig).declaration[] isa Grafico._MorphedPlot
        ## From between two plots, Julia plays it.
        display(slower)
        @test waits_for(() -> slower.time[] > 30)
        @test length(played) == 2
        Grafico.seek!(slower, 60)
        @test finished[] == 1
    finally
        Grafico.VIEWER[] = before
        events(fig).window_open[] = false
    end
end
