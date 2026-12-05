# EPLAN 2022 API 2.9 implementation notes

This package uses the official EPLAN Platform API 2.9 patterns:

- `ProjectManager.Paths.Templates` to enumerate configured template files.
- `ProjectManager.CreateProject(projectLinkFilePath, projectTemplateFilePath)` to create a new project from a template.
- `Page.Create(Project, DocumentType, PagePropertyList)` to create Circuit pages.
- `SymbolLibrary`, `Symbol`, `SymbolVariant.Initialize`, and `Function.Create(Page, SymbolVariant)` to create symbol-backed Function/SymbolReference objects.
- `Text.Create(Page, string, double)` and `Line.Create(Page, PointD, PointD)` for native text and graphical placements.
- `CommandLineInterpreter.Execute("save")` to call EPLAN's command interface for saving.
- `DynamicConnectionLine.Create(Page)` and `DynamicConnectionLine.SetGraphics(PointD, PointD)` to create EPLAN dynamic connection geometry, followed by `Generate.Connections(Project)` to regenerate native electrical connections.
- `Function.Pins` to enumerate logical function connection points; `Pin.Name` and `Pin.Designation` expose the pin designation data.
- `Pin.SymbolConnPoint` maps a logical `Pin` to the underlying graphical symbol connection point; its `Location` supplies the point used to draw the connection route.
- `Connection.StartPin` / `EndPin` and `StartSymbolConnPoint` / `EndSymbolConnPoint` to verify that the generated connection ends at the exact requested logical pins and their graphical mapping.
- `Function.CreateTransient(Project, SymbolVariant)` to inspect the installed function-pin mapping without placing a Function on a page.
- The read-only M3 pin catalog is embedded in the already-registered `EplanImageProjectCapabilities` action. A separate `IEplAction` is deliberately not used for pin diagnostics, avoiding a second action-registration dependency in EPLAN.
- `Function.Properties.FUNC_CONNECTIONDESIGNATION[index]` to persist each verified logical pin designation as an EPLAN Function property. The model uses a zero-based `Function.Pins` index and the Add-in maps it to the one-based property-list index `pinIndex + 1`, following the official Function API example.
- `Edit.Rotate(Placement[], PointD, double)` for supported quarter-turn rotation of logical symbol placements.

References:
- Create/open projects: https://www.eplan.help/en-us/infoportal/content/api/2022/CreateOpenProject.html
- `ProjectManager.CreateProject`: https://eplan.help/en-us/infoportal/content/api/2022/Eplan.EplApi.DataModelu~Eplan.EplApi.DataModel.ProjectManager~CreateProject.html
- `ProjectManager.Paths`: https://eplan.help/en-us/infoportal/content/api/2.9/Eplan.EplApi.DataModelu~Eplan.EplApi.DataModel.ProjectManager~Paths.html
- `Page.Create`: https://eplan.help/en-us/infoportal/content/api/2022/Eplan.EplApi.DataModelu~Eplan.EplApi.DataModel.Page~Create.html
- `Function.Create(Page, SymbolVariant)`: https://www.eplan.help/en-US/infoportal/content/api/2022/Eplan.EplApi.DataModelu~Eplan.EplApi.DataModel.Function~Create%28Page%2CSymbolVariant%29.html
- `CommandLineInterpreter.Execute(string)`: https://eplan.help/en-us/Infoportal/Content/api/2.9/Eplan.EplApi.AFu~Eplan.EplApi.ApplicationFramework.CommandLineInterpreter~Execute%28String%29.html
- `DynamicConnectionLine`: https://www.eplan.help/en-us/infoportal/content/api/2022/Eplan.EplApi.DataModelu~Eplan.EplApi.DataModel.DynamicConnectionLine.html
- `DynamicConnectionLine.Create(Page)`: https://www.eplan.help/en-us/Infoportal/Content/api/2022/Eplan.EplApi.DataModelu~Eplan.EplApi.DataModel.DynamicConnectionLine~Create%28Page%29.html
- `DynamicConnectionLine.SetGraphics`: https://www.eplan.help/en-US/infoportal/content/api/2.9/Eplan.EplApi.DataModelu~Eplan.EplApi.DataModel.DynamicConnectionLine~SetGraphics.html
- `Generate.Connections(Project)`: https://www.eplan.help/en-US/infoportal/content/api/2022/Eplan.EplApi.HEServicesu~Eplan.EplApi.HEServices.Generate~Connections.html
- `SymbolVariant.ConnectionPoints`: https://www.eplan.help/en-US/infoportal/content/api/2022/Eplan.EplApi.DataModelu~Eplan.EplApi.DataModel.MasterData.SymbolVariant~ConnectionPoints.html
- `Function.Pins`: https://www.eplan.help/en-us/Infoportal/Content/api/2022/Eplan.EplApi.DataModelu~Eplan.EplApi.DataModel.Function~Pins.html
- `Pin.SymbolConnPoint`: https://www.eplan.help/en-US/Infoportal/content/api/2022/Eplan.EplApi.DataModelu~Eplan.EplApi.DataModel.Pin.html
- `Function.CreateTransient(Project, SymbolVariant)`: https://www.eplan.help/en-us/Infoportal/Content/api/2022/Eplan.EplApi.DataModelu~Eplan.EplApi.DataModel.Function~CreateTransient%28Project%2CSymbolVariant%29.html
- `Connection.StartPin` / `EndPin`: https://www.eplan.help/en-US/infoportal/content/api/2022/Eplan.EplApi.DataModelu~Eplan.EplApi.DataModel.Connection.html
- `PinBase.Location`: https://www.eplan.help/en-US/infoportal/content/api/2022/Eplan.EplApi.DataModelu~Eplan.EplApi.DataModel.PinBase_members.html
- `Edit.Rotate`: https://www.eplan.help/en-us/Infoportal/Content/api/2.9/Eplan.EplApi.HEServicesu~Eplan.EplApi.HEServices.Edit~Rotate.html

