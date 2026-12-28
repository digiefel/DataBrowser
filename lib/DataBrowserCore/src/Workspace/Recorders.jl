# # The values inside a function
#
# A code view shows the value of a variable from the run that made the plot or the item on the screen (see [`Variables.jl`](Variables.md)). For this, the
# workspace compiles the function once more, with a *recorder* in it: after each statement that gives a variable a value, one more statement keeps this value.
# It works as a breakpoint that lets the program continue at once:
#
# ```text
#     the function in the file              the function that runs
#
#     function process(sweep)               function process(sweep)
#                                               call = begin_call(recorder)
#         total = sum(sweep.y)                  total = sum(sweep.y)
#                                               keep_value!(call, 1, total)
#         return total / 2                      return total / 2
#     end                                   end
# ```
#
# The new statements go into the lowered code, the list of simple statements that Julia makes from a function before it compiles it. So the file stays as it is, nothing
# around the function runs again, such as the registration of a plot, and an error still tells the line of the file. The method stays the same object, and so does the
# code revision of the function (see [`CodeRevisions.jl`](../CodeRevisions.md)): the workspace keeps all results that it has.
#
# The values are kept only inside [`recording`](@ref). Any other call of the function runs as before, except that it looks once whether to keep them, and
# then checks this at each assignment. A loop over a million numbers takes a few milliseconds longer.

"""
    Recorder(method)

Internal. What the compiled function keeps of the function of `method`: `names` has, for each statement that gives a variable a value, the names of that value, such
as `["total", "total:2"]` for the second place where `total` gets one (see [`variable_places`](@ref)).
"""
struct Recorder
    ## A statement of a script has none.
    method::Union{Nothing,Method}
    names::Vector{Vector{String}}
    ## Every name of a value, also of those that the lowered code gives nowhere.
    every::Vector{String}
    ## The code of the method before it had the recorder, and the lines of its statements.
    source::Any
    debuginfo::Core.DebugInfo
end

# One call of a function with a recorder: the value from each of its statements, and when it came. A loop writes the same place again at each pass.
struct RecordedCall
    values::Vector{Any}
    order::Vector{Int}
end
struct NoValue end

"""
    Recording()

Internal. The values that functions with a recorder get during one run, by their recorder: for each function, those of the last call that began.
"""
mutable struct Recording
    const lock::Threads.SpinLock
    ## The recorders at the start of the run. A function that got its recorder later has no values here, although it may have run.
    const recorders::Set{Recorder}
    const calls::IdDict{Recorder,RecordedCall}
    ## The values as `values_in` gave them, so that each reader gets the same ones.
    const given::IdDict{Recorder,Dict{String,Any}}
    ## The error that ended the run.
    failure::Union{Nothing,String}
    ## What the run came from, for a run that a code view made for itself.
    stamp::Any
end
Recording(failure=nothing) = Recording(Threads.SpinLock(), recorders_in_use(), IdDict(), IdDict(), failure, nothing)

# The recording of the run that calls the function, which the tasks that the run starts share.
const RECORDING = ScopedValue{Union{Nothing,Recording}}(nothing)

# The compiled function calls these two.
@noinline function begin_call(recorder::Recorder)::Union{Nothing,RecordedCall}
    recording = RECORDING[]
    recording === nothing && return nothing
    call = RecordedCall(fill!(Vector{Any}(undef, length(recorder.names)), NoValue()), zeros(Int, length(recorder.names) + 1))
    @lock recording.lock recording.calls[recorder] = call
    return call
end
@inline keep_value!(::Nothing, ::Int, @nospecialize(value)) = nothing
@noinline function keep_value!(call::RecordedCall, n::Int, @nospecialize(value))
    ## Julia keeps a variable that a function inside this one changes in a box, whose value comes with a statement of its own.
    value isa Core.Box && return nothing
    call.values[n] = value
    call.order[n] = call.order[end] += 1
    return nothing
end

