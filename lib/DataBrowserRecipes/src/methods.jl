"""
Registrations as methods.

Each registration defines ordinary methods of `read`, `process` and `label` for the type of its
project, `Project{Name}`, so a workspace runs a registered project as it runs any other project.
A method is defined in the module of the code that registered it, at the line of the registration,
and holds the callbacks of the registration as values. So the code revision of a method covers its
callbacks and the code they call, and registering a changed callback makes the results of the
method stale.
"""

# Define the method `DataBrowserAPI.f(arguments...)` with `body`, in `mod` at `line`.
define(mod::Module, line::LineNumberNode, f::Symbol, arguments::Vector, body) = Core.eval(mod,
    Expr(:function, Expr(:call, Expr(:., DataBrowserAPI, QuoteNode(f)), arguments...),
        Expr(:block, line, body)))

# Delete the method of `f` for exactly the argument types `types`, when there is one.
forget(f, types::Type...) = foreach(Base.delete_method,
    [m for m in methods(f, Tuple{types...}) if m.sig == Tuple{typeof(f),types...}])

"""
Define the methods of one item registration, and delete those it no longer has: the `process` of
the items that `read` gives, when it has `process` or `analyze`, the `label` of its items, and
`eager`.
"""
function define!(project::Project{N}, r::ItemRecipe) where {N}
    P, R, D = Project{N}, RegisteredDataItem{r.kind}, RegisteredDataItem{r.kind,:read}
    r.process === r.analyze === nothing ? forget(process, P, D) : define(r.mod, r.registered,
        :process, [:(::$P), :(item::$D)], :($_processed_item(item, $(r.process), $(r.analyze))))
    r.label === nothing ? forget(label, P, R) : define(r.mod, r.registered, :label,
        [:(::$P), :(item::$R)], :(String($_call($(r.label), $(CallbackError(:label, r.kind)), item.data, item.metadata))))
    r.eager ? define(r.mod, r.registered, :eager, [:(::$P), :(::$R)], true) : forget(eager, P, R)
    return nothing
end

"""
Define the methods of the whole project: the `read` of a source item, which asks the `detect`
callback of each item registration, in the order of registration, and whose read also gives the
collections of its items; and the group `process` of a collection, which runs the callbacks of its
level. Without collection callbacks, the project has no group `process` of a collection.

When no registration has a `collection` callback, a source item with members, such as a folder, is
a [`SourceItemGroup`](@ref). Otherwise the collections are the only groups below the group of the
source: a source item with members gives nothing, and the read of the whole source gives a
[`SourceGroup`](@ref) of the source items without members that no `collection` callback puts in
a collection.
"""
function define!(project::Project{N}, mod::Module, line::LineNumberNode) where {N}
    P, C, V = Project{N}, NamedCollection{<:Any,:made}, AbstractVector{RegisteredDataItem{<:Any,:made}}
    waiting = Tuple(unique(c.level for c in project.collections if c.process !== nothing || c.analyze !== nothing))
    ## The items that `read` gives are made, unless their `process` or `analyze` callbacks remain.
    asks = [Expr(:block, r.registered, :($_call($(r.detect), $(CallbackError(:detect, r.kind)), item)::Bool && return $_read(
        $(Val(r.kind)), $(Val(r.process === r.analyze === nothing ? :made : :read)),
        $(r.read), $(r.expand), $(r.id), $(r.collection), $waiting, item))) for r in project.recipes]
    collected = any(r -> r.collection !== nothing, project.recipes)
    group = :(isempty($members(source, item)) || return $(collected ? :($AbstractDataItem[]) :
        :($SourceItemGroup(item, map($id, $members(source, item))))))
    define(mod, line, :read, [:(::$P), :(source::$AbstractDataSource), :(item::$AbstractDataSourceItem)],
        Expr(:block, group, asks..., :(return $AbstractDataItem[])))
    ## Each source item is read by the first registration whose `detect` accepts it. A source item
    ## with members, such as a folder, gives no item and goes to no `detect`, as in its own `read`.
    detects = Tuple((r.detect, r.collection !== nothing) for r in project.recipes)
    S = AbstractVector{<:AbstractDataSourceItem}
    collected ? define(mod, line, :read, [:(::$P), :(source::$AbstractDataSource), :(source_items::$S)],
        :($SourceGroup($id(source), $label(source), String[$id(x) for x in source_items
            if isempty($members(source, x)) && !$_collected(x, $detects)]))) :
        forget(read, P, AbstractDataSource, S)
    levels = [:(($(QuoteNode(c.level)), $(QuoteNode(c.members)), $(c.process), $(c.analyze)))
        for c in project.collections]
    isempty(waiting) ? forget(process, P, C, V) : define(mod, line, :process,
        [:(::$P), :(collection::$C), :(items::$V)], :($_processed(collection, items, ($(levels...),))))
    for c in project.collections
        L = NamedCollection{c.level}
        any(r -> r.level === c.level && r.eager, project.collections) ?
            define(mod, line, :eager, [:(::$P), :(::$L)], true) : forget(eager, P, L)
    end
    return nothing
end
