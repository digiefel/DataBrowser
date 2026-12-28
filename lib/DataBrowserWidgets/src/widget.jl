# # Which value has which widget

"""
    widget(f, arguments...; keywords...) -> view, a function, or nothing
    widget(value)

The view that a click on the call `f(arguments...)` opens in a code view, when the code writes out all arguments. For example, this gives the code
`Pulse(2, 0.8)` a view of the type `PulseView`:

```julia
DataBrowserWidgets.widget(::Type{Pulse}, width::Real, height::Real) = PulseView(width, height)
```

A method of `DataBrowserCore.as_code` for `PulseView` gives the code again when the user changes the view.

What the code writes gives the arguments of `widget`:

| In the code | The method that is called |
| --- | --- |
| `Pulse(2, 0.8)` | `widget(Pulse, 2, 0.8)` |
| `Pulse(; width=2, height=0.8)` | `widget(Pulse; width=2, height=0.8)` |
| `0.5 .. 3` | `widget(.., 0.5, 3)` |
| `(:gray, 0.5)` | `widget(tuple, :gray, 0.5)` |
| `[0.2, 0.5]` | `widget(Base.vect, 0.2, 0.5)` |
| `u"nm"` | `widget(var"@u_str", "nm")` |
| `9`, `true`, `"text"` or `:dash` | `widget(9)`, `widget(true)`, `widget("text")` or `widget(:dash)` |

The outermost expression comes first. If the result is `nothing`, its parts follow, so the numbers in `Point(2, 0.8)` get a slider each when
`Point` has no widget. An argument can be a call too: in `Date(2026, 1, 1) .. Date(2026, 2, 1)`, both ends are dates. Such an argument is computed only
when the call has a widget of its own, so `widget` must have methods only for functions that do nothing but make a value.

If the view needs the code as it is written, such as `1.50e-9`, the method returns a function. It gets this text and the name that gets the value, such as
`"width"` in `width = 9`, or `""`, and returns the view.

`methods(DataBrowserWidgets.widget)` shows all widgets of the packages and the project.
"""
widget(@nospecialize(f), @nospecialize(arguments...); keywords...) = nothing

# A symbol has a widget when it is in one of the lists.
function widget(name::Symbol)
    for list in lists()
        found = findfirst(==(name) ∘ first, choices(Val(list)))
        found === nothing || return choice(Val(list), last(choices(Val(list))[found]))
    end
    return nothing
end

"""
    choices(::Val{list}) -> Vector{Pair{Symbol,String}}

The symbols in the list with the name `list`, for the widget that chooses one of them. It opens for each symbol in the code that is in one of the lists. For example,
this gives `waveform = :sine` a widget with three symbols:

```julia
DataBrowserWidgets.choices(::Val{:waveform}) = [:sine => "∿", :square => "⊓", :triangle => "△"]
```

The text after each symbol is a sample that stands beside it: a character, the lengths of the dashes and gaps of a line, such as `"3 3"`, colors,
such as `"#440154 #21918c #fde725"`, or `""` for none. If two lists have a symbol, the list whose name comes first in the alphabet counts, so
`:gold` is a color, and not the colormap of that name.

The method runs for each symbol in the code, so a list that takes long to make is worth keeping, for example with `OncePerProcess`.
`methods(DataBrowserWidgets.choices)` shows all lists.
"""
function choices end
# The names of all lists.
lists() = sort!([T.parameters[1] for method in methods(choices) for T in (Base.unwrap_unionall(method.sig).parameters[2],) if T isa DataType && T <: Val && T.parameters[1] isa Symbol])

# What `widget` gives for a symbol of a list, with its sample. The color picker takes the place of the plain list for colors.
choice(::Val{list}, sample) where {list} = (text, _) -> ChoiceView(text, String(list))

"""
    ChoiceView(text, list)

Internal. The widget that shows all symbols of a list, and chooses one. Its output is the list, and its selection the chosen symbol.
"""
struct ChoiceView <: AbstractView
    text::String
    list::String
end
DataBrowserCore.as_code(view::ChoiceView) = view.text
DataBrowserAPI.output(_, view::ChoiceView) = listed(Symbol(view.list))
DataBrowserAPI.selection(_, view::ChoiceView) = Symbol(chopprefix(view.text, ":"))
listed(list::Symbol) = [(; text=repr(symbol), sample) for (symbol, sample) in choices(Val(list))]

"""
    sample(view) -> String

What the code shows after the value that `view` stands for: a character, a color such as `"#dc143c"`, or one of the other texts that
[`choices`](@ref) can give. The default is `""`, for nothing. This one puts a square with the color after each color:

```julia
DataBrowserWidgets.sample(view::ColorView) = view.color[1:7]
```
"""
sample(::AbstractView) = ""
sample(view::ChoiceView) = (found = filter(choice -> choice.text == view.text, listed(Symbol(view.list))); isempty(found) ? "" : only(found).sample)

"""
    click(view) -> String or nothing

The code that a click writes in place of the value that `view` stands for. The default is `nothing`: a click opens the view instead. This one
changes `true` to `false` and back:

```julia
DataBrowserWidgets.click(view::SwitchView) = string(!view.on)
```
"""
click(::AbstractView) = nothing

# The error of a method of `widget`, in place of its view.
struct FailedView <: AbstractView
    message::String
end
DataBrowserAPI.output(_, view::FailedView) = error(view.message)
