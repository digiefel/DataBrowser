@testitem "a code view runs a script at `run!`, and after each save once someone chose so" begin
    using DataBrowserAPI, DataBrowserCore
    using DataBrowserCore.Workspace: CodeView, Failure, items, output, run!, stop!, visualize!, write!
    import DataBrowserAPI
    folder = mktempdir()
    result = joinpath(folder, "result.txt")
    struct ScriptsProject <: DataBrowserAPI.AbstractProject end
    DataBrowserAPI.sources(::ScriptsProject) = []
    DataBrowserAPI.project_folder(::ScriptsProject) = folder
    save(text) = write(joinpath(folder, "total.jl"), text)
    ## A variable may have the name of the file.
    save("""
        using DataBrowserCore.Workspace: items
        double(x) = begin
            twice = 2x
            twice
        end
        total = 0
        for n in 1:3
            part = double(n)
            global total += part
        end
        write(joinpath(@__DIR__, "result.txt"), string(total, " in ", length(items(workspace))))
        """)
    write(joinpath(folder, "other.jl"), "write(joinpath(@__DIR__, \"other.txt\"), \"\")")
    workspace = open_workspace(ScriptsProject())
    waits(f) = timedwait(f, 20; pollint=0.02) === :ok
    state() = read(workspace, "view/code/run").state
    try
        view = visualize!(workspace, CodeView(; code="file/total.jl"); id="code")
        value(name, f="script") = output(view).variables[f][name]
        ## To show a script does not run it.
        output(view)
        @test read(workspace, "view/code/run").mode == "single" && state() == "behind" && !isfile(result)
        run!(view)
        @test read(result, String) == "12 in 0" && state() == "current"
        @test (value("total"), value("total:1"), value("part"), value("n")) == (12, 0, 6, 3)
        ## A function has values after the first run that knows about them.
        value("twice", "double")
        run!(view)
        @test value("twice", "double") == 6

        ## An error says where it is, and the values from before it stay.
        save("result = 1 + 1\na = result\nfor n in 1:3\n    n == 2 && error(\"stop here\")\nend\nb = a\n")
        @test waits(() -> state() == "behind") && value("a") isa Failure
        run!(view)
        failed = output(view).script.error
        @test failed.line == 4 && occursin("stop here", failed.message)
        @test value("a") == 2 && value("n") == 2 && value("b") isa Failure
        ## A name that left the script is gone.
        save("c = result\n")
        @test waits(() -> state() == "behind")
        run!(view)
        @test output(view).script.error.line == 1

        ## `stop!` ends the script before its next statement.
        save("a = 1 + 1\nsleep(1)\nwrite(joinpath(@__DIR__, \"late.txt\"), \"\")\n")
        running = @async run!(view)
        @test waits(() -> state() == "running")
        stop!(view)
        wait(running)
        @test state() == "behind" && !isfile(joinpath(folder, "late.txt"))

        ## After each save, until the code view shows another file.
        save("a = 3 + 1\n")
        write!(workspace, "view/code/run", "continuous")
        @test waits(() -> value("a") == 4)
        save("a = 4 + 1\n")
        @test waits(() -> value("a") == 5)
        write!(workspace, "view/code/input/code", "file/other.jl")
        output(view)
        @test read(workspace, "view/code/run").mode == "single" && !isfile(joinpath(folder, "other.txt"))
    finally
        close_workspace!(workspace)
    end
end
