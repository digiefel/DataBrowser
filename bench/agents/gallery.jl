# The gallery: the tools that agents made, one folder each in `gallery`, and a page with their pictures.
#
#     gallery/<date>-<story>-<model>/
#     ├── report.json     the results, the cost, and under `judgement` what a person thinks of the tool
#     ├── view.png        what the tool showed after the last message
#     ├── transcript.md   what the user and the agent said, and what the agent sent to DataBrowser
#     └── project/        the code
import Base64, JSON

const GALLERY = joinpath(@__DIR__, "gallery")

# Copy the attempt in `folder` into the gallery. The catalog stays behind, since DataBrowser makes it again.
function keep(folder)
    report = JSON.parsefile(joinpath(folder, "report.json"))
    date = replace(first(report["date"], 16), r"[-:]" => "", "T" => "-")
    kept = mkpath(joinpath(GALLERY, "$date-$(report["story"])-$(report["model"])"))
    foreach(file -> cp(joinpath(folder, file), joinpath(kept, file); force=true), ["report.json", "view.png", "transcript.md"])
    code = mkpath(joinpath(kept, "project"))
    for file in readdir(joinpath(folder, "project"))
        startswith(file, "catalog.") || startswith(file, ".") || cp(joinpath(folder, "project", file), joinpath(code, file); force=true)
    end
    return kept
end

escaped(text) = replace(string(text), "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", "\"" => "&quot;")

# One tool on the page.
function card(folder, story)
    report = JSON.parsefile(joinpath(folder, "report.json"))
    checks = report["checks"]
    failed = [check["name"] for check in checks if !check["passed"]]
    took = ["$(round(Int, report["done"] / 60)) minutes"]
    get(report, "dollars", nothing) === nothing || push!(took, "\$$(round(report["dollars"]; digits=2))")
    get(report, "tokens", nothing) === nothing || push!(took, "$(round(Int, report["tokens"] / 1000)),000 tokens")
    return """
        <article>
          <img src="data:image/png;base64,$(Base64.base64encode(read(joinpath(folder, "view.png"))))" alt="The tool, as the agent left it">
          <h3>$(escaped(isempty(story.variant) ? "As written above" : story.variant))</h3>
          <p>$(escaped(uppercasefirst(report["model"]))), $(first(report["date"], 10)), DataBrowser $(escaped(report["commit"])). It took $(join(took, " and ")).</p>
          <p>$(isempty(failed) ? "The automatic checks pass." : "$(length(checks) - length(failed)) of $(length(checks)) automatic checks pass. The failed check: $(escaped(join(failed, "; "))).")</p>
          <p class="judgement">$(escaped(get(report, "judgement", "Not judged yet.")))</p>
        </article>
        """
end

const PAGE_START = """
    <!doctype html>
    <html lang="en">
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Tools made by agents in DataBrowser</title>
    <meta name="claude:search" content="Gallery of small applications that coding agents wrote in DataBrowser from one request, with a picture of each, how long it took and what a person thinks of it. Results of a benchmark of agents.">
    <style>
      :root { color-scheme: light dark; --text: light-dark(#1b1d21, #e8e9ec); --soft: light-dark(#5b606b, #a2a7b3); --line: light-dark(#d9dce2, #363a43); --back: light-dark(#fff, #16181c); }
      :root[data-theme=light] { color-scheme: light; }
      :root[data-theme=dark] { color-scheme: dark; }
      body { margin: 0 auto; max-width: 1200px; padding: 32px 20px 64px; font: 15px/1.5 Inter, system-ui, sans-serif; color: var(--text); background: var(--back); }
      h1 { font-size: 26px; margin: 0 0 4px; }
      h2 { font-size: 19px; margin: 40px 0 4px; }
      h3 { font-size: 15px; margin: 10px 0 0; }
      p { margin: 0; max-width: 75ch; }
      article p, .lead { color: var(--soft); }
      article .judgement { color: var(--text); }
      blockquote { margin: 8px 0 16px; max-width: 75ch; padding-left: 12px; border-left: 2px solid var(--line); color: var(--soft); }
      section { display: grid; grid-template-columns: repeat(auto-fill, minmax(min(100%, 480px), 1fr)); gap: 28px; }
      img { width: 100%; border: 1px solid var(--line); display: block; }
    </style>
    <h1>Tools made by agents in DataBrowser</h1>
    <p class="lead">Each picture shows a tool that an agent wrote from the request above it, as the agent left it.</p>
    """

# Write the page with every tool of the gallery to `path`, the newest first below each story.
function write_gallery(path)
    folders = filter(isdir, readdir(GALLERY; join=true))
    ## The newest first, each with its story.
    tools = [folder => read_story(JSON.parsefile(joinpath(folder, "report.json"))["story"]) for folder in reverse(folders)]
    open(path, "w") do io
        print(io, PAGE_START)
        for title in unique(story.title for (_, story) in tools)
            own = sort(filter(((_, story),) -> story.title == title, tools); by=((_, story),) -> story.name, alg=MergeSort)
            println(io, "<h2>", escaped(title), "</h2>\n<blockquote>", escaped(first(last(own[1]).messages)), "</blockquote>\n<section>")
            foreach(((folder, story),) -> print(io, card(folder, story)), own)
            println(io, "</section>")
        end
        println(io, "</html>")
    end
    return path
end
