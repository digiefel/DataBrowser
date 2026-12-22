# ReTestItems runs the test items of every file named `*_tests.jl` in this folder. The packages in
# `lib` have tests of their own.
using ReTestItems, DataBrowser

runtests(@__DIR__)
