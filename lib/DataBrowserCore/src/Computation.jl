# The value with id `id` among the values that a computation gives: its result, or an element of the vector
# it gives.
function pick(result, id::AbstractString)
    for value in (result isa AbstractVector ? result : (result,))
        value isa AbstractDataItem && DataBrowserAPI.id(value) == id && return value
    end
    error("The result has no value with the id \"$id\"")
end

"""
    MemberValues{T}(group)

The values of the members of `group` that a group `process` receives: a vector of the latest
value of type `T` of each member, in the order of the members, which reads each value when the code
reads it (`Members`). The workspace keeps which computations give these values, so the computation stays the
same when they change.
"""
struct MemberValues{T}
    group::String
end
Base.eltype(::Type{MemberValues{T}}) where {T} = T

"""
    inputs(computation) -> Vector{Computation}

The computations directly used as inputs, in argument order. Computations inside an argument
tuple or vector are included; their own inputs are reached by calling `inputs` again.
"""
inputs(value::Computation)::Vector{Computation} = computation_inputs(value.args)
computation_inputs(value::Computation) = Computation[value]
computation_inputs(values::Tuple) = reduce(vcat, map(computation_inputs, values); init=Computation[])
function computation_inputs(values::AbstractVector{T}) where {T}
    isconcretetype(T) && !(T <: Union{Computation,Tuple,AbstractVector}) && return Computation[]
    return reduce(vcat, map(computation_inputs, values); init=Computation[])
end
computation_inputs(_) = Computation[]

# A dynamic call: the compiled code of the engine then does not include the project's code, and a
# package loaded later that invalidates the project's code does not invalidate the engine.
"""
    evaluate(computation)

Evaluate a computation and its inputs, and return the result of its function. Each call runs, also
when one computation is the input of several others. `evaluate(workspace, computation)` reuses the
results that the workspace keeps.
"""
evaluate(value::Computation) = Base.invokelatest(value.f, map_arguments(evaluated, value.args)...; value.settings...)
evaluated(value::Computation) = evaluate(value)
evaluated(value) = value

# The argument `x` of a computation, with each value in it replaced by what `f` gives for it. A tuple or a
# vector holds several values, also inside another one. A vector whose values stay the same is given back as it is.
map_arguments(f, x) = f(x)
map_arguments(f, x::Tuple) = map(v -> map_arguments(f, v), x)
function map_arguments(f, x::AbstractVector)
    holds_values(x) || return x
    mapped = map(v -> map_arguments(f, v), x)
    return all(splat(===), zip(mapped, x)) ? x : mapped
end

# Whether the tuple or vector `x` can hold an item, a source item, a computation or a key. A vector of numbers
# cannot, whatever its length, so nothing goes through its elements.
holds_values(::Tuple) = true
holds_values(::AbstractVector{T}) where {T} =
    typeintersect(T, Union{AbstractDataItem,AbstractDataSourceItem,ComputationKey,ItemKey,Latest,Tuple,AbstractVector}) !== Union{}
