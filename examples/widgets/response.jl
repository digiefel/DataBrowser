# The code of the example that runs while the window is open: a pulse, and how a filter answers to it.
using DataBrowser: DataBrowserAPI
using Makie

"""A voltage that stays on for `width` ms and rises to `height` volts."""
struct Pulse
    width::Float64
    height::Float64
end

# In the code, `Pulse(2, 0.8)` gets the widget `pulse`, which `mods/pulse.js` draws, and `:square` a list with the other shapes.
DataBrowserAPI.widget(::Type{Pulse}, width::Real, height::Real) = :pulse
DataBrowserAPI.choices(::Val{:shape}) = [:square => "⊓", :triangle => "∧", :halfsine => "∩"]

# The voltage of `pulse` at each of the times `t`.
function voltages(pulse, shape, t)
    part = t ./ pulse.width
    curve = shape === :square ? one.(t) : shape === :triangle ? 1 .- abs.(2 .* part .- 1) : sin.(π .* part)
    return ifelse.(0 .<= part .<= 1, pulse.height .* curve, 0.0)
end

# The output of a filter that follows its input within the time `τ`.
function answer(input, τ, step)
    output = zero(input)
    for n in 2:length(input)
        output[n] = output[n-1] + (input[n] - output[n-1]) * step / τ
    end
    return output
end

function draw_response(data, metadata, figure)
    pulse = Pulse(2, 0.8)
    shape = :square
    t = 0:0.01:8
    input = voltages(pulse, shape, t)

    axis = Axis(figure[1, 1]; xlabel="Time (ms)", ylabel="Voltage (V)", limits=(0, 8, 0, 1.5))
    band!(axis, t, zero(input), input; color=(:gray, 0.3), label="input")
    for τ in data
        lines!(axis, t, answer(input, τ, step(t)); linewidth=3, label="$τ ms")
    end
    axislegend(axis)
end