"""
    recording(done, f)

Internal. Give `f()`, and keep the values of the variables of each function with a recorder that it calls. At the end, also after an error, `done(recording)` gets them.

A value is not copied. If the code changes it later, as `push!(values, x)` does, it shows as it is at the end.
"""
function recording(done, f)
    kept = Recording()
    try
        return with(f, RECORDING => kept)
    catch error
        kept.failure = sprint(showerror, error)
        rethrow()
    finally
        done(kept)
    end
end

# Whether `recording` can have values for `recorder`, and whether the run called its function.
covers(recording::Recording, recorder::Recorder)::Bool = recorder in recording.recorders
called(recording::Recording, recorder::Recorder)::Bool = @lock recording.lock haskey(recording.calls, recorder)

"""
    values_in(recording, recorder) -> Dict{String,Any}

Internal. The values that the variables of a function got in a run:

```text
    total = 0             "total:1" => 0
    for x in [2, 3]       "x" => 3                a loop leaves the value of its last pass
        total += x        "total:2" => 5          and "total" => 5, the last value of all
    end
```

If the run threw an error, the variables have the values from just before it, and those without a value hold the error, so that the user can see what led to it.
"""
function values_in(recording::Recording, recorder::Recorder)::Dict{String,Any}
    @lock recording.lock begin
        known = get(recording.given, recorder, nothing)
        known === nothing || return known
    end
    call = @lock recording.lock get(recording.calls, recorder, nothing)
    reason = recording.failure !== nothing ? "No value: the function failed before. $(recording.failure)" :
        call === nothing ? "No value: this function did not run for these items" : "No value: this run of the function did not get to it"
    values = Dict{String,Any}(name => Failure(reason) for name in recorder.every)
    if call !== nothing
        fill_values!(values, recorder, call)
    end
    return @lock recording.lock get!(recording.given, recorder, values)
end

# Put the values of `call` into `values`, by their names, in the order in which the code gave them.
function fill_values!(values::Dict{String,Any}, recorder::Recorder, call::RecordedCall)::Nothing
    for n in sort!(filter(n -> call.order[n] > 0, eachindex(call.values)); by=n -> call.order[n]), name in recorder.names[n]
        values[name] = call.values[n]
    end
    return nothing
end

# ## Putting a recorder into a function

# For all workspaces of this Julia: the recorders `in_use`, by the signature of their function, and the signatures of the functions whose values each workspace wants, by a number for the
# workspace. Two workspaces can show the same function. An edit of the file replaces the method of a function, and the signature stays.
const RECORDERS = Base.Lockable((; in_use=Dict{Any,Recorder}(), wanted=Dict{UInt,Set{Any}}()))
recorders_in_use()::Set{Recorder} = @lock RECORDERS Set{Recorder}(values(RECORDERS[].in_use))

"""
    recorder!(method) -> Union{Nothing,Recorder}

Internal. The recorder of the function of `method`, compiled into it now if it has none. The answer is `nothing` when Julia has no code of the function to change, as for
a generated function.
"""
function recorder!(method::Method)::Union{Nothing,Recorder}
    whole = whole_method(method)
    code = code_method(whole)
    @lock RECORDERS begin
        known = get(RECORDERS[].in_use, code.sig, nothing)
        known !== nothing && known.method === code && return known
        made = make_recorder(code, whole)
        made === nothing || (RECORDERS[].in_use[code.sig] = made)
        return made
    end
end

# One function in a file can be several methods in Julia: `f(x, y=1; z=2)` makes one for `f(x)`, one for `f(x, y)`, and one with the code, which also takes `z`.
# This is the method with all arguments of `method` that have a place.
function whole_method(method::Method)::Method
    whole = method
    callable = Base.unwrap_unionall(method.sig).parameters[1]
    if callable isa DataType && isdefined(callable, :instance)
        for other in methods(callable.instance)
            other.file === method.file && other.line == method.line && other.nargs > whole.nargs && (whole = other)
        end
    end
    return whole