Verified logical pin designations are written directly to `Function.Properties.FUNC_CONNECTIONDESIGNATION[pinIndex + 1]`; this stores terminal/function pin naming as native EPLAN Function data instead of detached text. Add-in validation checks the zero-based model index against the actual transient `Function.Pins` list before a build can start.

Native connection writing is now implemented in the Add-in source as a separate model pass. Each route is materialized as EPLAN `DynamicConnectionLine` segments, then the Add-in calls `Generate.Connections(Project)`. It verifies both Function endpoints, zero-based logical `Function.Pins` indexes, and each pin's `SymbolConnPoint` mapping before saving. The Add-in uses `Function.CreateTransient(Project, SymbolVariant)` to preflight the actual logical pins without placing objects in the current project. API-side and Add-in-side validators require explicit symbol IDs, zero-based logical pin indexes, `verified=true`, confidence >= 0.90, and safe waypoints. `graphicsLines` remain decorative and are never converted into electrical connections.

This is not yet a claim of runtime success on the target machine: the Add-in must still be compiled against the installed EPLAN 2022 DLLs and exercised in an actual EPLAN project. The documented classes and method signatures are from EPLAN's 2022 API reference.

The `GET /image-project/symbol-pins` Bridge route invokes the same `EplanImageProjectCapabilities` action and returns its embedded `symbolPinCatalog` object; it does not dispatch a second action. The `pinIndex` in this repository's model is the zero-based index into `Function.Pins`, not `Function.GraphicalConnectionPoints`. EPLAN distinguishes logical Function pins from graphical symbol connection points. `Pin.SymbolConnPoint` must be non-null for a routeable logical pin. The read-only M3 catalog reports both arrays and their mapping.

The API Add-in has not been compiled against the user's EPLAN installation in this Linux build environment. The one-button Windows launcher compiles it against the local EPLAN 2022 DLLs and verifies the capabilities action before the local API is started.

## Symbol library resolution for newly created projects

A template can create a valid EPLAN project without storing every symbol library that the model needs. Do not assume that a library readable in the currently active source project is automatically available in the newly created output project.

For API 2.9 / EPLAN 2022, the writer first tries `SymbolLibrary(Project, libraryName)` for a library stored in the target project. If that lookup fails, it opens a parameterless `SymbolLibrary` and calls `Initialize(libraryName)` to access the EPLAN system master-data pool. A lease keeps the library alive while symbol variants and Functions are created; it calls `Close()` only when the system-pool initialization indicates that the caller owns the open/close lifecycle.

This distinction is important because `Initialize(Project, String)` opens a project library, while `Initialize(String)` opens a library from the system master-data pool. The Add-in code now follows both paths and reports both lookup failures rather than silently assuming the template contains the library.

The automated source-contract tests cover the fallback path. They do not replace compilation against the installed EPLAN 2022 assemblies or a runtime test on the target workstation.
