"""
    Numbers

The widgets for a number, such as `width = 9` or `1.5e-9`: a slider, and a field with buttons for one step.
"""
module Numbers

import DataBrowserAPI
import DataBrowserCore
import ..DataBrowserWidgets: widget
using DataBrowserAPI: AbstractView

# `text` is the number as the code has it, so that `1.50e-9` stays in this notation. The slider for a `name` such as `alpha` goes from 0 to 1.
struct NumberView <: AbstractView
    text::String
    name::String
end
DataBrowserCore.as_code(view::NumberView) = view.text
DataBrowserAPI.output(_, view::NumberView) = Meta.parse(view.text)
## A number such as `0x1f` is mostly a code, and seldom a quantity, so it has no widget.
widget(::Union{AbstractFloat,Signed,Rational}) = NumberView

end
