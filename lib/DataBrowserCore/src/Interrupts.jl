# # Ctrl+C
#
# When the user presses Ctrl+C, Julia throws an `InterruptException` on its first thread, into the task that runs
# there. While that thread has nothing to do, this is the task that waited last on it, whichever that is. The first
# thread is the interactive one, where the code of the user waits next to the bookkeeper, the tasks
# that answer the clients, and the tasks of other packages. For example, the user runs `sleep(1000)` in the REPL, and a
# client then reads a view:
#
# ```text
#   first thread   ▐ sleep(1000) ▌ waits   ▐ answer the client ▌ waits last   Ctrl+C ──▶ the answer stops,
#                                                                                        and `sleep` goes on
# ```
#
# So the tasks of DataBrowser on that thread run inside `Base.disable_sigint`. Julia then holds the exception
# until a task without it runs on the thread. Such a task runs at once and stops the code of the user:
#
# ```text
#   first thread   ▐ sleep(1000) ▌ waits   ▐ answer the client ▌ waits last   Ctrl+C ──▶ ▐ take_interrupts ▌
#                                                                                        stops `sleep`
# ```
#
# TODO: a task of another package that waited last still gets the exception, such as the task of HTTP that
# reads the connection of a client. After each message, though, a protected task answers it, and waits last.

# Stop the code that the REPL evaluates, or the script if Julia runs no REPL. At the prompt there is nothing to
# stop. This runs on the first thread, as that code does, so the code waits meanwhile.
# TODO: `Base.repl_backend_task` and `Base.roottask` are internal to Julia, which uses them for the same purpose.
trace(text::String) = (path = get(ENV, "TRACE", ""); isempty(path) && return; file = @ccall fopen(path::Cstring, "a"::Cstring)::Ptr{Cvoid}; file == C_NULL && return; line = string(time_ns()) * " " * text * "\n"; @ccall fputs(line::Cstring, file::Ptr{Cvoid})::Cint; @ccall fclose(file::Ptr{Cvoid})::Cint; return)
function stop_user_code()
    has_repl = isdefined(Base, :active_repl_backend) && Base.active_repl_backend !== nothing
    task = has_repl ? Base.repl_backend_task() : Base.roottask
    (task === nothing || istaskdone(task) || Threads.threadid(task) != 1) && return
    schedule(task, InterruptException(); error=true)
    return
end

# What stops the code of the user. DataBrowser puts a function of its own here when it shares the REPL
# of the terminal, since an exception in the middle of a message to the terminal would leave half of it.
const STOP_USER_CODE = Ref{Any}(stop_user_code)

# What wakes `take_interrupts`, once that task runs, and the lock that guards it.
const INTERRUPTED = Ref{Union{Nothing,Base.AsyncCondition}}(nothing)
const INTERRUPTED_LOCK = ReentrantLock()

"""
    pass_interrupts()

Let Ctrl+C stop the code of the user, also when a task inside `Base.disable_sigint` waited last on the first
thread. Every task that DataBrowser runs on that thread needs `Base.disable_sigint`, or Ctrl+C can stop
that task instead. The first call starts [`take_interrupts`](@ref) for the whole Julia process, and later calls do nothing.
"""
function pass_interrupts()::Nothing
    ## Precompilation opens a workspace too, and would wait for the task to end.
    @ccall(jl_generating_output()::Cint) == 1 && return nothing
    @lock INTERRUPTED_LOCK begin
        INTERRUPTED[] === nothing || return nothing
        interrupted = INTERRUPTED[] = Base.AsyncCondition()
        task = Task(() -> Base.disable_sigint(() -> take_interrupts(interrupted)))
        ## TODO: `jl_set_task_tid` is internal to Julia, which offers no other way to choose the first thread.
        task.sticky = true
        @ccall jl_set_task_tid(task::Any, 0::Cint)::Cint
        schedule(errormonitor(task))
        look_for_interrupts()
    end
    return nothing
end

"""
    take_interrupts(interrupted)

Wait for `interrupted`, take the exception that Julia holds, and stop the code of the user, again and again.
"""
function take_interrupts(interrupted::Base.AsyncCondition)
    while true
        try
            ## Julia throws the exception here, and nowhere else in this task.
            Base.reenable_sigint(() -> wait(interrupted))
        catch error
            error isa InterruptException || rethrow()
            trace("take_interrupts")
            try
                Base.invokelatest(STOP_USER_CODE[])
            catch failure
                @error "Ctrl+C could not stop the code" exception=(failure, catch_backtrace())
            end
        end
    end
end

# Ctrl+C wakes the event loop of Julia, which calls `look` before it waits again.
# TODO: `jl_signal_pending`, which is not 0 while Julia holds the exception, is internal to Julia.
function look(::Ptr{Cvoid})::Cvoid
    unsafe_load(cglobal(:jl_signal_pending, Cint)) == 0 && return
    @ccall uv_async_send((INTERRUPTED[]::Base.AsyncCondition).handle::Ptr{Cvoid})::Cint
    return
end

# Let the event loop of Julia call `look`.
function look_for_interrupts()
    prepare = Cint(9)  # UV_PREPARE, the kind of handle whose function the loop calls before it waits
    Base.iolock_begin()
    handle = Libc.calloc(1, @ccall uv_handle_size(prepare::Cint)::Csize_t)
    @ccall uv_prepare_init(Base.eventloop()::Ptr{Cvoid}, handle::Ptr{Cvoid})::Cint
    @ccall uv_prepare_start(handle::Ptr{Cvoid}, @cfunction(look, Cvoid, (Ptr{Cvoid},))::Ptr{Cvoid})::Cint
    @ccall uv_unref(handle::Ptr{Cvoid})::Cvoid
    Base.iolock_end()
    return
end
