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

# Delete the methods of `process` and `eager` for the project type `P` that take a collection of a
# level outside `levels`.
function forget_levels(P::Type, levels::Tuple)::Nothing
    function gone(m::Method)
        m.sig isa DataType && length(m.sig.parameters) >= 3 && m.sig.parameters[2] === P || return false
        taken = Base.unwrap_unionall(m.sig.parameters[3])
        return taken isa DataType && taken <: NamedCollection &&
            taken.parameters[1] isa Symbol && !(taken.parameters[1] in levels)
    end
    for f in (process, eager)
        while true
            found = filter(gone, collect(@invokelatest(methods(f, Tuple{P,Vararg{Any}}))))
            isempty(found) && break
            foreach(Base.delete_method, found)
        end
    end
    return nothing
end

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
Whether a registration has callbacks that `process` runs on the value that `read` gives: `process`
or `analyze`.
"""
has_callbacks(r::Union{ItemRecipe,CollectionRecipe})::Bool = r.process !== nothing || r.analyze !== nothing

"""
The stage of the values that the member `process` of a collection takes from a registration: the
values after its callbacks, or those that `read` gives when it has none.
"""
ready_stage(callbacks::Bool)::Type{<:Stage} = callbacks ? Processed{1} : Read

"""
Define the member `process` that gives the value `ready` the values of the collection above it, in
`mod` at `line`, and delete the one that takes `other`, the stage that the registration no longer
gives the collection.
"""
function define_member_process!(mod::Module, line::LineNumberNode, P::Type, ready::Type, other::Type)::Nothing
    C = NamedCollection{<:Any,<:Processed}
    forget(process, P, other, C)
    define(mod, line, :process, [:(::$P), :(member::$ready), :(collection::$C)], :($_merged(member, collection)))
    return nothing
end

"""
Define the methods of one item registration, and delete those it no longer has: the `process` of
the items that `read` gives, when it has `process` or `analyze`; the member `process` of a
collection, which takes the item after these callbacks; the `label` of its items; and `eager`.
"""
function define!(project::Project{N}, r::ItemRecipe) where {N}
    P, R, D = Project{N}, RegisteredDataItem{r.kind}, RegisteredDataItem{r.kind,Read}
    callbacks = has_callbacks(r)
    callbacks ? define(r.mod, r.registered, :process, [:(::$P), :(item::$D)],
        :($_processed_item(item, $(r.process), $(r.analyze)))) : forget(process, P, D)
    define_member_process!(r.mod, r.registered, P, RegisteredDataItem{r.kind,ready_stage(callbacks)},
        RegisteredDataItem{r.kind,ready_stage(!callbacks)})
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
callbacks has no group `process`, and a level without a registration only the member `process`, which
is eager.
The methods of a level that no registration names any more go, as after the script that registered
it changed. A source item with members, such as a folder, gives no item: the items of a project are
those that its registrations read, and the collections that hold them.
"""
function define!(project::Project{N}, mod::Module, line::LineNumberNode) where {N}
    P, C = Project{N}, NamedCollection{<:Any,<:Processed}
    registered = Tuple(unique(c.level for c in project.collections))
    forget_levels(P, registered)
    ## The group `process` takes each item after the `process` and `analyze` callbacks of its registration.
    V = AbstractVector{Union{(RegisteredDataItem{r.kind,ready_stage(has_callbacks(r))} for r in project.recipes)...}}
    asks = [Expr(:block, r.registered, :($_call($(r.detect), $(CallbackError(:detect, r.kind)), item)::Bool && return $_read(
        $(Val(r.kind)), $(r.read), $(r.expand), $(r.id), $(r.collection), $registered, source, item))) for r in project.recipes]
    group = :(isempty($members(source, item)) || return $AbstractDataItem[])
    define(mod, line, :read, [:(::$P), :(source::$AbstractDataSource), :(item::$AbstractDataSourceItem)],
        Expr(:block, group, asks..., :(return $AbstractDataItem[])))
    levels = [:(($(QuoteNode(c.level)), $(QuoteNode(c.members)), $(c.process), $(c.analyze)))
        for c in project.collections]
    ## A collection without a registration passes on the values of the collection above as soon as
    ## that one has them, since the items below may be eager: the merge is cheap.
    U = NamedCollection{<:Any,Unregistered}
    define(mod, line, :process, [:(::$P), :(member::$U), :(collection::$C)], :($_merged(member, collection)))
    define(mod, line, :eager, [:(::$P), :(::$U)], true)
    for level in registered
        L, R = NamedCollection{level}, NamedCollection{level,Read}
        callbacks = any(c -> c.level === level && has_callbacks(c), project.collections)
        ## The registrations decide what the group `process` takes, so the one they defined before goes.
        forget(process, P, R, AbstractVector)
        callbacks && define(mod, line, :process, [:(::$P), :(collection::$R), :(items::$V)],
            :($_processed(collection, items, ($(levels...),))))
        ## The member `process` of the collection above takes the collection after the callbacks of its level.
        define_member_process!(mod, line, P, NamedCollection{level,ready_stage(callbacks)},
            NamedCollection{level,ready_stage(!callbacks)})
        any(c -> c.level === level && c.eager, project.collections) ?
            define(mod, line, :eager, [:(::$P), :(::$L)], true) : forget(eager, P, L)
    end
    return nothing
end

# A workspace looks for changes of its project only when a method was defined. The plots and the
# commands of a project are lists and no methods, so `register_plot!` and `register_command!` call
# `announce` after each change of a list, to define a method of `lists_changed`, which does nothing.
function lists_changed end
announce(project::Project, mod::Module, line::LineNumberNode) = Core.eval(mod,
    Expr(:function, Expr(:call, Expr(:., @__MODULE__, QuoteNode(:lists_changed)), :(::$(typeof(project)))),
        Expr(:block, line, nothing)))