end
# And this is the one with the code.
function code_method(whole::Method)::Method
    body = try
        Base.bodyfunction(whole)
    catch
        nothing
    end
    body isa Function && startswith(string(nameof(body)), "#$(whole.name)#") || return whole
    return first(methods(body))
end

"""
    want_recorders!(workspace_number, signatures)

Internal. Say that a workspace wants the values of the functions with these `signatures` and of no others, and take the recorders out of the functions that no workspace wants.
"""
function want_recorders!(workspace_number::UInt, signatures::Set{Any})::Nothing
    @lock RECORDERS begin
        (; in_use, wanted) = RECORDERS[]
        isempty(signatures) ? delete!(wanted, workspace_number) : (wanted[workspace_number] = signatures)
        for (signature, recorder) in collect(in_use)
            any(other -> signature in other, values(wanted)) && continue
            delete!(in_use, signature)
            set_code!(recorder.method, recorder.source, recorder.debuginfo)
        end
    end
    return nothing
end

# Give `method` other lowered code, which Julia compiles at the next call. Calls that run already go on with the code that they have.
#
# Defining the method again would do the same, but Julia then prints a warning for each function without a name, such as `draw` of a plot. So this does what Julia itself does
# when a `const` gets another value: the compiled code of the method, and of the functions that have it inlined, is for the present world age and older ones, and then a new age begins.
# TODO: `jl_compress_ir` and `jl_invalidate_code_instance` are internal functions of Julia, so check them with each new version of Julia.
function set_code!(method::Method, source, debuginfo::Core.DebugInfo)::Nothing
    method.source, method.debuginfo = source, debuginfo
    world = Base.get_world_counter()
    for instance in Base.specializations(method)
        compiled = isdefined(instance, :cache) ? instance.cache : nothing
        while compiled !== nothing
            compiled.max_world > world && ccall(:jl_invalidate_code_instance, Cvoid, (Any, UInt), compiled, world)
            compiled = isdefined(compiled, :next) ? compiled.next : nothing
        end
    end
    ## A new method starts a new world age.
    @eval next_age() = nothing
    return nothing
end

function make_recorder(method::Method, whole::Method)::Union{Nothing,Recorder}
    isdefined(method, :generator) && return nothing
    code = try
        copy(Base.uncompressed_ast(method))
    catch
        return nothing
    end
    source = method_source(method)
    places = variable_places(source.text, source.line, "", whole)
    names, inserted = Vector{String}[], Vector{Any}[[] for _ in 0:length(code.code)]
    add!(at, place, value) = (push!(names, unique([place.name, value_name(place)])); push!(inserted[at+1], (length(names), value)))
    ## The arguments have their values at the start.
    for slot in 2:Int(code.nargs), place in places
        place.argument && place.name == String(code.slotnames[slot]) && add!(0, place, Core.SlotNumber(slot))
    end
    for (at, statement) in enumerate(code.code)
        slot, value = assignment(statement, code.code)
        slot === nothing && continue
        place = place_at(places, String(code.slotnames[slot]), statement_line(code, Int(method.line), at) - Int(method.line))
        place === nothing || add!(at, place, value)
    end
    recorder = Recorder(method, names, value_names(places), method.source, method.debuginfo)
    ## The content that the code revisions use is that of the code in the file.
    content(method)
    code = with_calls(code, recorder, inserted)
    set_code!(method, ccall(:jl_compress_ir, Any, (Any, Any), method, code), code.debuginfo)
    return recorder
end

# The slot to which the lowered `statement` gives a value, and that value, or `nothing` for another statement. A slot is where the function keeps a variable.
assignment(_, _) = (nothing, nothing)
function assignment(statement::Expr, code)
    statement.head === :(=) && statement.args[1] isa Core.SlotNumber && return statement.args[1].id, statement.args[1]
    ## A variable in a box gets its value through `setfield!(box, :contents, value)`.
    sets = statement.head === :call && length(statement.args) == 4 && statement.args[1] in (GlobalRef(Core, :setfield!), QuoteNode(setfield!), setfield!) &&
        statement.args[3] == QuoteNode(:contents)
    return sets ? (slot_number(statement.args[2], code), statement.args[4]) : (nothing, nothing)
