# The function of the generated project that the benchmark edits while the workspace is open.
smooth(x) = [sum(@view x[max(1, i - WIDTH):min(end, i + WIDTH)]) / (min(length(x), i + WIDTH) - max(1, i - WIDTH) + 1) for i in eachindex(x)]
const WIDTH = 5
