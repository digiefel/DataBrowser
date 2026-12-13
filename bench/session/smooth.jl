# The function of the generated project that the benchmark edits while the workspace is open: it
# changes `weight`.
const WIDTH = 5
weight(n) = n
function smooth(x)
    result = similar(x)
    for i in eachindex(x)
        window = max(1, i - WIDTH):min(length(x), i + WIDTH)
        result[i] = sum(@view x[window]) / weight(length(window))
    end
    return result
end