end
slot_number(_, _) = nothing
slot_number(slot::Core.SlotNumber, _) = slot.id
## The result of an earlier statement, which can be a slot itself.
slot_number(result::Core.SSAValue, code) = code[result.id] isa Core.SlotNumber ? code[result.id].id : nothing

# The line of the file from which Julia made the statement `at`, or else `line`.
function statement_line(code::Core.CodeInfo, line::Int, at::Int)::Int
    found = Base.IRShow.buildLineInfoNode(code.debuginfo, nothing, at)
    return isempty(found) ? line : Int(first(found).line)
end

# The place in the text where the variable `name` gets its value `line` lines below the start of the function. Among several places of one variable, it is the
# innermost one around the line, as in `x = if a; x = 1; else 2 end`.
function place_at(places::Vector{VariablePlace}, name::String, line::Int)::Union{Nothing,VariablePlace}
    named = filter(place -> !place.argument && place.name == name, places)
    length(named) == 1 && return only(named)
    around = filter(place -> line in place.lines, named)
    return isempty(around) ? nothing : last(sort!(around; by=place -> (first(place.lines), -last(place.lines))))
end

# `code` with the call of `begin_call` at its start, and after its statement `n` a call of `keep_value!` for each number and value in `inserted[n+1]`.
function with_calls(code::Core.CodeInfo, recorder::Recorder, inserted::Vector{Vector{Any}})::Core.CodeInfo
    ## The new number of each statement. A jump to a statement still leads to it.
    numbers = cumsum(1 + length(calls) for calls in inserted)
    began = Core.SSAValue(1)
    statements, flags, from = Any[], UInt32[], Int[]
    add!(statement, flag, n) = (push!(statements, statement); push!(flags, flag); push!(from, n))
    keep_all!(n) = foreach(((number, value),) -> add!(Expr(:call, keep_value!, began, number, n == 0 ? value : renumbered(value, numbers)), UInt32(0), max(n, 1)), inserted[n+1])
    add!(Expr(:call, begin_call, recorder), UInt32(0), 1)
    keep_all!(0)
    for (n, statement) in enumerate(code.code)
        add!(renumbered(statement, numbers), code.ssaflags[n], n)
        keep_all!(n)
    end
    lines = code.debuginfo
    place(n) = ccall(:jl_uncompress1_codeloc, NTuple{3,Int32}, (Any, Int), lines.codelocs, n)
    places = Int32[x for n in from for x in place(n)]
    code.debuginfo = Core.DebugInfo(lines.def, lines.linetable, lines.edges,
        ccall(:jl_compress_codelocs, Any, (Int32, Any, Int), first(place(0)), places, length(from))::String)
    code.code, code.ssaflags, code.ssavaluetypes = statements, flags, length(statements)
    return code
end

# A lowered statement whose references to other statements have their new numbers.
renumbered(x, _) = x
renumbered(x::Core.SSAValue, numbers) = Core.SSAValue(numbers[x.id] + 1)
renumbered(x::Core.GotoNode, numbers) = Core.GotoNode(numbers[x.label] + 1)
renumbered(x::Core.GotoIfNot, numbers) = Core.GotoIfNot(renumbered(x.cond, numbers), numbers[x.dest] + 1)
renumbered(x::Core.ReturnNode, numbers) = isdefined(x, :val) ? Core.ReturnNode(renumbered(x.val, numbers)) : x
renumbered(x::Expr, numbers) = Expr(x.head, (renumbered(arg, numbers) for arg in x.args)...)
function renumbered(x::Core.EnterNode, numbers)
    leads = x.catch_dest == 0 ? 0 : numbers[x.catch_dest] + 1
    return isdefined(x, :scope) ? Core.EnterNode(leads, renumbered(x.scope, numbers)) : Core.EnterNode(leads)
end
