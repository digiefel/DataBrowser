using GeometryBasics: MultiPolygon, Polygon, coordinates
using Makie: Makie, Attributes, Point2f, Poly, poly!, @recipe

struct TrivialTransformation end

const trivialtransformation = TrivialTransformation()

(::TrivialTransformation)(pt) = pt[1], pt[2]

to_points(transf, ring) = map(Point2f ∘ transf, ring)

function to_polygon(transf, rings)
    exterior, interiors... = map(Base.Fix1(to_points, transf), rings)
    return Polygon(exterior, interiors)
end

function to_multipolygon(transf, coords)
    polygons = map(Base.Fix1(to_polygon, transf), coords)
    return MultiPolygon(polygons)
end

# The shape as a polygon or a group of polygons of GeometryBasics, with each point changed by `transf`.
# The extension for GeoInterface.jl converts the shapes that packages for maps read.
to_geometry(transf, shape::Polygon) = to_polygon(transf, map(coordinates, [[shape.exterior]; shape.interiors]))
to_geometry(transf, shape::MultiPolygon) = MultiPolygon([to_geometry(transf, polygon) for polygon in shape.polygons])

"""
    choropleth(geometries; transformation, attributes...)

Choropleth map, where regions are defined by `geometries`: polygons of GeometryBasics, or the shapes
that a package for maps, such as Shapefile.jl or GeoJSON.jl, reads.
Use `transformation` to transform coordinates
(see [Proj.jl](https://github.com/JuliaGeo/Proj.jl) for more information).

!!! warning

    The `transformation` keyword argument is experimental and could be deprecated
    (even in a non-breaking release) in favor of a different syntax.
"""
@recipe Choropleth (geometries,) begin
    Makie.documented_attributes(Poly)...
end

function Makie.plot!(p::Choropleth)
    poly!(p, Attributes(p), p.geometries)
    return p
end

Makie.used_attributes(::Type{<:Choropleth}, v::AbstractVector) = (:transformation,)

function Makie.convert_arguments(
        ::Type{<:Choropleth}, v::AbstractVector;
        transformation = trivialtransformation
    )
    geometries = map(Base.Fix1(to_geometry, transformation), v)
    return (geometries,)
end
