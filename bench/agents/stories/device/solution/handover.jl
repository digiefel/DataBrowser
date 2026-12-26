using DataBrowser: DataBrowserAPI, output, write!, views
const view_id = "field"
shape(s) = s[5] == 1 ? (; x=s[1], y=s[2], width=s[3], height=s[4], voltage=s[6], permittivity=nothing) :
    (; x=s[1], y=s[2], width=s[3], height=s[4], voltage=nothing, permittivity=s[6])
shapes(workspace) = shape.(read(workspace, "view/field/state/shapes").values)
set_shapes!(workspace, new) = write!(workspace, "view/field/state/shapes",
    [Float64[s.x, s.y, s.width, s.height, s.voltage !== nothing, something(s.voltage, s.permittivity)] for s in new])
function potential(workspace, x, y)
    found = output(views(workspace)["field"])
    return found.potential[round(Int, x / found.step)+1, round(Int, y / found.step)+1]
end
function screen_position(workspace, x, y, width, height)
    scale = min(width / 400, height / 300)
    return ((width - 400scale) / 2 + scale * x, (height - 300scale) / 2 + scale * (300 - y))
end
