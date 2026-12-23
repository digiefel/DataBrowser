# DataBrowser for agents

DataBrowser shows data and the results of computations in *views*, such as a tree of items, a table or
a plot. A project is Julia code: it says where the data comes from, how to read it into *items*, how to process them and
how to draw them. One Julia process runs that code, holds the open workspace, and keeps running between your commands.

You run Julia code in that process with `curl`, from a terminal of DataBrowser. The variable `DATABROWSER_URL` holds the
address. The address changes when DataBrowser restarts, and it gives full access to the process, so don't
write it into a file or a message.

## Run code

```sh
curl -s "$DATABROWSER_URL/repl/agent" --data-binary @- <<'END'
x = [1, 2, 3]
println("sum: ", sum(x))
x .^ 2
END
```

The answer is the text that a Julia REPL would show: what the code prints, then the value of its last line, or
the error. Quote `'END'`, so that the shell leaves `$` and `\` alone. For one short line, `--data-raw 'sum(x)'` also works.

`agent` is a REPL, which starts when you first send it code. The user can open it in a window, where your code and its
results appear, and can type there too. Every REPL evaluates in `Main`, so you and the user have the same variables. A variable
that you assign replaces the one of the user with that name: choose new names.

| Command | Answer |
| --- | --- |
| `curl -s "$DATABROWSER_URL/repl/agent?wait=10" --data-binary …` | waits 10 seconds for the code instead of 60; the code runs on |
| `curl -s "$DATABROWSER_URL/repl/agent/wait"` | the result of code that still ran |
| `curl -s -X POST "$DATABROWSER_URL/repl/agent/stop"` | stops the code once it next waits or prints; a pure computation runs to its end |
| `curl -s "$DATABROWSER_URL/repl/<REPL id>?lines=100"` | the last lines that the window of a REPL shows, also of one where the user works |
| `curl -s "$DATABROWSER_URL"` | this guide, with the REPLs that run now |

## Look things up

The documentation of every function is in Julia. Send `?` and a name as the code, such as `?visualize!`, and read it before you use a
function for the first time. `names(DataBrowser)` lists the functions of DataBrowser.

```julia
items(workspace)                 # the id of every item
item = workspace["<item id>"]    # one item
data(item)                       # its data, any Julia value
query(workspace, "SELECT * FROM items LIMIT 5")   # the metadata of the items, with SQL
workspace_status(workspace).errors                # why items failed
views(workspace)                 # the views by their id
visualize!(workspace, MetadataTable(); id="<view id>")   # add a view; the types of views end in View or Table
```

The names for plots, such as `Figure`, `Axis` and `lines!`, are those of Makie, and come with `using DataBrowser.WgpuMakie`.

## Change the project

The code of the project is in files of its folder, and what should stay belongs there: code that you send to a REPL is gone
when Julia ends. After you save a changed function in a file, DataBrowser loads it and computes again what the change affects.
A new call such as `register_plot!(project, …)` does not run by itself: write it into the file, and also send it to the
REPL. Then check the result, for example with `data(workspace["<item id>"])`.
