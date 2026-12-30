# What the user types into the REPL of `runtests.jl`, in place of `open_browser(workspace)`: share the REPL
# with the desktop app, without a window, and write the address of the app into a file.
using DataBrowser

# The app runs from its source, or from the folder that the variable LIVE_BUNDLE names, which holds the
# compiled app.
include("../../lib/DataBrowserLive/test/from_source.jl")
const BUNDLE = get(ENV, "LIVE_BUNDLE", "")
DataBrowser.desktop_command() = isempty(BUNDLE) ? APP_FROM_SOURCE :
    `$(joinpath(BUNDLE, "bin", Sys.iswindows() ? "databrowser-live.exe" : "databrowser-live"))`
DataBrowser.desktop_depot() = isempty(BUNDLE) ? join(DEPOT_PATH, Sys.iswindows() ? ';' : ':') : joinpath(BUNDLE, "share", "julia")

# The revision of the code of a project that prints and runs a program. If sharing the REPL changed it,
# DataBrowser would compute every result again.
project_code() = (println("text"), run(`program`))
revision() = DataBrowser.DataBrowserCore.CodeRevisions.code_revision(Any[project_code]).hash

const APP = DataBrowser.desktop_app()
const REVISION = revision()
DataBrowser.share_repl!(APP)
same_revision() = Base.invokelatest(revision) == REVISION

# The screens of the REPLs go into a temporary folder.
const OUTPUTS = mktempdir(; cleanup=false)
DataBrowser.terminal_outputs(_) = OUTPUTS
const REPLS = DataBrowser.REPLs(OUTPUTS)

# An empty workspace, which two servers offer. An agent runs code in the REPLs at the address of either.
workspace = open_workspace(define_project("Agents"; sources=[], config=ProjectConfig(save=false)))
const SERVER = DataBrowser.serve(workspace)
const OTHER_SERVER = DataBrowser.serve(workspace)

# Print as a C library does.
puts(text) = ccall(:puts, Cint, (Cstring,), text)

write(ENV["ADDRESS_FILE"] * ".new", join([APP.address, DataBrowser.address(SERVER), DataBrowser.address(OTHER_SERVER)], "\n"))
mv(ENV["ADDRESS_FILE"] * ".new", ENV["ADDRESS_FILE"])

Threads.@spawn begin
    path = ENV["DUMP"]
    while !isfile(path * ".ask"); sleep(0.2); end
    open(path, "w") do io
        println(io, "pending ", unsafe_load(cglobal(:jl_signal_pending, Cint)))
        all = Any[("main", DataBrowser.SHARED[].relay, Base.active_repl_backend)]
        for (id, r) in DataBrowser.HOST_REPLS; push!(all, (id, r.relay, r.backend)); end
        for (id, relay, backend) in all
            t = backend.backend_task
            println(io, id, " in_eval ", backend.in_eval, " interrupting ", relay.interrupting[], " raw ", relay.raw, " socket ", relay.socket !== nothing,
                " task ", UInt(pointer_from_objref(t)), " tid ", Threads.threadid(t), " queue ", typeof(t.queue), " state ", t.state, " lock ", relay.lock.locked_by === t, " ", relay.lock.locked_by, " text ", bytesavailable(relay.text), " textlock ", relay.text.cond.lock.locked_by, " evaluating same ", relay.evaluating === t, " exc ", t._isexception)
        end
        flush(io)
        ccall(@static(Sys.iswindows() ? :_dup2 : :dup2), Cint, (Cint, Cint), Sys.iswindows() ? ccall(:_open_osfhandle, Cint, (Ptr{Cvoid}, Cint), Base.cconvert(Ptr{Cvoid}, Libc._get_osfhandle(RawFD(fd(io)))), 0) : fd(io), 2)
        ccall(:jl_print_task_backtraces, Cvoid, (Cint,), 0)
    end
end

# Stands for a task of another package that runs on the first thread, and survives the exceptions that it gets.
@async while true
    try
        sleep(0.001)
    catch error
        DataBrowser.DataBrowserCore.trace("another task got the exception " * first(sprint(showerror, error), 80))
    end
end
