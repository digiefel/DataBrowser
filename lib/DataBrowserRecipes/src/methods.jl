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

# Delete the method of `f` for exactly the argument types `types`, when there is one; `AbstractVector`
# in `types` stands for any type of vector. Deleting a method brings back the one that it replaced,
# so this goes on until none is left.
function forget(f, types::Type...)::Nothing
    same(found, T) = found == T || T === AbstractVector && found <: AbstractVector
    while true
        found = [m for m in @invokelatest(methods(f, Tuple{types...})) if m.sig isa DataType &&
            length(m.sig.parameters) == length(types) + 1 && all(splat(same), zip(m.sig.parameters[2:end], types))]
        isempty(found) && return nothing
        foreach(Base.delete_method, found)
    end
end

"""
Define the methods of one item registration, and delete those it no longer has: the `process` of
the items that `read` gives, when it has `process` or `analyze`; the member `process` of a
collection, which takes the item after these callbacks; the `label` of its items; and `eager`.
"""
function define!(project::Project{N}, r::ItemRecipe) where {N}
    P, R, D = Project{N}, RegisteredDataItem{r.kind}, RegisteredDataItem{r.kind,:read,0}
    E, C = RegisteredDataItem{r.kind,:processed,1}, NamedCollection{<:Any,:processed}
    r.process === r.analyze === nothing ? forget(process, P, D) : define(r.mod, r.registered,
        :process, [:(::$P), :(item::$D)], :($_processed_item(item, $(r.process), $(r.analyze))))
    ready, other = r.process === r.analyze === nothing ? (D, E) : (E, D)
    forget(process, P, other, C)
    define(r.mod, r.registered, :process, [:(::$P), :(item::$ready), :(collection::$C)], :($_merged(item, collection)))
    r.label === nothing ? forget(label, P, R) : define(r.mod, r.registered, :label,
        [:(::$P), :(item::$R)], :(String($_call($(r.label), $(CallbackError(:label, r.kind)), item.data, item.metadata))))
    r.eager ? define(r.mod, r.registered, :eager, [:(::$P), :(::$R)], true) : forget(eager, P, R)
    return nothing
end

"""
Define the methods of the whole project: the `read` of a source item, which asks the `detect`
callback of each item registration, in the order of registration, and whose read also gives the
collections of its items; and for each level of collections, the group `process`, which runs the
callbacks of the level, the member `process` of the collection above, and `eager`. A level without
callbacks has no group `process`. A source item with members, such as a folder, is a
[`SourceItemGroup`](@ref) of them.
"""
function define!(project::Project{N}, mod::Module, line::LineNumberNode) where {N}
    P, C = Project{N}, NamedCollection{<:Any,:processed}
    ## The group `process` takes each item after the `process` and `analyze` callbacks of its registration.
    V = AbstractVector{Union{(r.process === r.analyze === nothing ? RegisteredDataItem{r.kind,:read,0} :
        RegisteredDataItem{r.kind,:processed,1} for r in project.recipes)...}}
    asks = [Expr(:block, r.registered, :($_call($(r.detect), $(CallbackError(:detect, r.kind)), item)::Bool && return $_read(
        $(Val(r.kind)), $(r.read), $(r.expand), $(r.id), $(r.collection), source, item))) for r in project.recipes]
    group = :(isempty($members(source, item)) || return $SourceItemGroup(item, map($id, $members(source, item))))
    define(mod, line, :read, [:(::$P), :(source::$AbstractDataSource), :(item::$AbstractDataSourceItem)],
        Expr(:block, group, asks..., :(return $AbstractDataItem[])))
    levels = [:(($(QuoteNode(c.level)), $(QuoteNode(c.members)), $(c.process), $(c.analyze)))
        for c in project.collections]
    for level in unique(c.level for c in project.collections)
        L, R, E = NamedCollection{level}, NamedCollection{level,:read,0}, NamedCollection{level,:processed,1}
        callbacks = any(c -> c.level === level && (c.process !== nothing || c.analyze !== nothing), project.collections)
        ## The registrations decide what the group `process` takes, so the one they defined before goes.
        forget(process, P, R, AbstractVector)
        callbacks && define(mod, line, :process, [:(::$P), :(collection::$R), :(items::$V)],
            :($_processed(collection, items, ($(levels...),))))
        ## The member `process` of the collection above takes the collection after the callbacks of its level.
        ready, other = callbacks ? (E, R) : (R, E)
        forget(process, P, other, C)
        define(mod, line, :process, [:(::$P), :(member::$ready), :(collection::$C)], :($_merged(member, collection)))
        any(c -> c.level === level && c.eager, project.collections) ?
            define(mod, line, :eager, [:(::$P), :(::$L)], true) : forget(eager, P, L)
    end
    return nothing
end

"""
The group of the source lists the source items that no other source item holds, such as the files
and folders at the top of a folder, as a [`SourceItemGroup`](@ref) lists the source items in it.
"""
function read(::Project, source::AbstractDataSource, source_items::AbstractVector{<:AbstractDataSourceItem})
    held = Set(id(member) for x in source_items for member in members(source, x))
    return SourceGroup(id(source), label(source), String[id(x) for x in source_items if !(id(x) in held)])
end
