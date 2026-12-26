# A program of the tests: it opens a window, hidden if its third argument is "hidden", with the page in the folder of its first argument, waits for the message of
# the page, writes a picture of a part of the page into the file of its second argument, and prints the size of the
# picture of a window that does not exist.
using NativeWebViews: Options, Area, run_windows, run_task, open_window, take_picture, quit, EVENTS, print_line

function follow(window::Int, file::String)
    while take!(EVENTS).kind !== :message
    end
    write(file, fetch(take_picture(window, Area(100, 50, 40, 20))))
    print_line(1, "no window: " * string(length(fetch(take_picture(window + 1, Area(0, 0, 10, 10))))))
    quit()
end

function main(folder::String, file::String, hidden::Bool)
    run_windows() do
        window = open_window(Options(; folder, hidden))
        run_task(() -> follow(window, file))
        return nothing
    end || exit(1)
end

main(ARGS[1], ARGS[2], ARGS[3] == "hidden")
