"""
Lets a plot take the shapes that packages for maps read, such as those of Shapefile.jl and GeoJSON.jl.
These packages load GeoInterface.jl, the interface that their shapes share. Grafico does not load it
itself: it adds methods to functions of Julia such as `!=`, and Julia then compiles much of Makie again.
"""
module GraficoGeoInterfaceExt

using Grafico
using GeoInterface: MultiPolygonTrait, PolygonTrait, coordinates, geomtrait, isgeometry

Grafico.is_map_shape(T::Type) = isgeometry(T)

function Grafico.to_geometry(transf, shape)
    isgeometry(shape) || throw(ArgumentError("Argument must be a geometry"))
    return polygons(geomtrait(shape), transf, coordinates(shape))
end

polygons(::PolygonTrait, transf, coords) = Grafico.to_polygon(transf, coords)
polygons(::MultiPolygonTrait, transf, coords) = Grafico.to_multipolygon(transf, coords)
polygons(trait, transf, coords) = throw(ArgumentError("Only `Polygon` and `MultiPolygon` are supported"))

end
