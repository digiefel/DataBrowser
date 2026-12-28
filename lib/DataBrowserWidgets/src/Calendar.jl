"""
    Calendar

The widget for a date or a time, such as `Date(2026, 12, 20)` or `Time("14:30")`: a calendar of the month, and fields for the time.
"""
module Calendar

import DataBrowserCore
import ..DataBrowserWidgets: widget
using DataBrowserAPI: AbstractView
using Dates: Date, DateTime, Time

# `text` is the call as the code has it, and `value` is the date as ISO 8601 has it.
struct DateView <: AbstractView
    text::String
    value::String
end
DataBrowserCore.as_code(view::DateView) = view.text
widget(::Type{T}, parts::Union{Integer,AbstractString}...) where {T<:Union{Date,DateTime,Time}} = (value = string(T(parts...)); (text, _) -> DateView(text, value))

end
