# Compare transistors of different sizes, in the desktop application DataBrowserLive:
#
#     julia --project=examples --threads=auto examples/transistors/transistors.jl
#
# A transistor is a switch: the voltage on its *gate* turns on a current that flows through the
# *channel*, the path between its other two contacts, the *source* and the *drain*. The *threshold
# voltage* is the gate voltage at which the current starts to flow. A designer of a chip wants to
# know how it depends on the length of the channel, because short transistors are the fastest. These
# measurements show that it rises from about 0.5 V in a long transistor to 0.7 V in a short one.
#
# The folder `data` holds measurements of 13 transistors that SkyWater made, with channels from 0.15
# to 25 µm long. Each file holds one *sweep*, a measurement of the current while one voltage rises in
# small steps. There are two files for each transistor:
#
#     end of the name    sweep     voltage that rises      what the curve shows
#     IDVG               gate      gate, 0 to 1.8 V        where the transistor turns on
#     IDVD               drain     drain, 0 to 1.8 V       how much current it carries once it is on
#
# The window lists the files in a tree at the left. Beside it, one plot shows the curves of the files
# selected in the tree, and another plot shows the threshold voltage of all the transistors. When you
# select drain sweeps in place of gate sweeps, the first plot changes to the plot for drain sweeps.
# A table below the plots lists the results of all the files.
#
# The files come from https://github.com/google/skywater-pdk-sky130-raw-data, under the Apache 2.0
# license in `data/LICENSE`.
#
# The script ends when the window closes. With `julia -i`, the REPL stays open on `workspace`.
using DataBrowser
# The functions that a client of the workspace calls, beside those of a project script.
using DataBrowser: wait_workspace_idle!, Address, item_address, TreeView, MetadataTable, MakieView, GraficoView
using DataFrames: DataFrame, groupby, nrow
using Grafico, Makie

# ## Read a file
#
# A file has one block of rows for each combination of the voltages that stay constant during a
# sweep. `VB` is the voltage of the silicon below the transistor:
#
#     BEGIN_DB
#      ICCAP_VAR VB         0
#      ICCAP_VAR VD         0.1
#
#      #VG              IG              ID              IB
#       0               9.656e-010      1.0079e-009     -8.944e-009
#       0.05            1.1954e-009     -1.239e-010     -1.4332e-008
#       ...
#     END_DB
#
# `read_curves` makes one table from all the blocks. Its columns are the voltages in volts and the
# drain current `ID` in ampere.
function read_curves(path)
    table = DataFrame(VG=Float64[], VD=Float64[], VB=Float64[], ID=Float64[])
    constants, columns = Dict{String,Float64}(), String[]
    in_block = false
    for line in eachline(path)
        words = split(line)
        if isempty(words)
            continue
        elseif words[1] == "BEGIN_DB"
            in_block = true
        elseif words[1] == "END_DB"
            in_block = false
        elseif in_block && words[1] == "ICCAP_VAR"
            constants[words[2]] = parse(Float64, words[3])
        elseif in_block && startswith(words[1], "#")
            columns = [lstrip(words[1], '#'); words[2:end]]
        elseif in_block
            row = merge(constants, Dict(columns .=> parse.(Float64, words)))
            push!(table, (; VG=row["VG"], VD=row["VD"], VB=row["VB"], ID=row["ID"]))
        end
    end
    return table
end

# The name of a file holds the width and the length of the channel in µm, with a `p` for the decimal
# point, and which voltage was swept: `sky130_fd_pr__nfet_01v8_w0p36u_l0p15u_m1(8701_9_10_IDVG).mdm`.
# They become *metadata*, values that describe a file, which the tree, the table and the plots can use.
function describe(filename)
    found = match(r"_w([\dp]+)u_l([\dp]+)u_", filename)
    width, length = parse.(Float64, replace.(found.captures, "p" => "."))
    return (; width, length, sweep=occursin("IDVG", filename) ? "gate" : "drain")
end

read_file(file) = (data=read_curves(file.filepath), metadata=describe(file.filename))

# ## Find the threshold voltage
#
# Once the transistor is on, the current grows along a nearly straight line. That line, drawn at the
# steepest point of the curve, reaches zero current near the threshold voltage. Half of the small
# drain voltage is subtracted, since the voltage along the channel is that much higher on average.
#
#     ID │            ╱ ·
#        │          ╱·
#        │        ╱·
#        │      ·╱
#        │  · · ╱
#        └─────┴──────── VG
#              threshold + VD / 2
function slope(x, y)
    inner = [(y[n+1] - y[n-1]) / (x[n+1] - x[n-1]) for n in 2:length(x)-1]
    return [NaN; inner; NaN]
end

function threshold(curve)
    steepest = argmax(n -> isnan(curve.slope[n]) ? -Inf : curve.slope[n], 1:nrow(curve))
    return curve.VG[steepest] - curve.ID[steepest] / curve.slope[steepest] - curve.VD[steepest] / 2
end

# The curve of `table` for one drain voltage, with the silicon below the transistor at 0 V.
curve_at(table, VD) = table[(table.VD.==VD).&(table.VB.==0), :]

# ## Define the project
#
# The project saves nothing, so each run starts in the same way.
project = define_project("Transistors"; sources=[joinpath(@__DIR__, "data")], config=ProjectConfig(save=false))

name(metadata) = "$(metadata[:length]) µm long, $(metadata[:width]) µm wide"
label_of_file(data, metadata) = "$(name(metadata)) ($(metadata[:sweep]))"

