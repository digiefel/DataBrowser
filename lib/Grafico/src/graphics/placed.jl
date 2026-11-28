# Marks placed by `T(…; space, units)`. A Makie plot reads all its points in one space, so a mark
# with a corner of the panel as its place, or pixels as its size, is drawn in data coordinates that
# are computed again whenever the limits or the size of the panel change.

# Private Makie recipe that draws a list of placed primitive marks in one panel.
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

_placed(p::PrimitiveMark) = _is_placed(p.transform)

# Where each point of `p` lands in the data coordinates of `scene`, for the viewport `vp`.
function _placed_points(scene::Makie.Scene, p::PrimitiveMark, vp)
    t = p.transform
    w = Makie.widths(vp)
    tf = scene.transformation.transform_func[]
    itf = something(Makie.inverse_transform(tf), identity)
    to_pixel(q) = Makie.project(scene, :data, :pixel, Makie.apply_transform(tf, Makie.Point2d(q...)))
    to_data(px) = Makie.apply_transform(itf, Makie.Point2d(Makie.project(scene, :pixel, :data, Makie.Point2d(px...))[1:2]...))
    centre = to_data(w ./ 2)
    # The anchor of the mark, in pixels and in data, per axis.
    anchor_px = map(1:2) do i
        t.space[i] === :relative && return t.anchor[i] * w[i]
        return to_pixel(i == 1 ? (t.anchor[1], centre[2]) : (centre[1], t.anchor[2]))[i]
    end
    anchor_data = to_data(anchor_px)
    return map(p.points) do (x, y)
        local_xy = (t.a * x + t.b * y + t.tx, t.c * x + t.d * y + t.ty)
        px = ntuple(i -> anchor_px[i] + (t.units[i] === :pixel ? local_xy[i] : local_xy[i] * w[i]), 2)
        from_px = to_data(px)
        Makie.Point2d(ntuple(i -> t.units[i] === :data ? anchor_data[i] + local_xy[i] : from_px[i], 2)...)
    end
end

function Makie.plot!(pm::PlacedMark)
    scene = Makie.parent_scene(pm)
    layer_style = Dict{Symbol,Any}()
    for key in (:color, :strokecolor, :strokewidth, :linewidth, :linestyle, :fontsize, :align)
        value = pm[key][]
        value === nothing || (layer_style[key] = value)
    end
    # TODO: draw all primitives of one kind with one child plot, for marks repeated once per row.
    for p in pm.marks[]
        t = p.transform
        pts = Makie.lift(pm, scene.camera.projectionview, Makie.viewport(scene)) do _, vp
            _placed_points(scene, p, vp)
        end
        common = (; visible=pm.visible, inspectable=pm.inspectable)
        style = merge(NamedTuple(layer_style), t.style)
        if p.kind === :poly
            polygon = Makie.lift(Polygon, pm, pts)
            Makie.poly!(pm, polygon; common..., _only(style, Poly)...)
        elseif p.kind === :lines
            Makie.lines!(pm, pts; common..., _only(style, Lines)...)
        elseif p.kind === :text
            θ = atan(t.c, t.a)
            Makie.text!(pm, Makie.lift(first, pm, pts); text=p.text, rotation=θ, common..., _only(style, Makie.Text)...)
        end
    end
    return pm
end

# The limits of the axes include a placed mark only on an axis where its place is a data value: the
# whole mark when its size is data too, else only its place. `NaN` leaves an axis alone, as for
# `Makie.VSpan`.
function Makie.data_limits(pm::PlacedMark)
    bb = Ref(Makie.Rect3d())
    for p in pm.marks[], (x, y) in p.points
        t = p.transform
        local_xy = (t.a * x + t.b * y + t.tx, t.c * x + t.d * y + t.ty)
        v = ntuple(2) do i
            t.space[i] === :data || return NaN
            return t.units[i] === :data ? t.anchor[i] + local_xy[i] : t.anchor[i]
        end
        Makie.update_boundingbox!(bb, Makie.Point3d(v..., 0))
    end
    return bb[]
end
Makie.boundingbox(pm::PlacedMark, ::Symbol=:data) = Makie.apply_transform_and_model(pm, Makie.data_limits(pm))

# The settings of `style` that the plot type `P` takes, so that one layer style serves every kind.
_only(style::NamedTuple, ::Type{P}) where {P} =
    (; (k => v for (k, v) in pairs(style) if k in Makie.attribute_names(P))...)
