"""
The plot editor made of Makie blocks, which any backend of Makie draws. [`plot_editor`](@ref) makes its
panel. The panel shows the state of the figure's [`FigureEditor`](@ref Grafico.FigureEditor), and sends it
the edits:

```text
┌───────────────────────────────┐  state: Dict("layers" => [Dict("id" => 1,       ┌──────────────┐
│ FigureEditor                  │  "plottype_expr" => "Scatter", …)], …)          │ PlotEditor   │
│ editor.state ─────────────────┼────────────────────────────────────────────────▶│ update!      │
│                               │  command: Dict("cmd" => "set_visual",           │              │
│ editor(command) ◀─────────────┼─────────────────────────────────────────────────┤ send!        │
└───────────────────────────────┘  "layer_id" => 1, "key" => "alpha", …)          └──────────────┘
```

| file | what it holds |
|---|---|
| `window.jl` | what the panel asks of the window of a figure |
| `scroll_area.jl` | the area whose contents the user scrolls |
| `letters.jl` | letters that Julia draws when it precompiles Grafico |
| `blocks.jl`, `dropdown.jl`, `field.jl`, `selectable_text.jl`, `color_picker.jl`, `icons.jl` | the blocks that Makie lacks, and the drawings of the buttons |
| `settings.jl` | what the user can set, and the command for each setting |
| `panel.jl` | the panel: its lines and its bar |
| `controls.jl`, `lines.jl` | the controls of a setting, and the kinds of lines |
| `plot_tab.jl`, `annotations_tab.jl`, … | what each tab shows |
| `sections.jl`, `point.jl` | the parts of the Plot tab below the layers and above the mapping |
"""
module EditorPanel

using Colors
using GeometryBasics
using InteractiveUtils: clipboard
using LinearAlgebra: normalize
using Makie
using Makie: Fixed, Keyboard, Mouse, Outside, campixel!, make_block_docstring
using Makie.Observables
using ..Grafico: Grafico
using ..FigureEditing: FigureEditing, FigureEditor, _active_gridlayout, _numbers, add_waiting!, error_text, evaluate_attribute, read_state, run_waiting!, written_value

export plot_editor

include("window.jl")
include("scroll_area.jl")
include("blocks.jl")
include("dropdown.jl")
include("letters.jl")
include("field.jl")
include("selectable_text.jl")
include("color_picker.jl")
include("icons.jl")
include("settings.jl")
include("panel.jl")
include("controls.jl")
include("lines.jl")
include("point.jl")
include("plot_tab.jl")
include("sections.jl")
include("annotations_tab.jl")
include("code_tab.jl")
include("precompile.jl")

end
