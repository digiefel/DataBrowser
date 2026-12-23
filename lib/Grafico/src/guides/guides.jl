default_orientation(position) = position in [:top, :bottom] ? :horizontal : :vertical

default_isvertical(position) = default_orientation(position) == :vertical
