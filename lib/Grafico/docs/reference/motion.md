# Motion, Morphing & Derived Animations

Motion specifications target ordinary Makie `Observable`s, whole figures returned by
`Figure(plot)`, or plot-valued `Observable` children in a composition. Compile a motion once with
[`Grafico.plan`](@ref), play it in the open window with [`display`](@ref Base.display(::Timeline)), and scrub directly to any timestamp with [`Grafico.seek!`](@ref).

## Clip & Composition Primitives

```@docs
Motion
to
along
hold
sequence
together
stagger
retime
```

## Planning & Playback (`public` API)

```@docs
Grafico.plan
Timeline
Base.push!(::Timeline, ::Motion)
Base.display(::Timeline)
Grafico.seek!
Grafico.duration
Grafico.previous_step
Grafico.next_step
```
