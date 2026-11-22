# A terminal is a view of a process. The workspace holds its declaration and its state, as it does
# for every view, and nothing else: the process runs in the *terminal server*, a program that the
# client starts, which also keeps what the process prints.
#
# ```text
#     the workspace (databrowser.toml)              the terminal server
#     view/<id>/state/command, args, folder,        terminal/<id>/output    what the process prints
#       env, limit        what to start      ──▶    terminal/<id>/input     what is typed
#     view/<id>/state/scrollBack                    terminal/<id>/size      rows and columns
#                                                   terminal/<id>/status    running or exited
# ```
#
# A client that shows the view reads the state and asks the server to start the terminal with the
# id of the view. The server changes nothing for a terminal that runs, and starts a new process
# for one that it does not hold, as after a restart of the machine. The server therefore needs no
# list of terminals: the state of the views is that list.
#
# The view type is here, beside `TableView`, because it needs only the view contract of
# DataBrowserAPI: it has no input of items, and Julia runs none of its code.
#
# TODO: the plan gives a terminal the output `stdout`, which another view reads through a `Link`.
# The bytes are in the terminal server, at `terminal/<id>/output`, and no `Link` reaches them yet.

"""
    TerminalView(; command="", args=String[], folder="", env=Dict(), limit=2^30, scrollBack=0)

A view of kind `:terminal`: a process, such as a shell, with what it prints and what a person
types into it. A client runs the process in its terminal server, so the process keeps running
while the client and the Julia process restart.

All the fields are state. The first five say what to start. A client reads them when it shows
the view, and starts the process unless it already runs, so a change takes effect at the next
start of the process:

- `command` is the program to run. When it is empty, the terminal runs the shell of the user.
- `args` holds the arguments of the program.
- `folder` is the folder in which the program starts. When it is empty, the program starts in the
  folder of the workspace.
- `env` holds environment variables for the program, by their name. The program also has the
  environment of the client.
- `limit` is the largest number of bytes of output that the terminal server keeps. Beyond it, the
  server drops the oldest output. With `limit=0`, the server keeps everything.

A client writes the last field:

- `scrollBack` is how far the terminal is scrolled back: the number of lines between the last line
  on screen and the last line that the process printed. With 0, the terminal shows the latest
  output and follows it.

```julia
visualize!(workspace, TerminalView(); id="shell")
visualize!(workspace, TerminalView(; command="julia", args=["--project"], env=Dict("JULIA_NUM_THREADS" => "4")); id="repl")
```

After a restart of the machine, the terminal shows its old output, and a new process of the same
command prints after it.
"""
struct TerminalView <: AbstractView
    command::String
    args::Vector{String}
    folder::String
    env::Dict{String,String}
    limit::Int
    scrollBack::Int
end
TerminalView(; command::AbstractString="", args::Vector{String}=String[], folder::AbstractString="",
    env::AbstractDict=Dict{String,String}(), limit::Integer=2^30, scrollBack::Integer=0) =
    TerminalView(command, args, folder, env, limit, scrollBack)
DataBrowserAPI.kind(::Type{TerminalView}) = :terminal
