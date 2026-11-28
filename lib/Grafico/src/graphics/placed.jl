# Marks with `rel` or `px` in their coordinates. A Makie plot reads all its points in one space, so
# such a mark is drawn in data coordinates that are computed again whenever the limits or the size
# of the panel change.

# Private Makie recipe that draws a list of primitive marks with units in one panel.
Makie.@recipe_internal PlacedMark (marks,) begin
    "Color of a mark whose style sets none: the color of text, as for an axis label."
    color = @inherit textcolor
    strokecolor = nothing
    strokewidth = nothing
    linewidth = nothing
    linestyle = nothing
    fontsize = nothing
    align = nothing
    visible = true
    inspectable = false
end

Makie.convert_arguments(::Type{<:PlacedMark}, m::PrimitiveMark) = (PrimitiveMark[m],)
Makie.convert_arguments(::Type{<:PlacedMark}, ms::AbstractVector{<:PrimitiveMark}) = (collect(PrimitiveMark, ms),)

_is_plain(m::Measure) = iszero(m.pixel) && iszero(m.relative) && m.origin !== :edge
_placed_coordinates(p::PrimitiveMark) = [place_point(p.transform, x, y) for (x, y) in p.points]
# An arrow is always placed, because the size of its head is in pixels.
_placed(p::PrimitiveMark) = p.kind === :arrow || !all(xy -> all(_is_plain, xy), _placed_coordinates(p))

# Where each point of `p` lands in the data coordinates of `scene`, for the viewport `vp`.
function _placed_points(scene::Makie.Scene, p::PrimitiveMark, vp)
    w = Makie.widths(vp)
    tf = scene.transformation.transform_func[]
    itf = something(Makie.inverse_transform(tf), identity)
    to_pixel(q) = Makie.project(scene, :data, :pixel, Makie.apply_transform(tf, Makie.Point2d(q...)))
    to_data(q) = Makie.apply_transform(itf, Makie.Point2d(Makie.project(scene, :pixel, :data, Makie.Point2d(q...))[1:2]...))
    centre_px = w ./ 2
    centre = to_data(centre_px)
    # The pixel of the value `v` on axis `i`, and the value at the pixel `q` on axis `i`.
    axis_pixel(i, v) = to_pixel(i == 1 ? (v, centre[2]) : (centre[1], v))[i]
    axis_value(i, q) = to_data(i == 1 ? (q, centre_px[2]) : (centre_px[1], q))[i]
    pixel(i, m::Measure) = if m.origin === :data
        axis_pixel(i, m.data) + m.pixel + m.relative * w[i]
    else
        # From the edge of the panel; a value on the axis is then a length along it.
        from_edge = m.relative * w[i] + m.pixel
        iszero(m.data) ? from_edge : axis_pixel(i, axis_value(i, from_edge) + m.data)
    end
    return map(_placed_coordinates(p)) do (x, y)
        Makie.Point2d(to_data((pixel(1, x), pixel(2, y))))
    end
end

function Makie.plot!(pm::PlacedMark)
    scene = Makie.parent_scene(pm)
    layer_style = Dict{Symbol,Any}()
    for key in (:color, :strokecolor, :strokewidth, :linewidth, :linestyle, :fontsize, :align)
        value = pm[key][]
        value === nothing || (layer_style[key] = value)
    end
    common = (; visible=pm.visible, inspectable=pm.inspectable)
    children = Makie.AbstractPlot[]
    listeners = Makie.ObserverFunction[]
    # Draw the marks again whenever they change, as when an editor moves one: their number and kinds
    # may change too.
    # TODO: draw all primitives of one kind with one child plot, for marks repeated once per row.
    function draw!(marks)
        for c in children
            filter!(x -> x !== c, pm.plots)
            delete!(scene, c)
        end
        foreach(Makie.off, listeners)
        empty!(children)
        empty!(listeners)
        for p in marks
            t = p.transform
            pts = Makie.Observable(_placed_points(scene, p, Makie.viewport(scene)[]))
            push!(listeners, Makie.onany(scene.camera.projectionview, Makie.viewport(scene)) do _, vp
                pts[] = _placed_points(scene, p, vp)
            end...)
            style = merge(NamedTuple(layer_style), t.style)
            if p.kind === :poly
                push!(children, Makie.poly!(pm, Makie.lift(Polygon, pts); common..., _only(style, Poly)...))
            elseif p.kind === :lines
                push!(children, Makie.lines!(pm, pts; common..., _only(style, Lines)...))
            elseif p.kind === :arrow
                push!(children, Makie.lines!(pm, pts; common..., _only(style, Lines)...))
                head = Makie.lift(pts) do (from, to)
                    Polygon(_arrow_head(scene, from, to, get(t.style, :arrowsize, 10)))
                end
                push!(children, Makie.poly!(pm, head; common..., strokewidth=0, _only(style, Poly)...))
            elseif p.kind === :text
                θ = atan(t.c, t.a)
                push!(children, Makie.text!(pm, Makie.lift(first, pts); text=p.text, rotation=θ, common..., _only(style, Makie.Text)...))
            end
        end
    end
    draw!(pm.marks[])
    Makie.on(draw!, pm, pm.marks)
    return pm
end

# The three corners of an arrow head of `size` pixels with its tip at `to`, in data coordinates.
function _arrow_head(scene::Makie.Scene, from, to, size)
    tf = scene.transformation.transform_func[]
    itf = something(Makie.inverse_transform(tf), identity)
    px(q) = Makie.Point2d(Makie.project(scene, :data, :pixel, Makie.apply_transform(tf, q))[1:2]...)
    tip = px(to)
    d = tip - px(from)
    d = iszero(d) ? Makie.Vec2d(1, 0) : d / sqrt(sum(abs2, d))
    n = Makie.Vec2d(-d[2], d[1])
    corners = (tip, tip - size * d + size / 2 * n, tip - size * d - size / 2 * n)
    return [Makie.apply_transform(itf, Makie.Point2d(Makie.project(scene, :pixel, :data, Makie.Point3d(c..., 0))[1:2]...)) for c in corners]
end

# The limits of the axes include a coordinate only when it is measured from the zero of the axis,
# and then only its value on the axis. `NaN` leaves an axis alone, as for `Makie.VSpan`.
function Makie.data_limits(pm::PlacedMark)
    bb = Ref(Makie.Rect3d())
    for p in pm.marks[], xy in _placed_coordinates(p)
        v = map(m -> m.origin === :data ? m.data : NaN, xy)
        Makie.update_boundingbox!(bb, Makie.Point3d(v..., 0))
    end
    return bb[]
end
Makie.boundingbox(pm::PlacedMark, ::Symbol=:data) = Makie.apply_transform_and_model(pm, Makie.data_limits(pm))

# The settings of `style` that the plot type `P` takes, so that one layer style serves every kind.
_only(style::NamedTuple, ::Type{P}) where {P} =
    (; (k => v for (k, v) in pairs(style) if k in Makie.attribute_names(P))...)
