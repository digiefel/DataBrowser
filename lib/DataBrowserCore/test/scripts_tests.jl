@testitem "a code view runs a script at `Run`, and after each save once someone chose so" begin
    using DataBrowserAPI, DataBrowserCore
    using DataBrowserAPI: ViewInput
    using DataBrowserCore: CodeView, Failure, output, send
    import DataBrowserAPI
    folder = mktempdir()
    result = joinpath(folder, "result.txt")
    struct ScriptsProject <: DataBrowserAPI.AbstractProject end
    DataBrowserAPI.sources(::ScriptsProject) = []
    DataBrowserAPI.project_folder(::ScriptsProject) = folder
    save(text) = write(joinpath(folder, "total.jl"), text)
    ## A variable may have the name of the file.
    save("""
        double(x) = begin
            twice = 2x
            twice
        end
        total = 0
        for n in 1:3
            part = double(n)
            global total += part
        end
        write(joinpath(@__DIR__, "result.txt"), string(total, " in ", length(keys(workspace.items))))
        """)
    write(joinpath(folder, "other.jl"), "write(joinpath(@__DIR__, \"other.txt\"), \"\")")
    workspace = open_workspace(ScriptsProject())
    ## A script runs in `Main`, where the REPL has the workspace.
    @eval Main workspace = $workspace
    waits(f) = timedwait(f, 20; pollint=0.02) === :ok
    state() = read(workspace, "views/code/run").state
    try
        workspace.views["code"] = CodeView()
        workspace["views/code/input/code"] = "files/total.jl"
        view = workspace.views["code"]
        value(name, f="top-level") = output(view).variables[f][name]
        ## To show a script does not run it.
        output(view)
        @test read(workspace, "views/code/run").mode == "single" && state() == "behind" && !isfile(result)
        wait(send(view, Run()))
        @test read(result, String) == "12 in 0" && state() == "current"
        @test (value("total"), value("total:1"), value("part"), value("n")) == (12, 0, 6, 3)
        ## A function has values after the first run that knows about them.
        value("twice", "double")
        wait(send(view, Run()))
        @test value("twice", "double") == 6 && @eval(Main, total) == 12

        ## An error says where it is, and the values from before it stay.
        save("result = 1 + 1\na = result\nfor n in 1:3\n    n == 2 && error(\"stop here\")\nend\nb = a\n")
        @test waits(() -> state() == "behind") && value("a") isa Failure
        wait(send(view, Run()))
        failed = output(view).script.error
        @test failed.line == 4 && occursin("stop here", failed.message)
        @test value("a") == 2 && value("n") == 2 && value("b") isa Failure
        ## `Stop` ends the script before its next statement.
        save("a = 1 + 1\nsleep(1)\nwrite(joinpath(@__DIR__, \"late.txt\"), \"\")\n")
        running = @async wait(send(view, Run()))
        @test waits(() -> state() == "running")
        send(view, Stop())
        wait(running)
        @test state() == "behind" && !isfile(joinpath(folder, "late.txt"))

        ## After each save, until the code view shows another file.
        save("a = 3 + 1\n")
        send(view, Start())
        @test waits(() -> value("a") == 4)
        save("a = 4 + 1\n")
        @test waits(() -> value("a") == 5)
        workspace["views/code/input/code"] = "files/other.jl"
        output(view)
        @test read(workspace, "views/code/run").mode == "single" && !isfile(joinpath(folder, "other.txt"))

        ## The other file is shown before anything reads the code view, as after a restart of Julia.
        workspace["views/code/input/code"] = "files/total.jl"
        send(view, Start())
        workspace["views/code/input/code"] = "files/other.jl"
        @test read(workspace, "views/code/run").mode == "single"
        ## A script that is gone says so, and stays readable.
        wait(send(view, Run()))
        rm(joinpath(folder, "other.jl"))
        @test read(workspace, "views/code/run").state == "behind"
        wait(send(view, Run()))
        @test read(workspace, "views/code/run").state == "current"
        ## A Julia file of the folder `mods` is no script, also when it is off.
        mkpath(joinpath(folder, "mods"))
        write(joinpath(folder, "mods", "part.jl"), "module Part end")
        workspace["views/code/input/code"] = "files/mods/part.jl"
        @test output(view).script === nothing
        ## A code view outside the workspace has the code alone.
        @test only(output(workspace, ViewInput("files/total.jl"), ViewInput(String[]), CodeView()).pieces).text == "a = 4 + 1\n"
    finally
        close_workspace!(workspace)
    end

    ## A script that runs after each save also runs when the project opens again with its code view.
    save("a = 5 + 1\n")
    workspace = open_workspace(ScriptsProject())
    try
        workspace.views["again"] = CodeView()
        workspace["views/again/input/code"] = "files/total.jl"
        send(workspace.views["again"], Start())
    finally
        close_workspace!(workspace)
    end
    save("a = 6 + 1\n")
    workspace = open_workspace(ScriptsProject())
    try
        view = workspace.views["again"]
        @test read(workspace, "views/again/run").mode == "continuous"
        @test waits(() -> output(view).variables["top-level"]["a"] == 7)
    finally
        close_workspace!(workspace)
    end
end
