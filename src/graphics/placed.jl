# Shapes with coordinates in pixels, relative to the panel or in the space of a scale. A Makie plot reads all its points in one space, so
# such a mark is drawn in data coordinates that are computed again whenever the limits or the size
# of the panel change.

# Private Makie recipe that draws a list of shapes with units in one panel.
Makie.@recipe_internal PlacedMark (marks,) begin
    "Color of a mark whose style sets none: the color of text, as for an axis label."
    color = @inherit textcolor
    strokecolor = nothing
    strokewidth = nothing
    linewidth = nothing
    linestyle = nothing
    fontsize = nothing
    align = nothing
    "Whether data-space coordinates contribute to axis autolimits."
    autolimits = true
    visible = true
    inspectable = false
end

Makie.convert_arguments(::Type{<:PlacedMark}, m::PrimitiveMark) = (PrimitiveMark[m],)
Makie.convert_arguments(::Type{<:PlacedMark}, ms::AbstractVector{<:PrimitiveMark}) = (collect(PrimitiveMark, ms),)

_is_plain(m::Measure) = iszero(m.pixel) && iszero(m.relative) && isempty(m.refs) && m.origin in (:data, :none)
_placed_coordinates(p::PrimitiveMark) = [place_point(p.transform, x, y) for (x, y) in p.points]
_placed(p::PrimitiveMark) = !all(xy -> all(_is_plain, xy), _placed_coordinates(p))

# The shapes that `visual(PlacedMark, marks)` draws, so that `T`, `U` and `R` move them again.
shape(::Type{<:PlacedMark}, arguments, attributes) = CompositeMark(AbstractMark[(v.x for v in only(arguments))...])

# Resolve category / temporal references inside `Measure.refs` against an axis's scales so
# `PlacedMark` receives plain numeric coordinates in scale space.
function _resolve_scaled_ref(ref, channel::Type{<:VisualChannel}, ase)
    cat_dict = get(ase.categoricalscales, channel, nothing)
    if cat_dict !== nothing && !isempty(cat_dict)
        scale = first(values(cat_dict))
        dv = datavalues(scale)
        pv = plotvalues(scale)
        idx = findfirst(d -> unwrap_isequal(d, ref), dv)
        if idx === nothing
            dl = datalabels(scale)
            idx = findfirst(l -> isequal(l, ref), dl)
        end
        idx !== nothing && return Float64(pv[idx])
        axis_name = channel === XChannel ? "x" : "y"
        throw(ArgumentError("scaled($(repr(ref))) does not match any category on the $axis_name axis; available categories are $(join(repr.(dv), ", "))."))
    end
    ref isa TimeType && return Float64(datetime2float(ref))
    axis_name = channel === XChannel ? "x" : "y"
    throw(ArgumentError("scaled($(repr(ref))) requires a categorical $axis_name axis (or a real number)."))
end

function _resolve_measure(m::Measure, channel::Type{<:VisualChannel}, ase)
    isempty(m.refs) && return m
    val = m.data + sum(w * _resolve_scaled_ref(ref, channel, ase) for (ref, w) in m.refs; init = 0.0)
    return Measure(val, m.pixel, m.relative, m.origin)
end

function _resolve_mark_measures(p::PrimitiveMark, ase)
    t = p.transform
    tx = _resolve_measure(t.tx, XChannel, ase)
    ty = _resolve_measure(t.ty, YChannel, ase)
    points = [(_resolve_measure(x, XChannel, ase), _resolve_measure(y, YChannel, ase)) for (x, y) in p.points]
    return PrimitiveMark(p.plottype, points, p.attributes, MarkTransform(t.a, t.b, tx, t.c, t.d, ty))
end

function _resolve_entry_measures(entry::Entry, ase)
    entry.plottype === PlacedMark || return entry
    arg = only(entry.positional)
    resolved = arg isa PrimitiveMark ? _resolve_mark_measures(arg, ase) :
               arg isa AbstractVector ? PrimitiveMark[_resolve_mark_measures(m, ase) for m in arg] : arg
    return Entry(entry.plottype, Any[resolved], entry.named)
end

