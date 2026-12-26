# Copyright and license of DataBrowser

Copyright (C) 2026 Davide Lombardo

DataBrowser is free software: you can redistribute it and/or modify it under the terms of version 3
of the GNU Affero General Public License, as published by the Free Software Foundation, together with
the additional permission below.

DataBrowser is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even
the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU Affero
General Public License for more details. Its text is in the file [LICENSE](LICENSE).

SPDX-License-Identifier: AGPL-3.0-only

## Additional permission for projects

This is an additional permission under section 7 of the GNU Affero General Public License,
version 3 ("AGPLv3").

**Definitions.** The "Program" is DataBrowser, with or without changes. A "Project" is a package, script or client extension that

1. tells the Program how to find, read, process, organize, plot or show data, or opens and controls
   workspaces of the Program for that purpose,
2. uses the Program only through its public interfaces, which are the documented functions, types and
   macros of its Julia packages and the documented interface between a workspace and its clients, and
3. is not otherwise based on the Program.

Code that the Program's macros generate in a Project, and code copied from the folder `examples` or
from the examples in the documentation of the Program, count as part of the Project.

A work that offers the Program's own features, such as its item tree, background processing, storage
or windows, as a product or as part of a product under another license is not a Project.

**Permission.** You may convey a Project under terms of your choice, even if AGPLv3 would otherwise
require the Project to be licensed under AGPLv3 because it uses the Program, is combined with it, or
is conveyed together with it. If users interact with the Project remotely through a network,
section 13 of AGPLv3 does not require you to offer them the source of the Project.

**Limits.** This permission covers only the Project. If you convey the Program, alone, together with
a Project or combined with it in one file, AGPLv3 applies to the Program in full, including the
requirement to provide its source. Changes to the Program are part of the Program.

If you change the Program, you may extend this permission to your version, but you don't have to. If
you don't, delete this permission from your version.

## Parts with a license of their own

The license above does not cover these folders, which hold copies of packages with their own
repositories:

| Folder | Package | License |
|---|---|---|
| `lib/WgpuMakie` | [WgpuMakie](https://github.com/digiefel/WgpuMakie) | [MIT](https://github.com/digiefel/WgpuMakie/blob/main/LICENSE) |
| `lib/Grafico` | [Grafico](https://github.com/digiefel/Grafico) | [MIT](https://github.com/digiefel/Grafico/blob/main/LICENSE), and [MIT](lib/Grafico/LICENSE.AlgebraOfGraphics) for the code from AlgebraOfGraphics |
