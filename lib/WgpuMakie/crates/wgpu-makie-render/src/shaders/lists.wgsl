// Turn the bits that `cs_test` of cull.wgsl leaves into two lists of pieces for the graphics card: those that
// are visible, to draw first in the next frame, and those that are missing in this frame. The pieces keep
// their order, because of two at the same depth the later one is on top.

@group(0) @binding(0) var<storage, read> visible: array<u32>;
@group(0) @binding(1) var<storage, read> missing: array<u32>;
// For each group of 1024 pieces, how many of them go into each list, and then where they begin there.
@group(0) @binding(2) var<storage, read_write> counts: array<vec2<u32>>;
@group(0) @binding(3) var<storage, read_write> visible_list: array<u32>;
@group(0) @binding(4) var<storage, read_write> missing_list: array<u32>;
// The arguments of the draw call for each list, five numbers each. The second is the number of pieces.
@group(0) @binding(5) var<storage, read_write> draws: array<u32, 10>;

@compute @workgroup_size(1)
fn cs_places() {
    var sum = vec2<u32>(0u);
    for (var group = 0u; group < arrayLength(&counts); group++) {
        let count = counts[group];
        counts[group] = sum;
        sum += count;
    }
    draws[1] = sum.x;
    draws[6] = sum.y;
}

@compute @workgroup_size(32)
fn cs_lists(@builtin(workgroup_id) group: vec3<u32>, @builtin(local_invocation_index) local: u32) {
    let first = group.x * 32u;
    let word = first + local;
    if (word >= arrayLength(&visible)) {
        return;
    }
    var at = counts[group.x];
    for (var before = first; before < word; before++) {
        at += vec2<u32>(countOneBits(visible[before]), countOneBits(missing[before]));
    }
    for (var bits = visible[word]; bits != 0u; bits &= bits - 1u) {
        visible_list[at.x] = word * 32u + firstTrailingBit(bits);
        at.x++;
    }
    for (var bits = missing[word]; bits != 0u; bits &= bits - 1u) {
        missing_list[at.y] = word * 32u + firstTrailingBit(bits);
        at.y++;
    }
}
