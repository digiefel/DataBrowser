"""
    Switches

The widget for `true` and `false`: a click changes one into the other.
"""
module Switches

import DataBrowserAPI
import DataBrowserCore
import ..DataBrowserWidgets: click, widget
using DataBrowserAPI: AbstractView

struct SwitchView <: AbstractView
    on::Bool
end
DataBrowserCore.as_code(view::SwitchView) = string(view.on)
DataBrowserAPI.output(_, view::SwitchView) = view.on
click(view::SwitchView) = string(!view.on)
widget(on::Bool) = SwitchView(on)

end
