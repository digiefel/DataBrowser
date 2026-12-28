# The widgets for the code in `response.jl`: `Pulse(2, 0.8)` opens a drawing of the pulse, which `pulse.js` draws, and `:square` a list with the other shapes.
module PulseWidget

using DataBrowser: AbstractView, DataBrowserAPI, DataBrowserCore, DataBrowserWidgets
using Main: Pulse

# The view that opens below `Pulse(2, 0.8)` has the states `width` and `height`, with the values from the code.
struct PulseView <: AbstractView
    width::Float64
    height::Float64
end
DataBrowserWidgets.widget(::Type{Pulse}, width::Real, height::Real) = PulseView(width, height)
# The code of the view, once the user changed it.
DataBrowserCore.as_code(view::PulseView) = :(Pulse($(view.width), $(view.height)))
# The value of the view, for other views that follow it.
DataBrowserAPI.output(_, view::PulseView) = Pulse(view.width, view.height)

DataBrowserWidgets.choices(::Val{:shape}) = [:square => "⊓", :triangle => "∧", :halfsine => "∩"]

end
