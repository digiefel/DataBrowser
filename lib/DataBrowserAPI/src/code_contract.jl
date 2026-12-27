# A code view gives a value that is written out in the code, such as `9` or `:crimson`, a *widget*: a control below the line that
# changes the value, such as a slider. Two functions say which code gets which widget, and a client, or a mod of the client, draws it:
#
# ```text
#     pulse = Pulse(2, 0.8)     in the code of the project
#               │
#               ▼
#     widget(Pulse, 2, 0.8)     a method in Julia gives the name of the widget, `:pulse`
#               │
#               ▼
#     mods/pulse.js             a file of the project draws the widget `pulse`, and writes `Pulse(3, 0.8)`
# ```

"""
    widget(f, arguments...; keywords...) -> name, name => value, or nothing
    widget(value)

The name of the widget that a code view opens for the call `f(arguments...)`, when the code writes out all arguments. For example,
this gives the code `Pulse(2, 0.8)` the widget `pulse`:

```julia
struct Pulse
    width::Float64
    height::Float64
end
DataBrowserAPI.widget(::Type{Pulse}, width::Real, height::Real) = :pulse
```

A mod of DataBrowserLive draws the widget, as the section "Widgets" of its README shows. If it needs something that the code does not say, the
method gives that too, as `:pulse => (; unit="ms")`. The value is one that JSON can hold.

What the code writes gives the arguments of `widget`:

| In the code | The method that the code view calls |
| --- | --- |
| `Pulse(2, 0.8)` | `widget(Pulse, 2, 0.8)` |
| `Pulse(; width=2, height=0.8)` | `widget(Pulse; width=2, height=0.8)` |
| `0.5 .. 3` | `widget(.., 0.5, 3)` |
| `(:gray, 0.5)` | `widget(tuple, :gray, 0.5)` |
| `[0.2, 0.5]` | `widget(Base.vect, 0.2, 0.5)` |
| `u"nm"` | `widget(var"@u_str", "nm")` |
| `9`, `true`, `"text"` or `:dash` | `widget(9)`, `widget(true)`, `widget("text")` or `widget(:dash)` |

The code view calls `widget` for the outermost expression first. If the result is `nothing`, it goes on to the parts of the expression, so
the numbers in `Point(2, 0.8)` get a slider each when `Point` has no widget. An argument can be a call too: in
`Date(2026, 1, 1) .. Date(2026, 2, 1)`, both ends are dates. The code view computes such an argument only when the call has a widget of its own,
so `widget` must have methods only for functions that do nothing but make a value.

`methods(DataBrowserAPI.widget)` lists every widget of the packages and the project.
"""
widget(@nospecialize(f), @nospecialize(arguments...); keywords...) = nothing
widget(::Bool) = :switch
widget(::Real) = :number
## A number such as `0x1f` is mostly a code, and seldom a quantity.
widget(::Unsigned) = nothing
widget(::Type{T}, parts::Union{Integer,AbstractString}...) where {T<:Union{Date,DateTime,Time}} = :date => string(T(parts...))
function widget(name::Symbol)
    for list in lists()
        found = findfirst(==(name) ∘ first, choices(Val(list)))
        found === nothing && continue
        sample = last(choices(Val(list))[found])
        ## The widget of a color picks any other color too.
        return list === :color ? :color => sample : :choice => (; list, sample)
    end
    return nothing
end

"""
    choices(::Val{list}) -> Vector{Pair{Symbol,String}}

The symbols in the list with the name `list`, for the widget that chooses one of them. A code view opens it for a symbol in the code that is in
one of the lists. For example, this gives `waveform = :sine` a widget with three symbols:

```julia
DataBrowserAPI.choices(::Val{:waveform}) = [:sine => "∿", :square => "⊓", :triangle => "△"]
```

The text after each symbol is a sample that the client draws beside it: a character, the lengths of the dashes and gaps of a line, such as
`"3 3"`, colors, such as `"#440154 #21918c #fde725"`, or `""` for none. If two lists have a symbol, the list whose name comes first in
the alphabet counts, so `:gold` is a color, and not the colormap of that name.

A code view calls the method for each symbol in the code, so a list that takes long to make is worth keeping, for example with
`OncePerProcess`. `methods(DataBrowserAPI.choices)` shows all lists.
"""
function choices end
# The names of all lists.
lists() = sort!([T.parameters[1] for method in methods(choices) for T in (Base.unwrap_unionall(method.sig).parameters[2],) if T isa DataType && T <: Val && T.parameters[1] isa Symbol])
