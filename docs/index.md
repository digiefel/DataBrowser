# DataBrowser

DataBrowser is a Julia environment for scientific data. It reads data from files, databases,
instruments and other sources, processes it with your Julia code, and keeps the results.

You describe your data once, in a Julia project: how to read it, which measurements it contains and
how to process each of them. DataBrowser reads all of the data, processes what you select,
keeps the results between sessions, and updates them when the data changes.

From a script or the REPL you open the project, select measurements, and plot them. You also
declare views of the project in Julia, such as a tree of its items, a table and a plot, and the
desktop application DataBrowserLive shows them in windows.

## This documentation

- [Views](views.md) explains how to declare views, add them to a workspace, link them, and show
  them in DataBrowserLive.
- [The runtime interface](runtime-interface.md) describes the protocol between a workspace and the
  programs that show its views, and how to draw a new kind of view.
- [Architecture](ARCHITECTURE.md) describes how the packages work together.
- [Code map](codemap.md) shows the types of every package, made from the code.
- [API](api.md) describes the public functions and types.
- [Development setup](development.md) builds the parts of DataBrowser that are not Julia code from
  a checkout of the repository, and makes Julia use them.
- The remaining pages show the Julia files of the repository, one file per page: its comments as
  text, and its code.

## License

DataBrowser is free software under version 3 of the GNU Affero General Public License. Whoever
distributes DataBrowser, or lets others use a changed version over a network, has to give them its
source code under the same license. Your own projects can have any license, also a closed one:
[COPYRIGHT.md](https://github.com/digiefel/DataBrowser/blob/main/COPYRIGHT.md) has the exact terms.
