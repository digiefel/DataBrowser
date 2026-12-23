# A small project for the benchmark of agents: the resistance of samples against temperature, one CSV file for
# each sample.
using DataBrowser, CSV, DataFrames
using DataBrowser.WgpuMakie

read_sample(file) = (data=DataFrame(CSV.File(file.filepath; comment="#")), metadata=(; sample=first(splitext(file.filename))))

function resistance(table, metadata)
    return DataFrame(T=table.temperature_K, R=table.voltage_V ./ table.current_A)
end

project = define_project("Samples"; sources=[joinpath(@__DIR__, "samples")])
register_item!(project, :sample; detect=file -> endswith(file.filename, ".csv"),
    read=read_sample, process=resistance, label=(data, metadata) -> metadata[:sample])
register_plot!(project, :sample; label="R(T)",
    setup=(data, metadata) -> Figure(),
    draw=function (data, metadata, figure)
        axis = Axis(figure[1, 1]; xlabel="T (K)", ylabel="R (Ω)")
        foreach((d, m) -> lines!(axis, d.T, d.R; label=m[:sample]), data, metadata)
    end)
