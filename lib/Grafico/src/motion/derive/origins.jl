# Ordinary tables and array views retain observation origins while a derivation
# is prepared. Numerical analyses and native rendering continue to use Grafico.
module _ObservationLineage
import ..Grafico
import ..Grafico.Tables as Tables
using ..Grafico: Layer, Layers

struct Origin
    root::Int
    index::Int
end

mutable struct Context
    roots::IdDict{Any,Int}
    dataset_ids::IdDict{Any,Int}
    datasets::Vector{Any}
    analyses::Vector{Any}
end
Context() = Context(IdDict{Any,Int}(), IdDict{Any,Int}(), Any[], Any[])

struct OriginArray{T,A<:AbstractVector{T},O,R} <: AbstractVector{T}
    values::A
    origins::O
    rows::R
    dataset::Int
end
OriginArray(values, origins; rows = collect(eachindex(values)), dataset = 0) =
    OriginArray(values, origins, rows, dataset)
Base.size(a::OriginArray) = size(a.values)
Base.axes(a::OriginArray) = axes(a.values)
Base.IndexStyle(::Type{<:OriginArray}) = IndexLinear()
Base.getindex(a::OriginArray, i::Int) = a.values[i]
Base.getindex(a::OriginArray, indices::AbstractVector) =
    OriginArray(a.values[indices], a.origins[indices]; rows = a.rows[indices], a.dataset)
Base.getindex(a::OriginArray, ::Colon) =
    OriginArray(copy(a.values), copy(a.origins); rows = copy(a.rows), a.dataset)
Base.view(a::OriginArray, indices...) =
    OriginArray(view(a.values, indices...), view(a.origins, indices...);
                rows = view(a.rows, indices...), a.dataset)
Base.vcat(a::OriginArray, b::OriginArray) = begin
    a.dataset == b.dataset || throw(ArgumentError("A derivation needs distinct input datasets to remain distinct."))
    OriginArray(vcat(a.values, b.values), vcat(a.origins, b.origins);
                rows = vcat(a.rows, b.rows), a.dataset)
end

plain(a) = a
plain(a::OriginArray) = a.values
row_origins(a, i) = ()
row_origins(a::OriginArray, i) = a.origins[i]

function origin_array(context, array::AbstractVector)
    if array isa SubArray
        parent = origin_array(context, Base.parent(array))
        return OriginArray(array, parent.origins[only(parentindices(array))])
    end
    root = get!(context.roots, array) do
        length(context.roots) + 1
    end
    OriginArray(array, [(Origin(root, i),) for i in eachindex(array)])
end

function Base.map(f, first::OriginArray, others::AbstractVector...)
    arrays = (first, others...)
    values = map(f, plain.(arrays)...)
    origins = [Tuple(unique(collect(Iterators.flatten(row_origins(a, i) for a in arrays))))
               for i in eachindex(values)]
    OriginArray(values, origins; rows = first.rows, first.dataset)
end
Base.Broadcast.broadcasted(f, a::OriginArray) =
    OriginArray(f.(a.values), a.origins; a.rows, a.dataset)
Grafico._narrow_nonmissing(a::OriginArray) =
    OriginArray(Grafico._narrow_nonmissing(a.values), a.origins; a.rows, a.dataset)
Grafico._entry_argument(a::OriginArray) = a.values

Grafico._concat_data_from(first::OriginArray, arrays) = foldl(vcat, arrays)

struct OriginColumns{T} <: Tables.AbstractColumns
    columns::T
    context::Context
    dataset::Int
end
function OriginColumns(columns, context)
    dataset = get!(context.dataset_ids, columns) do
        push!(context.datasets, columns)
        length(context.datasets)
    end
    OriginColumns(columns, context, dataset)
end
Tables.columnnames(table::OriginColumns) = Tables.columnnames(getfield(table, :columns))
Tables.schema(table::OriginColumns) = Tables.schema(getfield(table, :columns))
function Tables.getcolumn(table::OriginColumns, name::Symbol)
    values = Tables.getcolumn(getfield(table, :columns), name)
    Grafico.scientific_eltype(values) === Grafico.categorical && return values
    traced = origin_array(getfield(table, :context), values)
    OriginArray(traced.values, traced.origins; dataset = getfield(table, :dataset))
end
Tables.getcolumn(table::OriginColumns, index::Int) = Tables.getcolumn(table, Tables.columnnames(table)[index])

function track(layer::Layer, context)
    columns = layer.data isa Grafico.Columns ?
        Grafico.Columns(OriginColumns(layer.data.columns, context), layer.data.code, layer.data.form) : layer.data
    Layer(; data = columns, layer.transformation, layer.positional, layer.named)
end
track(layers::Layers, context) = Layers([track(layer, context) for layer in layers.layers])
track(plot::Grafico.Graphic, context) = Grafico.map_layers(layers -> track(layers, context), plot)

end
