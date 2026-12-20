# ReTestItems runs the test items of every file named `*_tests.jl` in this folder. To run the items of
# one file, call `ReTestItems.runtests("lib/DataBrowserRecipes/test/recipes_tests.jl")`.
using ReTestItems, DataBrowserRecipes

runtests(DataBrowserRecipes)
