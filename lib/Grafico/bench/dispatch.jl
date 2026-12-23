# Where Grafico's own code calls functions whose types Julia knows only at run time.
#
#     julia --project=bench bench/dispatch.jl
#
# Code that Julia can compile ahead of time, as `juliac --trim` does, has none of these: each call
# goes to a method chosen when the code compiles. JET's `@report_opt` lists the calls of Grafico's
# methods that are not, while Grafico builds the `spec` of a scatter: run-time dispatch, and calls
# that Julia could not compile ahead because their types are not known. The script counts them by
# file and by function, and prints the first lines of the report.

using Grafico, JET
using Makie: Scatter

rows = [(x = x, y = 2x + offset, chip = chip) for (chip, offset) in (("A", 1.0), ("B", 3.0)) for x in (1.0, 2.0, 3.0)]
plot = data(rows) * mapping(:x, :y; color = binned(:chip)) * visual(Scatter)

result = @report_opt target_modules = (Grafico,) spec(plot)
reports = JET.get_reports(result)

# The Grafico line where each report happens: the last frame of its trace.
place(report) = let frame = last(report.vst)
    "$(frame.linfo.def.name)  $(relpath(string(frame.file), pkgdir(Grafico))):$(frame.line)"
end
by_file = Dict{String,Int}()
by_function = Dict{String,Int}()
for report in reports
    frame = last(report.vst)
    file = relpath(string(frame.file), pkgdir(Grafico))
    by_file[file] = get(by_file, file, 0) + 1
    name = "$(frame.linfo.def.name)  $file"
    by_function[name] = get(by_function, name, 0) + 1
end
println(length(reports), " calls that Julia can not compile ahead of time")
println("\nBy file:")
for (file, n) in sort!(collect(by_file); by = last, rev = true)
    println("  ", rpad(n, 6), file)
end
println("\nBy function, the 40 with most:")
for (name, n) in first(sort!(collect(by_function); by = last, rev = true), 40)
    println("  ", rpad(n, 6), name)
end
