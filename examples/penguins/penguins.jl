# Browse 344 penguins of one table, in the desktop application DataBrowserLive:
#
#     julia --project=examples --threads=auto examples/penguins/penguins.jl
#
# Researchers measured penguins of three species on three islands of Antarctica. The file
# `data/penguins.csv` has one row for each penguin:
#
#     species,island,bill_length_mm,bill_depth_mm,flipper_length_mm,body_mass_g,sex,year
#     Adelie,Torgersen,39.1,18.7,181,3750,male,2007
#     Adelie,Torgersen,39.5,17.4,186,3800,female,2007
#
# In the project on transistors (`examples/transistors`), each file is one item of the tree. Here,
# one file gives 344 items, one for each penguin, so the user can sort, filter and select penguins.
#
# Try this in the window:
#
# - Look at the plot of the bills. Over all the penguins, a longer bill is a flatter one: the dashed
#   line falls. Within each species, a longer bill is a deeper one: the coloured lines rise.
# - Click on "+ Filter" above the tree, choose `sex` and then `male`. Select the penguins that stay,
#   and compare their bodies in the plot at the right.
# - Click on the title of a column of the table to sort by it.
#
# The data are from https://github.com/allisonhorst/palmerpenguins, in the public domain (CC0).
# They were collected by Kristen Gorman and the Palmer Station, Antarctica LTER.
#
# The script ends when the window closes. With `julia -i`, the REPL stays open on `workspace`.
using DataBrowser
# The functions that a client of the workspace calls, beside those of a project script.
using DataBrowser: wait_workspace_idle!, Address, query, item_address, Tag, TreeView, MetadataTable, GraficoView
using Grafico, Makie

# ## Make one item for each penguin
#
# `register_csv!` is `register_item!` with a `read` for text files with columns: it gives the whole
# table of a file. `expand` divides that table into the items that the tree shows. Each item has
# data and metadata. Everything known about a penguin is a single value, such as its mass, so it all
# becomes metadata, which the tree and the table can sort and filter, and there is no data left.
#
# The file has `NA` where a value is missing. The metadata of a penguin leaves these values out.
known(row) = Dict{Symbol,Any}(name => value for (name, value) in pairs(row) if !ismissing(value))

# The project saves nothing, so each run starts in the same way.
project = define_project("Penguins"; sources=[joinpath(@__DIR__, "data")], config=ProjectConfig(save=false))
register_csv!(project, :penguin;
    read_options=(; missingstring="NA"),
    expand=(table, metadata) -> [(data=nothing, metadata=merge(known(row), Dict(:number => n))) for (n, row) in enumerate(eachrow(table))],
    label=(data, metadata) -> "$(metadata[:species]) $(metadata[:number])",
)

workspace = open_workspace(project)
wait_workspace_idle!(workspace)

# ## Find penguins with a query, and tag them
#
# `query` runs SQL on the table `items`, which has one row for each item and one column for each
# metadata name. A *tag* is a coloured mark on an item. This one marks the penguins that nobody
# measured, and the tree shows its colour.
penguins = query(workspace, "SELECT id FROM items WHERE species IS NOT NULL ORDER BY number").id
unmeasured = query(workspace, "SELECT id FROM items WHERE species IS NOT NULL AND body_mass_g IS NULL").id
workspace.tags["not measured"] = Tag("not measured"; color="d62728")
workspace["tags/not measured/items"] = unmeasured

# ## Draw the plots
#
# `line` gives the straight line that fits the points best. `apply` calls it once for each colour,
# and so for each species. With `color = nothing`, all the penguins are one group.
function line(x, y)
    x_mean, y_mean = sum(x) / length(x), sum(y) / length(y)
    slope = sum((x .- x_mean) .* (y .- y_mean)) / sum((x .- x_mean) .^ 2)
    ends = [extrema(x)...]
    return (; bill_length_mm=ends, bill_depth_mm=y_mean .+ slope .* (ends .- x_mean))
end

# Each species has the same colour in both plots, also when only some species are selected.
species_colors = ["Adelie" => :darkorange, "Chinstrap" => :purple, "Gentoo" => :teal]

bills = @plot mapping(:bill_length_mm => "Length of the bill (mm)", :bill_depth_mm => "Depth of the bill (mm)"; color = binned(:species) => "Species") begin
    visual(Scatter; markersize = 7, alpha = 0.5)
    fit = apply([:bill_length_mm, :bill_depth_mm] => line)
    fit * visual(Lines; linewidth = 3)
    mapping(; color = nothing) * apply([:bill_length_mm, :bill_depth_mm] => line) * visual(Lines; color = :black, linestyle = :dash, linewidth = 2)
    Scales(color = (; palette = species_colors))
end
bodies = @plot mapping(:flipper_length_mm => "Length of the flipper (mm)", :body_mass_g => "Mass (g)"; color = binned(:species) => "Species") begin
    visual(Scatter; markersize = 9)
    Scales(color = (; palette = species_colors))
end

# ## Open the window
#
# The plot of the bills always shows every penguin. The plot of the bodies follows the tree, where
# all the penguins are selected at first.
measured = setdiff(penguins, unmeasured)
workspace.views["tree"] = TreeView(; sort="species, number")
workspace["views/tree/state/selection"] = measured
workspace.views["bills"] = GraficoView(bills)
workspace["views/bills/input/items"] = item_address.(measured)
workspace.views["bodies"] = GraficoView(bodies)
workspace["views/bodies/input/items"] = "views/tree/output/selection"
workspace.views["metadata"] = MetadataTable(; filter="species IS NOT NULL", sort="body_mass_g DESC",
    order=["label", "island", "sex", "year", "body_mass_g", "flipper_length_mm", "bill_length_mm", "bill_depth_mm"],
    hidden=["id", "readiness", "groups", "filename", "species", "number"])
# The table and the tree share what is selected.
workspace["views/metadata/state/selection"] = Address("views/tree/state/selection")

# The names that the windows show.
workspace["views/tree/state/label"] = "Penguins"
workspace["views/bills/state/label"] = "Bills of all penguins"
workspace["views/bodies/state/label"] = "Bodies of the selected penguins"
workspace["views/metadata/state/label"] = "Measurements"

# How the windows of DataBrowserLive, the desktop client, divide the screen, as in the project on
# transistors.
window(view) = (; id="w-$view", view)
split_screen(direction, ratio, first, second) = (; split=direction, ratio, first, second)
workspace["clients/DataBrowserLive/layout"] = split_screen("right", 0.24, window("tree"),
    split_screen("down", 0.6, split_screen("right", 0.5, window("bills"), window("bodies")), window("metadata")))

browser = open_browser(workspace)
while !isinteractive() && isopen(browser)
    sleep(1)
end
