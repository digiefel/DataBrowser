# Watch 142 countries grow richer and older, in the desktop application DataBrowserLive:
#
#     julia --project=examples --threads=auto examples/countries/countries.jl
#
# The file `data/gapminder.tsv` has one row for each country and each fifth year from 1952 to 2007:
#
#     country      continent  year  lifeExp  pop      gdpPercap
#     Afghanistan  Asia       1952  28.801   8425333  779.4453145
#     Afghanistan  Asia       1957  30.332   9240934  820.8530296
#
# As in the project on penguins (`examples/penguins`), one file gives many items. Here, each item is a
# country with a table of its own, and the countries of a continent form a *collection*, a group of
# items that the project also computes something for: how each country compares with its continent.
#
# Try this in the window:
#
# - Press "Play" in the map of wealth and health. Each disk is a country, and its area shows how many
#   people live there. The table of the continents follows the year.
# - Click on a disk. The tree selects that country, and the plot below compares it with its continent.
#   Shift and a click add a country. Rwanda is selected at first: see what happens around 1992.
# - Change a color in `mods/world.html` and save it. The map draws itself again with the new color.
#
# The data are from Gapminder (https://www.gapminder.org), as published for R by Jennifer Bryan at
# https://github.com/jennybc/gapminder (CC0).
#
# The script ends when the window closes. With `julia -i`, the REPL stays open on `workspace`.
using DataBrowser
# The functions that a client of the workspace calls, beside those of a project script.
using DataBrowser: wait_workspace_idle!, Selection, selection, visualize!, write!, query, item_address, TreeView, TableView, GraficoView
# What a script that declares views needs: the types of their fields, and the functions of an item.
using DataBrowser: DataBrowserAPI, AbstractView, AbstractDataItem, ViewInput, SelectionOutput, data, metadata, id
using DataFrames: DataFrame, groupby
using Grafico, Makie

# ## Make one item for each country
#
# `folder` is where DataBrowserLive looks for the folder `mods`, which holds the page of the map.
project = define_project("Countries"; sources=[joinpath(@__DIR__, "data")], folder=@__DIR__, config=ProjectConfig(save=false))

# `expand` divides the table of the file into one table for each country. `id` gives each country its
# own name as its key, so its id is the same if the order of the file changes. `collection` says which
# collection a country belongs to, and the tree groups the countries by it.
history(rows) = DataFrame(; rows.year, life_expectancy=rows.lifeExp, population=rows.pop, income=rows.gdpPercap)
register_csv!(project, :country; extensions=[".tsv"], eager=true,
    expand=(table, metadata) -> [(data=history(rows), metadata=(; country=rows.country[1], continent=rows.continent[1])) for rows in groupby(table, :country)],
    id=(data, metadata) -> metadata[:country],
    analyze=(data, metadata) -> (; years_gained=data.life_expectancy[end] - data.life_expectancy[1]),
    collection=(data, metadata) -> (; continent=metadata[:continent]),
    label=(data, metadata) -> metadata[:country],
)

# ## Compare each country with its continent
#
# The callbacks of a collection take the data and the metadata of all its items, as vectors, and give
# one value for each item. `process` adds a column to the table of each country: how many years its
# people live longer than the average person of the continent. `analyze` adds the rank of the country
# in its continent to the metadata.
average(values, people) = sum(values .* people) / sum(people)
function compare(countries, metadata)
    ## Every country has the same years, so row `n` is the same year in each table.
    usual = [average([country.life_expectancy[n] for country in countries], [country.population[n] for country in countries])
             for n in eachindex(countries[1].year)]
    return [hcat(country, DataFrame(; ahead=country.life_expectancy .- usual)) for country in countries]
end
function rank(countries, metadata)
    latest = [country.life_expectancy[end] for country in countries]
    return [(; rank=count(>(value), latest) + 1) for value in latest]
end
register_collection!(project, :continent; process=compare, analyze=rank, eager=true)

# ## Declare the view of the map
#
# A view is a struct. Its fields say what it takes from the workspace and what it keeps, and `output`
# computes what it shows. `World` takes the countries, shares the selection of the tree, and keeps the
# year that it shows.
@kwdef struct World <: AbstractView
    countries::ViewInput = String[]
    selection::SelectionOutput{AbstractDataItem} = SelectionOutput{AbstractDataItem}()
    year::Int = 1952
end
DataBrowserAPI.kind(::Type{World}) = :world

# The output has two tables. `countries` has one row for each country and year, and the page
# `mods/world.html` draws it. The page also writes `year` while it plays, and the workspace then
# computes the output again. `continents` has one row for each continent, for that year.
function DataBrowserAPI.output(workspace, view::World)
    countries = reduce(vcat, map(workspace[view.countries]) do item
        table = data(item)
        DataFrame(; id=id(item), country=metadata(item)[:country], continent=metadata(item)[:continent],
            table.year, table.life_expectancy, table.population, table.income)
    end)
    shown = countries[countries.year.==view.year, :]
    continents = map(collect(groupby(shown, :continent; sort=true))) do rows
        (; view.year, continent=rows.continent[1], millions=round(sum(rows.population) / 1e6; digits=1),
            life_expectancy=round(average(rows.life_expectancy, rows.population); digits=1),
            income=round(Int, average(rows.income, rows.population)))
    end
    return (; countries, continents=DataFrame(continents))
end

workspace = open_workspace(project)
wait_workspace_idle!(workspace)

# ## Open the window
comparison = @plot mapping(:data.year => "Year", :data.ahead => "Life expectancy above the average\nof the continent (years)"; color = binned(:country) => "Country") begin
    visual(Lines; linewidth = 3)
    visual(Scatter; markersize = 8)
end

countries = query(workspace, "SELECT id FROM items WHERE country IS NOT NULL ORDER BY country").id
first_ones = query(workspace, "SELECT id FROM items WHERE country IN ('Rwanda', 'Botswana', 'Tunisia')").id
africa = query(workspace, "SELECT id FROM items WHERE label = 'Africa'").id
tree = visualize!(workspace, TreeView(; selection=Selection(first_ones), expanded=africa, sort="label"); id="tree", replace=true, label="Countries")
visualize!(workspace, World(; countries=item_address.(countries), selection=selection(tree)); id="world", replace=true, label="Wealth and health")
visualize!(workspace, GraficoView(comparison; items="view/tree/selection"); id="comparison", replace=true, label="Compared with the continent")
# A view can follow a part of the output of another view, here the table of the continents.
visualize!(workspace, TableView(); items="view/world/output/continents", id="table", replace=true, label="Continents")

# How the windows of DataBrowserLive, the desktop client, divide the screen.
window(view) = (; id="w-$view", view)
split_screen(direction, ratio, first, second) = (; split=direction, ratio, first, second)
write!(workspace, "client/DataBrowserLive/layout", split_screen("right", 0.2, window("tree"),
    split_screen("down", 0.58, window("world"), split_screen("right", 0.5, window("comparison"), window("table")))))

browser = open_browser(workspace)
while !isinteractive() && isopen(browser)
    sleep(1)
end
