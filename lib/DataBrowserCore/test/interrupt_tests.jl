@testitem "Ctrl+C stops the code of the user, and the workspace goes on" begin
    # Another Julia runs the code of the user, since Ctrl+C would also stop the tests. The test of the REPLs in
    # `test/repls` presses the key itself, also on Windows, where a process can't send itself this signal.
    session = raw"""
        using DataBrowserCore, DataBrowserAPI
        struct EmptyProject <: DataBrowserAPI.AbstractProject end
        DataBrowserAPI.sources(::EmptyProject) = DataBrowserAPI.AbstractDataSource[]
        DataBrowserAPI.config(::EmptyProject) = DataBrowserAPI.ProjectConfig(save=false)

        Base.exit_on_sigint(false)
        workspace = open_workspace(EmptyProject())
        wait_workspace_idle!(workspace; timeout=60)
        # When Revise loads, a task of it looks for a REPL 20 times, 0.05 s apart. This session has none, and that task
        # could get the Ctrl+C, so sleep more often than it does.
        foreach(_ -> sleep(0.05), 1:30)
        heard = Channel{Int}(Inf)
        subscribe(revision -> put!(heard, revision), workspace, "views")
        for k in 1:3
            Threads.@spawn begin
                sleep(1)
                workspace.views["view $k"] = TreeView()  # the workspace works while the code of the user waits
                sleep(0.3)
                ccall(:kill, Cint, (Cint, Cint), getpid(), Base.SIGINT)
            end
            println(try sleep(10); "not stopped" catch error; typeof(error) end)
        end
        while isready(heard); take!(heard); end
        workspace.views["last"] = TreeView()
        println(timedwait(() -> isready(heard), 10))
        close_workspace!(workspace)
        """
    if !Sys.iswindows()
        command = `$(Base.julia_cmd()) --startup-file=no --threads=2,1 --project=$(Base.active_project()) -e $session`
        @test readlines(command) == [fill("InterruptException", 3); "ok"]
    end
end
