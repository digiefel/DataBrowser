# Puts the solution into the project, as an agent would. The benchmark runs it in the folder of the project.
cat > /dev/null    # the message of the user
[ -f field.jl ] && exit
solution="$1"
cp "$solution/field.jl" "$solution/handover.jl" .
cp -R "$solution/mods" .
printf 'include("field.jl")\n' >> project.jl
curl -s "$DATABROWSER_URL/repl/agent" --data-binary @- <<'END'
include("field.jl")
visualize!(workspace, FieldView(); id="field")
END
