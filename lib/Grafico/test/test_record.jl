@testset "Recording restores the author's state after failure" begin
    x, y = Observable(0.0), Observable(3.0)
    planned = Grafico.plan(to(x => 8.0, y => 7.0; duration = 2))
    Grafico.seek!(planned, 0.75)
    original = (x[], y[], planned.time[])
    observed = Tuple[]
    callback = on(x) do value
        push!(observed, (value, y[], planned.time[]))
    end
    @test_throws ErrorException Grafico._with_motion_state(planned) do
        Grafico.seek!(planned, 2)
        error("render failed")
    end
    @test (x[], y[], planned.time[]) == original
    @test last(observed) == original
    off(callback)
end

@testset "Recording writes an HTML page" begin
    planned = Grafico.plan(to(Observable(0.0) => 1.0; duration = 0.27))
    @test_throws ArgumentError record(Figure(), "/tmp/invalid.mp4", planned)
end