# `detect` says which files are of this kind. For each one, the workspace calls `read`, then `process`
# with what `read` gave, then `analyze` with what `process` gave. The values that `analyze` returns
# become metadata of the file. With `eager=true`, this happens for every file when the workspace
# opens; otherwise only once the user selects the file.
register_item!(project, :gate_sweep; eager=true,
    detect=file -> endswith(file.filename, "IDVG).mdm"),
    read=read_file,
    process=function (data, metadata)
        data.slope = similar(data.ID)
        for curve in groupby(data, [:VD, :VB])
            curve.slope .= slope(curve.VG, curve.ID)
        end
        return data
    end,
    analyze=(data, metadata) -> (; threshold=threshold(curve_at(data, 0.1))),
    label=label_of_file,
)

register_item!(project, :drain_sweep; eager=true,
    detect=file -> endswith(file.filename, "IDVD).mdm"),
    read=read_file,
    ## A wide transistor carries more current than a narrow one, so divide the largest current by the
    ## width to compare them, in µA for each µm.
    analyze=(data, metadata) -> (; current_per_width=1e6 * maximum(data.ID) / metadata[:width]),
    label=label_of_file,
)

# ## Draw the curves
#
# `register_plot!` adds a plot for one kind of file, written with Makie. `data` and `metadata` have
# one entry for each selected file. The current of a transistor that turns on grows more than
# a thousandfold, so its axis is logarithmic. The plot leaves out currents below 2 nA, where the
# instrument measures mostly noise.
register_plot!(project, :gate_sweep; label="Turning on",
    setup=(data, metadata) -> Figure(),
    draw=function (data, metadata, figure)
        axis = Axis(figure[1, 1]; xlabel="Gate voltage (V)", ylabel="Drain current / width (A/µm)", yscale=log10)
        for (n, (d, m)) in enumerate(zip(data, metadata))
            curve = curve_at(d, 0.1)
            current = [I > 2e-9 ? I / m[:width] : NaN for I in curve.ID]
            lines!(axis, curve.VG, current; color=Cycled(n), label=name(m))
            vlines!(axis, m[:threshold]; color=Cycled(n), linestyle=:dash)
        end
        isempty(data) || axislegend(axis; position=:rb)
    end)

register_plot!(project, :drain_sweep; label="Carrying current",
    setup=(data, metadata) -> Figure(),
    draw=function (data, metadata, figure)
        axis = Axis(figure[1, 1]; xlabel="Drain voltage (V)", ylabel="Drain current / width (µA/µm)")
        for (n, (d, m)) in enumerate(zip(data, metadata))
            ## One line for each gate voltage.
            for (k, curve) in enumerate(groupby(d[d.VB.==0, :], :VG))
                lines!(axis, curve.VD, 1e6 .* curve.ID ./ m[:width]; color=Cycled(n), label=k == 1 ? name(m) : nothing)
            end
        end
        isempty(data) || Legend(figure[2, 1], axis; tellwidth=false, tellheight=true)
    end)

# `@plot` of Grafico makes a plot from the names of columns and metadata. This one shows one point for
# each gate sweep.
thresholds = @plot mapping(:length => "Length of the channel (µm)", :threshold => "Threshold voltage (V)") begin
    visual(Scatter; markersize = 14)
    Axes(x = (; scale = log10, ticks = [0.15, 0.5, 2, 8, 25]))
end

# ## Open the window
workspace = open_workspace(project)
wait_workspace_idle!(workspace)
gate_sweeps = sort(filter(endswith("IDVG).mdm"), keys(workspace.items)))

# The tree lists the gate sweeps first, from the shortest channel to the longest. `"views/tree/output/selection"`
# is the address of the files selected in it, so the plot of the curves follows the tree. The table
# selects together with the tree, and its filter leaves out the folder `data`.
workspace.views["tree"] = TreeView(; sort="sweep DESC, length, width")
workspace["views/tree/state/selection"] = gate_sweeps[[1, end]]
workspace.views["curves"] = MakieView()
workspace["views/curves/input/items"] = "views/tree/output/selection"
workspace.views["thresholds"] = GraficoView(thresholds)
workspace["views/thresholds/input/items"] = item_address.(gate_sweeps)
workspace.views["metadata"] = MetadataTable(; filter="length > 0", sort="sweep DESC, length, width",
    order=["label", "length", "width", "threshold", "current_per_width"], widths=Dict("label" => 260.0),
    hidden=["id", "readiness", "groups", "tags", "filename", "sweep"])
workspace["views/metadata/state/selection"] = Address("views/tree/state/selection")

# The names that the windows show. The window of the curves shows the name of its plot.
workspace["views/tree/state/label"] = "Files"
workspace["views/thresholds/state/label"] = "Threshold voltage"
workspace["views/metadata/state/label"] = "Results"

# How the windows of DataBrowserLive, the desktop client, divide the screen. Each window has an id
# of its own, and `ratio` is the share of the first part of a split.
window(view) = (; id="w-$view", view)
split_screen(direction, ratio, first, second) = (; split=direction, ratio, first, second)
workspace["clients/DataBrowserLive/layout"] = split_screen("right", 0.28, window("tree"),
    split_screen("down", 0.62, split_screen("right", 0.5, window("curves"), window("thresholds")), window("metadata")))

browser = open_browser(workspace)
while !isinteractive() && isopen(browser)
    sleep(1)
end
