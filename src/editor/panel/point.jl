# The point that the user clicked in the figure: its coordinates, and the columns that the plot shows.

number_text(value::Real) = setting_code(Float64(value))
number_text(value) = string(value)

# The names and the values of a point of a plot: its coordinates, and the columns that the plot shows.
function point_facts(plot, index)
    (; xlabel, ylabel, zlabel, fields) = point_labels(plot)
    facts = Fact[]
    positions = haskey(plot, :positions) ? plot.positions[] : []
    if index in eachindex(positions)
        names = (xlabel, ylabel, zlabel)
        append!(facts, [Fact(name, number_text(value)) for (name, value) in zip(names, positions[index])])
    end
    for (name, values) in fields
        value = length(values) == 1 ? first(values) : get(values, index, nothing)
        value === nothing || push!(facts, Fact(string(name), string(value)))
    end
    return facts
end

function point_lines(panel)
    selection = panel.editor.selection[]
    (selection === nothing || selection[2] === nothing) && return Any[]
    plot, index = selection
    label = point_labels(plot).label
    isempty(label) && (label = plot_name(plot))
    facts = point_facts(plot, index)
    copied = join(("$(fact.name): $(fact.value)" for fact in facts), '\n')
    close(panel) = panel.editor.selection[] = nothing
    return Any[Title("$(uppercasefirst(label)), point $index"); facts; Actions(:point, ["copy" => CopyText(copied), "close" => close]); Rule()]
end

"What a click does that copies a text."
struct CopyText
    text::String
end
function act!(panel, copy::CopyText)
    try
        clipboard(copy.text)
    catch
        ## On Linux, Julia needs the program xclip, xsel or wl-clipboard for this.
        after_event(() -> panel.state = merge(panel.state, Dict{String, Any}("error" => "Failed to copy: Julia found no program for the clipboard.")), panel)
    end
    return
end

# What the panel shows about a point of `plot`, as the tooltips of WgpuMakie do: the label of the plot, the
# labels of the coordinates, and `fields`, pairs of a column's name and its values.
function point_labels(plot::AbstractPlot)
    hidden = haskey(plot, :inspectable) && plot.inspectable[] === false
    given = hidden ? nothing : inspector_label(plot)
    label = hidden ? "" : plot_label(plot, given)
    isnothing(given) && return (; label, xlabel = "x", ylabel = "y", zlabel = "z", fields = ())
    zlabel = hasproperty(given, :zlabel) ? string(given.zlabel) : "z"
    return (; label, xlabel = string(given.xlabel), ylabel = string(given.ylabel), zlabel, given.fields)
end

# The names and fields that the user gave the plot for its tooltip, or `nothing`. Makie computes the value
# of an attribute when something reads it, and keeps the type of the first value. So reading `automatic`
# from the plot would make Makie fail when the plot gets a label later, as each new plot of Grafico does.
function inspector_label(plot)
    haskey(plot.attributes, :inspector_label) || return nothing
    input = get(plot.attributes.inputs, :inspector_label, nothing)
    (isnothing(input) || Makie.to_value(input.value) === Makie.automatic) && return nothing
    label = plot.inspector_label[]
    return all(name -> hasproperty(label, name), (:fields, :xlabel, :ylabel)) ? label : nothing
end

function plot_label(plot, given)
    hasproperty(given, :label) && !isempty(string(given.label)) && return string(given.label)
    return haskey(plot, :label) ? string(something(plot.label[], "")) : string(Makie.plotkey(plot))
end
