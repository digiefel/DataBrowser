# Test the program DataBrowserLive with real windows. The test connects to it twice, as two Julia hosts do, and each
# connection opens a window. When a connection closes, its window closes too, and after the last one the program ends:
#
#     host 1 opens window 1, host 2 opens window 2 ──▶ host 2 leaves: window 1 stays ──▶ host 1 leaves: the program ends
#
# The windows need a display, so run the test under `xvfb-run` on Linux without one.
using Test
include("../TerminalServer/test/page.jl")

@testset "windows close with their host" begin
    mktempdir() do parent
        content = mkpath(joinpath(parent, "content"))
        write(joinpath(content, "index.html"), "<!DOCTYPE html>")
        program = open(desktop_app(joinpath(parent, "terminals")))
        address = readline(program)
        ## The first window of a system can take long, because its web view starts with it.
        open_window(host) = (send(host, Dict("op" => "request", "id" => 1, "address" => "window/", "name" => "window.open",
            "arguments" => Dict("folder" => content))); next(host, 1; timeout=60)["result"])
        windows(host) = sort(ask(host, 2, Dict("op" => "read", "address" => "window/"))["values"])

        host, other = Page(address), Page(address)
        window, other_window = open_window(host), open_window(other)
        @test windows(host) == [window, other_window]
        close(other.socket)
        @test timedwait(() -> windows(host) == [window], 30) == :ok
        close(host.socket)
        @test timedwait(() -> process_exited(program), 30) == :ok
        @test success(program)
    end
end
