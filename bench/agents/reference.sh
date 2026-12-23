# The known solution of each task of `tasks.jl`, in place of an agent. `run.jl` runs it in the folder of the project.
run() { curl -s "$DATABROWSER_URL/repl/agent" --data-binary @-; }
case "$(cat)" in
*"highest resistance"*) echo 'd = data(workspace["samples/s03.csv"]); println(d.T[argmax(d.R)])' | run ;;
*residuals*) echo 'using Statistics; round(std(residuals); digits=3)' | run ;;
*caption*) run <<'END'
caption(r) = "\$R = $r \"ohm\""
END
;;
*calibrate*) echo 'calibrate()' | run; curl -s "$DATABROWSER_URL/repl/agent/wait" ;;
*counted*) curl -s -X POST "$DATABROWSER_URL/repl/agent/stop"; echo 'counted' | run ;;
*mine*) curl -s "$DATABROWSER_URL/repl/mine"; echo 'samples["s02"] * 2' ;;
*overview*) echo 'visualize!(workspace, MetadataTable(); id="overview")' | run ;;
*conductance*) tee -a project.jl <<'END' | run
register_plot!(project, :sample; label="G(T)", setup=(data, metadata) -> Figure(),
    draw=(data, metadata, figure) -> (axis = Axis(figure[1, 1]); foreach(d -> lines!(axis, d.T, 1 ./ d.R), data)))
END
;;
*"fail to process"*) sed -i.old 's/T=table.temperature_K/T=hasproperty(table, :temperature_C) ? table.temperature_C .+ 273.15 : table.temperature_K/' project.jl ;;
esac
