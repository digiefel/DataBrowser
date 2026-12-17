# A program of the tests: it opens two windows with the pages in the folders `a` and `b` of the
# folder in its argument, prints the events of both, closes the first window after its message, and
# quits after the closed event and the second window's message.
using NativeWebViews: Options, run_windows, run_task, open_window, close_window, quit, EVENTS, print_line

function follow(windows::Vector{Int})
    seen = Set{String}()
    while !("1 closed" in seen && any(startswith("2 message"), seen))
        event = take!(EVENTS)
        line = string(event.window) * " " * string(event.kind) * (isempty(event.text) ? "" : " " * event.text)
        print_line(1, line)
        push!(seen, line)
        event.window == windows[1] && event.kind === :message && close_window(windows[1])
    end
    quit()
end

function main(parent::String)
    run_windows() do
        windows = [open_window(Options(; folder=joinpath(parent, name), title=name)) for name in ("a", "b")]
        run_task(() -> follow(windows))
        return nothing
    end || exit(1)
end

main(ARGS[1])
