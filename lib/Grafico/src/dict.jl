using Makie: automatic

const KeyType = Union{Symbol, Int}

const Arguments = Vector{Any}
const NamedArguments = OrderedDict{Symbol, Any}
const MixedArguments = OrderedDict{KeyType, Any}

# Store `value` under `key` in `dict`. OrderedCollections compiles `setindex!` once for each type of value,
# such as each type of column; `store!` compiles it once for any value, as Base does for a `Dict{Symbol,Any}`.
function store!(dict::OrderedDict{K,Any}, key, @nospecialize(value)) where {K}
    invoke(setindex!, Tuple{OrderedDict{K,Any},Any,Any}, dict, value, key)
    return value
end
store!(dict::AbstractDict, key, value) = (dict[key] = value)

# make a copy with distinct keys
set(d::AbstractDict, ps::Pair...) = merge(d, OrderedDict(ps))

function filterkeys(f, d::AbstractDict)
    found = empty(d)
    for (k, v) in pairs(d)
        f(k) && store!(found, k, v)
    end
    return found
end

function separate_by_key_value(f, d::AbstractDict)
    d1, d2 = empty(d), empty(d)
    for (k, v) in pairs(d)
        target = ifelse(f(k, v), d1, d2)
        store!(target, k, v)
    end
    return d1, d2
end
