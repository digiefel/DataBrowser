"""
Describe the errors of `stack`, as `current_exceptions()` gives them, in a short text. An error
thrown while another one was handled, as in `try … catch; throw(…) end`, says where the first
error occurred: the text gives its message, then the message of the first error, as in
``In the `expand` callback of `pund`: ArgumentError: …``. The stack trace of the first error follows,
with short frame names, up to the code of DataBrowser that called the project's code.
"""
function error_summary(stack::Base.ExceptionStack)::String
    first_error = first(stack)
    frames = Base.StackTraces.StackFrame[]
    for frame in stacktrace(first_error.backtrace)
        frame.from_c && continue
        occursin(r"/DataBrowser[^/]+/(src|ext)/", string(frame.file)) && break
        push!(frames, Base.StackTraces.StackFrame(frame.func, frame.file, frame.line))
    end
    return sprint() do io
        for n in length(stack):-1:2
            showerror(io, stack[n].exception)
            print(io, ": ")
        end
        showerror(IOContext(io, :limit => true), first_error.exception)
        Base.show_backtrace(io, frames)
    end
end

"""Log the error `stack` at the level of errors after `context`, which says where it occurred."""
function report_error(context::AbstractString, stack::Base.ExceptionStack)::Nothing
    @error context * "\n" * error_summary(stack)
    @debug context exception=stack
    return nothing
end

"""Describe the source by its type and its label `label`, as in `DirectorySource("data")`."""
source_description(source::AbstractDataSource, label::AbstractString) =
    "$(nameof(typeof(source)))($(repr(label)))"
