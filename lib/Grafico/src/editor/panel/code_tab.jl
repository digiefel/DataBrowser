# The Code tab: the code of a Grafico plot, with all the edits.

struct CodeTab <: Tab end
title(::CodeTab) = "Code"
icon(::CodeTab) = CODE_ICON

function lines(panel, ::CodeTab)
    (; include_imports, include_figure) = panel.editor
    code = panel.state["code"]
    setting(key) = CodeSetting(include_imports, include_figure, key)
    return Any[
        Actions(:code, ["copy" => CopyText(code)]),
        property_line(panel, Titled(setting(:imports), "using"), YES_NO, string(include_imports)),
        property_line(panel, Titled(setting(:figure), "Figure(plot)"), YES_NO, string(include_figure)),
        Rule(),
        CodeText(code),
    ]
end

"The tabs that have something to show for the figure."
available_tabs(state) = [PlotTab(); AnnotationsTab(); isempty(state["code"]) ? [] : CodeTab()]