# Where each point of `p` lands in the data coordinates of `scene`, for the viewport `vp`.
function _placed_points(scene::Makie.Scene, p::PrimitiveMark, vp)
    w = Makie.widths(vp)
    tf = scene.transformation.transform_func[]
    itf = something(Makie.inverse_transform(tf), identity)
    to_pixel(q) = Makie.project(scene, :data, :pixel, Makie.apply_transform(tf, Makie.Point2d(q...)))
    to_data(q) = Makie.apply_transform(itf, Makie.Point2d(Makie.project(scene, :pixel, :data, Makie.Point2d(q...))[1:2]...))
    centre_px = w ./ 2
    centre = to_data(centre_px)
    centre_scaled = Makie.apply_transform(tf, centre)
    # The pixel of the value `v` on axis `i`, of the place `v` in the space of its scale, and the
    # value at the pixel `q` on axis `i`.
    axis_pixel(i, v) = to_pixel(i == 1 ? (v, centre[2]) : (centre[1], v))[i]
    scaled_pixel(i, v) = Makie.project(scene, :data, :pixel, Makie.Point2d(i == 1 ? (v, centre_scaled[2]) : (centre_scaled[1], v)))[i]
    axis_value(i, q) = to_data(i == 1 ? (q, centre_px[2]) : (centre_px[1], q))[i]
    pixel(i, m::Measure) = if m.origin === :data
        axis_pixel(i, m.data) + m.pixel + m.relative * w[i]
    elseif m.origin === :scaled
        scaled_pixel(i, m.data) + m.pixel + m.relative * w[i]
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
    ## A colour role gives the mark its colour as a vector of one entry.
    haskey(layer_style, :color) && (layer_style[:color] = _mark_color(layer_style[:color]))
    common = (; visible=pm.visible, inspectable=pm.inspectable)
    children = Makie.AbstractPlot[]
    listeners = Makie.ObserverFunction[]
    # Draw the marks again whenever they change, as when an editor moves one: their number and kinds
    # may change too. One child plot draws each run of marks that `joins` allows.
    function draw!(marks)
        for c in children
            filter!(x -> x !== c, pm.plots)
            delete!(scene, c)
        end
        foreach(Makie.off, listeners)
        empty!(children)
        empty!(listeners)
        styles = [_only(merge(NamedTuple(layer_style), _drawn_attributes(p.plottype, p)), p.plottype) for p in marks]
        for run in runs([Makie.plotsym(p.plottype) for p in marks], styles)
            P = marks[first(run)].plottype
            placed(vp) = [_placed_points(scene, marks[i], vp) for i in run]
            pts = Makie.Observable(placed(Makie.viewport(scene)[]))
            push!(listeners, Makie.onany(scene.camera.projectionview, Makie.viewport(scene)) do _, vp
                pts[] = placed(vp)
            end...)
            if length(run) == 1
                arguments = [Makie.lift(pts -> _draw_arguments(P, only(pts))[i], pts) for i in eachindex(_draw_arguments(P, only(pts[])))]
                push!(children, Makie.plotfunc!(P)(pm, arguments...; common..., styles[only(run)]...))
            else
                kind = Val(Makie.plotsym(P))
                argument = Makie.lift(pts -> first(joined(kind, [only(_draw_arguments(P, q)) for q in pts])), pts)
                counts = last(joined(kind, [only(_draw_arguments(P, q)) for q in pts[]]))
                style = joined_colour(styles[first(run)], styles[run], counts)
                push!(children, Makie.plotfunc!(P)(pm, argument; common..., style...))
            end
        end
    end
    draw!(pm.marks[])
    Makie.on(draw!, pm, pm.marks)
    return pm
end

_mark_color(color) = color
_mark_color(color::AbstractVector) = only(color)

# The limits of the axes include a coordinate only when it is measured from the zero of the axis,
# and then only its value on the axis. `NaN` leaves an axis alone, as for `Makie.VSpan`.
function Makie.data_limits(pm::PlacedMark)
    pm.autolimits[] || return Makie.Rect3d()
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

# The legend entry of shapes with units: a line in their color.
legend_elements(T::Type{PlacedMark}, attributes, scale_args::MixedArguments) =
    [LineElement(color = _get(T, scale_args, attributes, :color))]
