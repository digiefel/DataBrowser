"""
    Call

One call of the code that made items: a `read` or `process` of the project, such as
`process(::Sweep)`, or the function of another computation. Items that went through the same code share their calls.

- `title`: the function's name, with the type of the values that a `read` or `process` ran for;
- `code`: the method that Julia calls, or the place in a file that [`which`](@ref) gives; `nothing`
  when it is not known;
- `items`: the label of each item it ran for, by id: the source items for `read`, the items for
  `process`, the computations for a function;
- `failed`: the first line of the error of each item it failed for, by id;
- `result`: the type of the values a function gives, as Julia infers it before running it;
  `nothing` when Julia cannot tell, and for a `read` or `process`;
- `computations`: the actual computation for each item, by the same id as `items`;
- `inputs`: the calls whose results it read. A `process` reads the call that gave its value.
"""
mutable struct Call
    title::String
    code::Union{Method,LineNumberNode,Nothing}
    items::Dict{String,String}
    failed::Dict{String,String}
    result::Union{Type,Nothing}
    computations::Dict{String,Computation}
    inputs::Vector{Call}
end

"""
    calls(workspace, ids) -> Vector{Call}

How the values `ids` were made: for each way of making them, its last call, which reads the calls
before it through `inputs`. Values whose calls run the same code, on results made in the same way,
share them. Ids that the workspace has no value for are left out.
"""
calls(workspace::Workspace, ids::AbstractVector{<:AbstractString})::Vector{Call} =
    calls(workspace, Computation[computation(workspace, x) for x in ids if haskey(workspace, x)])

"""The calls that made the values of `selection`, and the results of its computations."""
calls(workspace::Workspace, selection::ItemTable) =
    calls(workspace, Computation[computation(selection, i) for i in eachindex(selection)])

"""How computations were made, without computing them or adding them to the workspace."""
function calls(workspace::Workspace, definitions::AbstractVector{<:Computation})::Vector{Call}
    ## The computations as the bookkeeper sees them between two passes.
    return onbookkeeper(workspace) do
        catalog = workspace.catalog
        ## The calls made so far, by their code and inputs; the same code on the same inputs is one call.
        known = Dict{Tuple{String,Any,Vector{UInt}},Call}()
        visited = IdDict{Computation,Vector{Call}}()
        function calls_of(value::Computation)::Vector{Call}
            haskey(visited, value) && return visited[value]
            ## A value picked from the result of a call that gives several: that call, for that value.
            given = value
            value.f === pick && (value = value.args[1])
            at = key(workspace, value, nothing)
            kind = at == NO_COMPUTATION ? EVALUATE : catalog.kind[at]
            ## The source item that a read reads, or the value that a `process` takes, or the
            ## computation.
            ran_for = kind == READ ? (catalog.ids[catalog.target[at]], label(workspace, catalog.ids[catalog.target[at]])) :
                kind != EVALUATE ? (value.args[2].args[2], label(workspace, value.args[2].args[2])) : (id(value), id(value))
            given === value || (ran_for = (given.args[2], label(workspace, given.args[2])))
            failure = at == NO_COMPUTATION ? nothing : last(get(catalog.errors, at, nothing => nothing))
            stored = at != NO_COMPUTATION && catalog.state[at] == COMPUTED ? catalog.result_type[at] : nothing
            ## A group also reads the values of its members that it took.
            members = kind == GROUP ? Computation[public(workspace, version) for (_, version) in member_values(workspace, at)] : Computation[]
            preceding = unique!(reduce(vcat, map(calls_of, [inputs(value); members]); init=Call[]))
            ## The call of `value`, with the calls it reads, kept with each call of the same code on the same inputs.
            function call!(title, code, result)::Call
                entry = get!(() -> Call(title, code, Dict(), Dict(), nothing, Dict(), preceding), known, (title, code, map(objectid, preceding)))
                entry.items[first(ran_for)] = last(ran_for)
                entry.computations[first(ran_for)] = given
                result === nothing || result === Any || (entry.result = entry.result === nothing ? result : typejoin(entry.result, result))
                return entry
            end
            entry = if at != NO_COMPUTATION && kind != EVALUATE && (value.f === read || value.f === process)
                ## A read is named after the type of its source item, and a `process` after the type of
                ## the value that it takes.
                types = fieldtypes(signature(workspace, at))[2:end]
                call!(value.f === read ? "read(::$(nameof(types[3])))" : "process(::$(label(types[2])))", which(value.f, Tuple{types...}), nothing)
            else
                call!(function_name(value.f), which(value), stored === nothing ? Base.infer_return_type(value.f, argument_types(value)) : stored)
            end
            failure === nothing || (entry.failed[first(ran_for)] = first(split(failure, '\n')))
            return (visited[given] = Call[entry])
        end
        found = unique!(reduce(vcat, map(calls_of, definitions); init=Call[]))
        preceding = Set{Call}()
        visit(call) = call in preceding || (push!(preceding, call); foreach(visit, call.inputs))
        foreach(call -> foreach(visit, call.inputs), found)
        filter(call -> !(call in preceding), found)
    end
end

"""
    edit(call::Call)

Open the code of `call` in the editor, at its line, as `edit(file, line)` does.
"""
function InteractiveUtils.edit(call::Call)::Nothing
    call.code isa Method && InteractiveUtils.edit(call.code)
    call.code isa LineNumberNode && InteractiveUtils.edit(string(call.code.file), call.code.line)
    return nothing
end

# A computed argument is passed as its result, whose type is known only once it is computed.
argument_types(value::Computation)::Type{<:Tuple} =
    Tuple{map(x -> x isa Union{Computation,ComputationKey,ItemKey} ? Any : typeof(x), value.args)...}

"""
    which(value::Computation) -> Union{Method,LineNumberNode,Nothing}

The code of a computation: the method of its function for its arguments, or `nothing` when that
is not known before it runs. A package whose computations are values of its own type, such as the
fits of a plot, can say where their code is.
"""
function Base.which(value::Computation)::Union{Method,LineNumberNode,Nothing}
    found = methods(value.f, argument_types(value))
    return length(found) == 1 ? only(found) : nothing
end
