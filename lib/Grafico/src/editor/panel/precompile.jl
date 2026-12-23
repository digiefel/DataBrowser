# Use each kind of control once, so that Julia compiles this code when it precompiles Grafico.
function click_through!(panel::PlotEditor)
    show!(state = panel.state) = update!(panel, state)
    events = Makie.events(panel.page.area.scene)
    function click_all!()
        for block in blocks(panel)
            block isa Union{Dropdown, Field, ColorButton} || continue
            box = block.layoutobservables.computedbbox[]
            events.mouseposition[] = Tuple(Float64.(minimum(box) .+ widths(box) ./ 2))
            for action in (Mouse.press, Mouse.release), _ in 1:(block isa Field ? 1 : 2)
                events.mousebutton[] = Makie.MouseButtonEvent(Mouse.left, action)
            end
        end
    end
    click_all!()
    (; open_item) = panel
    push!(panel.typed, Visual(open_item.id, "markersize"), Visual(open_item.id, "color"))
    show!()
    empty!(panel.typed)
    show!()
    for layer in panel.state["layers"]
        panel.open_item = LayerItem(layer["id"])
        show!()
    end
    show!(merge(panel.state, Dict("columns" => [], "error" => nothing)))
    panel.open_item = open_item
    show!()
    scroll!(panel.page.area, 40)
    ## Every tab, for a Grafico plot and then for any other figure.
    for state in (panel.state, merge(panel.state, Dict("has_grafico" => false))), tab in available_tabs(state)
        panel.tab = tab
        show!(state)
    end
    return
end
