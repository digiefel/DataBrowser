# The view type `Counter` of the example: each field is a state of the view, which the windows of the
# view share and the workspace saves in `databrowser.toml`. `kind` names the kind of the view, and the
# mod `mods/counter.html` names the type that it draws. The view type `Note` has no Julia code: its
# mod `mods/note.js` describes it.
using DataBrowserAPI: AbstractView
import DataBrowserAPI

"""A counter: a number that a button in the view counts up."""
struct Counter <: AbstractView
    count::Int
end
Counter(; count::Integer=0) = Counter(Int(count))
DataBrowserAPI.kind(::Type{Counter}) = :counter
DataBrowserAPI.label(::Counter) = "Counter"
