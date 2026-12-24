# The story "3D sketch tool". A person judges the tool, by using it and by comparing it with those of other attempts, so
# the checks here only find a tool that is broken. The first message is in the words of Davide, in `prompt.txt`. The second
# one gives the gallery something to show.
sketch_story(name; ending="", variant="As written above") = Story(; name, title="3D sketch tool", variant, project="empty",
    messages=[
        chomp(read(joinpath(@__DIR__, "prompt.txt"), String)) * ending,
        "Now draw something with it that shows what it can do, and leave it open. I'll look at it and try the tool.",
    ],
    checks=[
        "the page shows the view without an error" => shows_without_error,
        "the view is still there after reopening" => tool -> reopened(tool, "$(repr(tool.view)) in keys(DataBrowser.views(workspace))"),
    ])
sketch_story("sketch")
