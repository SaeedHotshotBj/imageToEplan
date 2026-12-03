# EPLAN 2022 API 2.9 implementation notes

This package uses the official EPLAN Platform API 2.9 patterns:

- `ProjectManager.Paths.Templates` to enumerate configured template files.
- `ProjectManager.CreateProject(projectLinkFilePath, projectTemplateFilePath)` to create a new project from a template.
- `Page.Create(Project, DocumentType, PagePropertyList)` to create Circuit pages.
- `SymbolLibrary`, `Symbol`, `SymbolVariant.Initialize`, and `Function.Create(Page, SymbolVariant)` to create symbol-backed Function/SymbolReference objects.
- `Text.Create(Page, string, double)` and `Line.Create(Page, PointD, PointD)` for native text and graphical placements.
- `CommandLineInterpreter.Execute("save")` to call EPLAN's command interface for saving.

References:
- Create/open projects: https://www.eplan.help/en-us/infoportal/content/api/2022/CreateOpenProject.html
- `ProjectManager.CreateProject`: https://eplan.help/en-us/infoportal/content/api/2022/Eplan.EplApi.DataModelu~Eplan.EplApi.DataModel.ProjectManager~CreateProject.html
- `ProjectManager.Paths`: https://eplan.help/en-us/infoportal/content/api/2.9/Eplan.EplApi.DataModelu~Eplan.EplApi.DataModel.ProjectManager~Paths.html
- `Page.Create`: https://eplan.help/en-us/infoportal/content/api/2022/Eplan.EplApi.DataModelu~Eplan.EplApi.DataModel.Page~Create.html
- `Function.Create(Page, SymbolVariant)`: https://www.eplan.help/en-US/infoportal/content/api/2022/Eplan.EplApi.DataModelu~Eplan.EplApi.DataModel.Function~Create%28Page%2CSymbolVariant%29.html
- `CommandLineInterpreter.Execute(string)`: https://eplan.help/en-us/Infoportal/Content/api/2.9/Eplan.EplApi.AFu~Eplan.EplApi.ApplicationFramework.CommandLineInterpreter~Execute%28String%29.html

Important limitation: the writer currently does not create EPLAN `Connection` objects. EPLAN connection topology depends on correct symbol pins/connection points and must be implemented as a separately tested pass. The model validator blocks non-empty `connections` arrays for now.

The API Add-in has not been compiled against the user's EPLAN installation in this Linux build environment. The one-button Windows launcher compiles it against the local EPLAN 2022 DLLs and verifies the capabilities action before the local API is started.
