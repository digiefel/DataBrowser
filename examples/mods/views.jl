# The view types of the example: each field is a state of the view, which the windows of the view
# share and the workspace saves in `databrowser.toml`. `kind` names the kind of the view, and the mod
# of the project names the type that it draws.
using DataBrowserAPI: AbstractView
import DataBrowserAPI

"""A note: a text that the person writes."""
struct Note <: AbstractView
    text::String
end
Note(; text::AbstractString="") = Note(String(text))
DataBrowserAPI.kind(::Type{Note}) = :note
DataBrowserAPI.label(::Note) = "Note"

"""A counter: a number that a button in the view counts up."""
struct Counter <: AbstractView
    count::Int
end
Counter(; count::Integer=0) = Counter(Int(count))
DataBrowserAPI.kind(::Type{Counter}) = :counter
DataBrowserAPI.label(::Counter) = "Counter"
