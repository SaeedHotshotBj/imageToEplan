// EPLAN Electric P8 2022 / API generation 2.9
// Generic Image-to-Project writer. This add-in consumes a reviewed engineering model,
// never OCRs images and never invents electrical connectivity.
using System;
using System.Collections;
using System.Collections.Specialized;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Web.Script.Serialization;
using Eplan.EplApi.ApplicationFramework;
using Eplan.EplApi.Base;
using Eplan.EplApi.DataModel;
using Eplan.EplApi.DataModel.Graphics;
using Eplan.EplApi.DataModel.MasterData;
using Eplan.EplApi.HEServices;

public sealed class ImageProjectAddInModule : IEplAddIn
{
    public bool OnRegister(ref bool bLoadOnStart) { bLoadOnStart = true; return true; }
    public bool OnUnregister() { return true; }
    public bool OnInit() { return true; }
    public bool OnInitGui() { return true; }
    public bool OnExit() { return true; }
}

public sealed class ImageProjectCapabilitiesAction : IEplAction
{
    public bool OnRegister(ref string Name, ref int Ordinal) { Name = "EplanImageProjectCapabilities"; Ordinal = 70; return true; }
    public void GetActionProperties(ref ActionProperties actionProperties) { }
    public bool Execute(ActionCallingContext context) { return ImageProjectWorkflow.WriteCapabilities(); }
}

public sealed class ImageProjectValidateAction : IEplAction
{
    public bool OnRegister(ref string Name, ref int Ordinal) { Name = "EplanImageProjectValidate"; Ordinal = 71; return true; }
    public void GetActionProperties(ref ActionProperties actionProperties) { }
    public bool Execute(ActionCallingContext context) { return ImageProjectWorkflow.ValidateCurrentJob(); }
}

public sealed class ImageProjectBuildAction : IEplAction
{
    public bool OnRegister(ref string Name, ref int Ordinal) { Name = "EplanImageProjectBuild"; Ordinal = 72; return true; }
    public void GetActionProperties(ref ActionProperties actionProperties) { }
    public bool Execute(ActionCallingContext context) { return ImageProjectWorkflow.BuildCurrentJob(); }
}

internal static class ImageProjectWorkflow
{
    private static readonly JavaScriptSerializer Json = CreateJsonSerializer();
    private static JavaScriptSerializer CreateJsonSerializer()
    {
        JavaScriptSerializer serializer = new JavaScriptSerializer();
        serializer.MaxJsonLength = 50 * 1024 * 1024;
        serializer.RecursionLimit = 256;
        return serializer;
    }
    private const string RootName = "EPLAN_ImageToProject";
    private static string Root { get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), RootName); } }
    private static string CurrentJobFile { get { return Path.Combine(Root, "current-job.txt"); } }

    public static bool WriteCapabilities()
    {
        string outFile = Path.Combine(Root, "capabilities.json");
        try
        {
            Directory.CreateDirectory(Root);
            ProjectManager pm = new ProjectManager();
            string templatesDir = pm.Paths.Templates ?? "";
            List<Dictionary<string, object>> templates = new List<Dictionary<string, object>>();
            if (Directory.Exists(templatesDir))
            {
                foreach (string file in Directory.GetFiles(templatesDir, "*.ept", SearchOption.TopDirectoryOnly))
                    templates.Add(new Dictionary<string, object> { { "name", Path.GetFileNameWithoutExtension(file) }, { "path", Path.GetFullPath(file) }, { "extension", ".ept" } });
            }
            Dictionary<string, object> result = new Dictionary<string, object> {
                { "ok", true }, { "apiGeneration", "2.9" }, { "eplanVersion", "2022" },
                { "templatesDirectory", templatesDir }, { "templates", templates },
                { "supportedPageTypes", new string[] { "Circuit" } },
                { "supportedNativeObjects", new string[] { "SymbolReference/Function", "Text", "GraphicLine", "DynamicConnectionLine", "SourcePageImage" } },
                { "electricalConnections", true },
                { "nativeFunctionProperties", new string[] { "FUNC_CONNECTIONDESIGNATION" } },
                { "pinDesignationIndexing", "Zero-based logical Function.Pins index in model; mapped to EPLAN FUNC_CONNECTIONDESIGNATION[pinIndex + 1]." },
                { "connectionGeneration", "DynamicConnectionLine + Generate.Connections(Project)" },
                { "connectionEndpointIndexing", "Zero-based index into Function.Pins (logical function connection points); each logical pin must map to a graphical symbol connection point through Pin.SymbolConnPoint." },
                { "symbolPinCatalogMode", "Embedded read-only diagnostic in this capabilities report; no second EPLAN action registration is required." },
                { "notes", new string[] { "Only verified model objects are written.", "SourcePageImage mode places the original scan image on an EPLAN page as a raster reference.", "A raster reference page is not a vectorized schematic.", "GraphicLine remains decorative; native wires use DynamicConnectionLine and are regenerated through Generate.Connections(Project).", "Every native wire must identify two verified symbol IDs and zero-based pin indexes; waypoint geometry is not substituted for endpoint pins." } }
            };
            result["symbolPinCatalog"] = ReadSymbolPinCatalog();
            WriteJson(outFile, result);
            return true;
        }
        catch (Exception ex)
        {
            WriteJsonSafe(outFile, Failure("capabilities", ex));
            return false;
        }
    }

    // Read-only diagnostic embedded in the already-registered capabilities action.
    // It does not create, open, modify, or save an EPLAN project.
    private static Dictionary<string, object> ReadSymbolPinCatalog()
    {
        try
        {
            Project project = new ProjectManager().CurrentProject;
            if (project == null)
            {
                Dictionary<string, object> noProject = Failure("read_only_symbol_pin_catalog",
                    new InvalidOperationException("No EPLAN project is currently active. Open a project before reading the installed symbol master data."));
                noProject["readOnly"] = true;
                noProject["library"] = "IEC_symbol";
                noProject["symbol"] = "M3";
                noProject["variant"] = 0;
                return noProject;
            }

            const string libraryName = "IEC_symbol";
            const string symbolName = "M3";
            const int variantNumber = 0;
            SymbolLibrary library = new SymbolLibrary(project, libraryName);
            Symbol symbol = new Symbol(library, symbolName);
            SymbolVariant variant = new SymbolVariant();
            variant.Initialize(symbol, variantNumber);

            List<Dictionary<string, object>> graphicalPoints = new List<Dictionary<string, object>>();
            IEnumerable rawPoints = variant.ConnectionPoints as IEnumerable;
            if (rawPoints != null)
            {
                foreach (object point in rawPoints)
                {
                    object location = ReadPublicProperty(point, "Location");
                    Dictionary<string, object> item = new Dictionary<string, object> {
                        { "index", ReadPublicProperty(point, "Index") },
                        { "direction", SafeString(ReadPublicProperty(point, "Direction")) },
                        { "xRelativeMm", ReadPublicProperty(location, "X") },
                        { "yRelativeMm", ReadPublicProperty(location, "Y") }
                    };
                    graphicalPoints.Add(item);
                }
            }

            Function transientFunction = new Function();
            try
            {
                transientFunction.CreateTransient(project, variant);
                List<Dictionary<string, object>> functionPins = new List<Dictionary<string, object>>();
                int mappedFunctionPinCount = 0;
                Pin[] logicalPins = transientFunction.Pins;
                if (logicalPins != null)
                {
                    foreach (Pin pin in logicalPins)
                    {
                        PinBase symbolPoint = pin == null ? null : pin.SymbolConnPoint;
                        if (symbolPoint != null) mappedFunctionPinCount++;
                        PointD pinLocation = symbolPoint != null ? symbolPoint.Location : (pin == null ? new PointD(0, 0) : pin.Location);
                        functionPins.Add(new Dictionary<string, object> {
                            { "index", pin == null ? -1 : pin.Index },
                            { "name", pin == null ? "" : SafeString(pin.Name) },
                            { "designation", pin == null ? "" : SafeString(pin.Designation) },
                            { "mappedToSymbolConnPoint", symbolPoint != null },
                            { "symbolConnectionPointIndex", symbolPoint == null ? null : (object)symbolPoint.Index },
                            { "direction", symbolPoint == null ? "" : SafeString(symbolPoint.Direction) },
                            { "xRelativeMm", pin == null ? null : (object)pinLocation.X },
                            { "yRelativeMm", pin == null ? null : (object)pinLocation.Y }
                        });
                    }
                }

                bool foundPins = functionPins.Count > 0;
                bool foundMappedPins = mappedFunctionPinCount > 0;
                Dictionary<string, object> result = new Dictionary<string, object> {
                    { "ok", foundPins && foundMappedPins }, { "stage", "read_only_symbol_pin_catalog" },
                    { "apiGeneration", "2.9" }, { "eplanVersion", "2022" },
                    { "projectName", project.ProjectName ?? "" },
                    { "library", libraryName }, { "symbol", symbolName }, { "variant", variantNumber },
                    { "functionPinCount", functionPins.Count }, { "mappedFunctionPinCount", mappedFunctionPinCount }, { "functionPins", functionPins },
                    { "graphicalConnectionPointCount", graphicalPoints.Count }, { "graphicalConnectionPoints", graphicalPoints },
                    { "pinIndexContract", "Zero-based index into Function.Pins (logical function connection points). Each function pin must map to a graphical symbol connection point through Pin.SymbolConnPoint before it can be wired." },
                    { "readOnly", true },
                    { "note", "Function pin designations and mapping to the selected graphical symbol connection point are read from a transient EPLAN Function built from the installed SymbolVariant. No project objects are created or changed." }
                };
                if (!foundPins) result["error"] = "IEC_symbol/M3 variant 0 returned no logical Function.Pins.";
                else if (!foundMappedPins) result["error"] = "IEC_symbol/M3 variant 0 has logical pins but none map to graphical symbol connection points.";
                return result;
            }
            finally
            {
                transientFunction.Dispose();
            }
        }
        catch (Exception ex)
        {
            Dictionary<string, object> failure = Failure("read_only_symbol_pin_catalog", ex);
            failure["readOnly"] = true;
            failure["library"] = "IEC_symbol";
            failure["symbol"] = "M3";
            failure["variant"] = 0;
            return failure;
        }
    }

    private static object ReadPublicProperty(object instance, string propertyName)
    {
        if (instance == null) return null;
        try
        {
            System.Reflection.PropertyInfo property = instance.GetType().GetProperty(propertyName,
                System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.Instance);
            return property == null ? null : property.GetValue(instance, null);
        }
        catch { return null; }
    }

    private static string SafeString(object value)
    {
        return value == null ? "" : Convert.ToString(value, CultureInfo.InvariantCulture);
    }

    public static bool ValidateCurrentJob()
    {
        string jobDir = "";
        string outFile = "";
        try
        {
            jobDir = GetCurrentJobDirectory();
            outFile = Path.Combine(jobDir, "validation.json");
            Dictionary<string, object> model = ReadModel(jobDir);
            List<string> errors = ValidateModel(model, jobDir, true);
            Dictionary<string, object> report = new Dictionary<string, object> {
                { "ok", errors.Count == 0 }, { "stage", "eplan_validation" },
                { "errors", errors }, { "pageCount", AsList(Get(model, "pages")).Count },
                { "projectName", GetString(Get(Get(model, "project"), "name")) },
                { "templatePath", GetString(Get(Get(model, "project"), "templatePath")) },
                { "eplanVersion", "2022" }, { "apiGeneration", "2.9" },
                { "message", errors.Count == 0 ? "EPLAN-side model validation passed. No project has been created." : "EPLAN-side validation failed. No project has been created." }
            };
            WriteJson(outFile, report);
            return errors.Count == 0;
        }
        catch (Exception ex)
        {
            if (String.IsNullOrEmpty(outFile)) outFile = Path.Combine(Root, "validation-error.json");
            WriteJsonSafe(outFile, Failure("eplan_validation_exception", ex));
            return false;
        }
    }

    public static bool BuildCurrentJob()
    {
        List<SymbolLibraryLease> openedSymbolLibraries = new List<SymbolLibraryLease>();
        Dictionary<string, SymbolLibraryLease> symbolLibraryCache = new Dictionary<string, SymbolLibraryLease>(StringComparer.OrdinalIgnoreCase);
        string jobDir = "";
        string outFile = "";
        Project createdProject = null;
        int pagesCreated = 0;
        int symbolsCreated = 0;
        int textsCreated = 0;
        int graphicLinesCreated = 0;
        int sourceImagesCreated = 0;
        int pinDesignationsCreated = 0;
        int nativeConnectionLineSegmentsCreated = 0;
        int requestedNativeConnections = 0;
        int nativeConnectionsVerified = 0;
        bool projectMasterdataCompleted = false;
        int functionDefinitionPreflightCount = 0;
        try
        {
            jobDir = GetCurrentJobDirectory();
            outFile = Path.Combine(jobDir, "result.json");
            Dictionary<string, object> model = ReadModel(jobDir);
            List<string> errors = ValidateModel(model, jobDir, true);
            if (errors.Count > 0) throw new InvalidOperationException("The EPLAN-side validation did not pass: " + String.Join(" | ", errors.ToArray()));

            Dictionary<string, object> projectSpec = Get(model, "project") as Dictionary<string, object>;
            string projectName = SafeProjectName(GetString(Get(projectSpec, "name")));
            string templatePath = GetString(Get(projectSpec, "templatePath"));
            string outputRoot = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), RootName, "Output");
            Directory.CreateDirectory(outputRoot);
            string projectFolder = Path.Combine(outputRoot, projectName);
            Directory.CreateDirectory(projectFolder);
            string linkPath = Path.Combine(projectFolder, projectName + ".elk");
            if (File.Exists(linkPath) || Directory.Exists(Path.Combine(projectFolder, projectName + ".edb")))
                throw new IOException("The target EPLAN project already exists. Choose a different project.name; existing data will not be overwritten.");

            ProjectManager manager = new ProjectManager();
            createdProject = manager.CreateProject(linkPath, templatePath);
            if (createdProject == null) throw new InvalidOperationException("ProjectManager.CreateProject returned null.");
            if (createdProject.IsReadOnly) throw new InvalidOperationException("EPLAN created the project in read-only mode; build stopped.");

            List<object> pages = AsList(Get(model, "pages"));
            pages.Sort(delegate(object a, object b) { return GetInt(Get(a, "pageNumber")).CompareTo(GetInt(Get(b, "pageNumber"))); });

            int requestedSymbolCount = 0;
            foreach (object pageItem in pages)
                requestedSymbolCount += AsList(Get(pageItem, "symbols")).Count;
            if (requestedSymbolCount > 0)
            {
                // A new .ept project can lack function-definition master data even when
                // the matching .slk symbol library is imported separately. Complete only
                // the newly-created output project before resolving/creating Functions.
                Masterdata projectMasterdata = new Masterdata();
                try
                {
                    projectMasterdata.CompleteProject(createdProject);
                    projectMasterdataCompleted = true;
                }
                catch (Exception ex)
                {
                    throw new InvalidOperationException(
                        "EPLAN could not complete master data for the newly created output project before symbol placement. " +
                        "The source/reference project was not modified. " + ex.Message, ex);
                }
                finally
                {
                    try { projectMasterdata.Dispose(); }
                    catch { }
                }
            }
            List<Dictionary<string, object>> expectedConnectionEdges = new List<Dictionary<string, object>>();

            foreach (object pageObj in pages)
            {
                Dictionary<string, object> pageSpec = pageObj as Dictionary<string, object>;
                PagePropertyList pageProps = new PagePropertyList();
                pageProps[Properties.Page.PAGE_COUNTER] = GetInt(Get(pageSpec, "pageNumber"));
                Page page = new Page();
                page.Create(createdProject, DocumentTypeManager.DocumentType.Circuit, pageProps);
                string description = GetString(Get(pageSpec, "description"));
                if (!String.IsNullOrWhiteSpace(description))
                {
                    MultiLangString pageDescription = new MultiLangString();
                    pageDescription.AddString(ISOCode.Language.L_en_US, description);
                    page.Properties.PAGE_NOMINATIOMN = pageDescription;
                }
                pagesCreated++;

                if (IsTrue(Get(pageSpec, "sourceImageOnly")))
                {
                    string sourceName = GetString(Get(pageSpec, "sourceFile"));
                    if (String.IsNullOrWhiteSpace(sourceName) || !String.Equals(sourceName, Path.GetFileName(sourceName), StringComparison.Ordinal))
                        throw new InvalidDataException("Unsafe source image filename on page " + GetInt(Get(pageSpec, "pageNumber")));
                    string sourceRoot = Path.GetFullPath(Path.Combine(jobDir, "source")) + Path.DirectorySeparatorChar;
                    string sourceImagePath = Path.GetFullPath(Path.Combine(jobDir, "source", sourceName));
                    if (!sourceImagePath.StartsWith(sourceRoot, StringComparison.OrdinalIgnoreCase) || !File.Exists(sourceImagePath))
                        throw new FileNotFoundException("The source raster image for page " + GetInt(Get(pageSpec, "pageNumber")) + " was not found inside the Job.", sourceImagePath);

                    double imageWidthPx = GetDouble(Get(pageSpec, "sourceWidthPx"));
                    double imageHeightPx = GetDouble(Get(pageSpec, "sourceHeightPx"));
                    if (imageWidthPx <= 0 || imageHeightPx <= 0)
                        throw new InvalidDataException("Source image pixel dimensions are missing or invalid on page " + GetInt(Get(pageSpec, "pageNumber")));

                    string projectImagesFolder = Path.Combine(projectFolder, "SourceImages");
                    Directory.CreateDirectory(projectImagesFolder);
                    string imageExtension = Path.GetExtension(sourceName);
                    string projectImageName = "Page_" + GetInt(Get(pageSpec, "pageNumber")).ToString("0000", CultureInfo.InvariantCulture) + imageExtension;
                    string projectImagePath = Path.Combine(projectImagesFolder, projectImageName);
                    File.Copy(sourceImagePath, projectImagePath, false);

                    PointD pageSize = page.Size;
                    const double insetMm = 5.0;
                    double availableWidth = pageSize.X - (2.0 * insetMm);
                    double availableHeight = pageSize.Y - (2.0 * insetMm);
                    if (availableWidth <= 0 || availableHeight <= 0)
                        throw new InvalidOperationException("The selected EPLAN template returned an invalid page size for page images.");
                    double imageRatio = imageWidthPx / imageHeightPx;
                    double availableRatio = availableWidth / availableHeight;
                    double targetWidth;
                    double targetHeight;
                    if (imageRatio >= availableRatio)
                    {
                        targetWidth = availableWidth;
                        targetHeight = targetWidth / imageRatio;
                    }
                    else
                    {
                        targetHeight = availableHeight;
                        targetWidth = targetHeight * imageRatio;
                    }
                    double left = (pageSize.X - targetWidth) / 2.0;
                    double bottom = (pageSize.Y - targetHeight) / 2.0;
                    Image sourceImage = new Image();
                    sourceImage.Create(page, projectImagePath,
                        new PointD(left, bottom),
                        new PointD(left + targetWidth, bottom + targetHeight));
                    sourceImagesCreated++;
                }

                Dictionary<string, Function> pageFunctions = new Dictionary<string, Function>(StringComparer.Ordinal);
                List<object> symbols = AsList(Get(pageSpec, "symbols"));
                foreach (object symbolObj in symbols)
                {
                    Dictionary<string, object> symbolSpec = symbolObj as Dictionary<string, object>;
                    string libraryName = GetString(Get(symbolSpec, "library"));
                    string symbolName = GetString(Get(symbolSpec, "symbol"));
                    int variantNo = GetInt(Get(symbolSpec, "variant"));
                    SymbolLibraryLease libraryLease;
                    if (!symbolLibraryCache.TryGetValue(libraryName, out libraryLease))
                    {
                        // A template project may not contain this symbol library. Copy the
                        // installed system master-data file into this output project before use.
                        libraryLease = OpenProjectSymbolLibraryForBuild(createdProject, libraryName);
                        symbolLibraryCache.Add(libraryName, libraryLease);
                        openedSymbolLibraries.Add(libraryLease);
                    }
                    SymbolLibrary library = libraryLease.Library;
                    Symbol symbol = new Symbol(library, symbolName);
                    SymbolVariant variant = new SymbolVariant();
                    variant.Initialize(symbol, variantNo);
                    // Verify that this exact project-local SymbolVariant resolves to a valid
                    // FunctionDefinition in the new output project before permanent placement.
                    Function transientCheck = new Function();
                    try
                    {
                        transientCheck.CreateTransient(createdProject, variant);
                        FunctionDefinition definition = transientCheck.FunctionDefinition;
                        if (definition == null || !definition.IsValid)
                        {
                            throw new InvalidOperationException(
                                "The selected symbol variant has no valid project FunctionDefinition after EPLAN master-data completion. " +
                                "Library=" + libraryName + ", Symbol=" + symbolName + ", Variant=" + variantNo.ToString(CultureInfo.InvariantCulture) + ".");
                        }
                        functionDefinitionPreflightCount++;
                    }
                    catch (Exception ex)
                    {
                        throw new InvalidOperationException(
                            "EPLAN could not resolve a valid FunctionDefinition for the selected symbol in the new output project. " +
                            "Masterdata.CompleteProject and project-local symbol-library resolution were already attempted. " +
                            "Library=" + libraryName + ", Symbol=" + symbolName + ", Variant=" + variantNo.ToString(CultureInfo.InvariantCulture) +
                            ". Detail: " + ex.Message, ex);
                    }
                    finally
                    {
                        try { transientCheck.Dispose(); }
                        catch { }
                    }

                    Function function = new Function();
                    try
                    {
                        // API 2.9 marks Create(Page, SymbolVariant) as deprecated and warns
                        // that its FunctionDefinition can be invalid. Create the Function in
                        // the project from the selected variant, then place it on the page.
                        function.Create(createdProject, variant);
                        FunctionDefinition createdDefinition = function.FunctionDefinition;
                        if (createdDefinition == null || !createdDefinition.IsValid)
                        {
                            throw new InvalidOperationException(
                                "Function.Create(Project, SymbolVariant) did not assign a valid FunctionDefinition. " +
                                "Library=" + libraryName + ", Symbol=" + symbolName + ", Variant=" +
                                variantNo.ToString(CultureInfo.InvariantCulture) + ".");
                        }
                        function.Page = page;
                    }
                    catch (Exception ex)
                    {
                        throw new InvalidOperationException(
                            "EPLAN Function.Create(Project, SymbolVariant) or placement through Function.Page failed after a successful transient FunctionDefinition preflight. " +
                            "Project=" + (createdProject.ProjectName ?? "") + ", Page=" +
                            GetInt(Get(pageSpec, "pageNumber")).ToString(CultureInfo.InvariantCulture) +
                            ", Library=" + libraryName + ", Symbol=" + symbolName + ", Variant=" +
                            variantNo.ToString(CultureInfo.InvariantCulture) + ". Detail: " + ex.Message, ex);
                    }
                    function.Name = GetString(Get(symbolSpec, "deviceTag"));
                    foreach (object pinDesignationObj in AsList(Get(symbolSpec, "pinDesignations")))
                    {
                        Dictionary<string, object> pinDesignation = pinDesignationObj as Dictionary<string, object>;
                        if (pinDesignation == null)
                            throw new InvalidDataException("Invalid pin designation entry for symbol " + GetString(Get(symbolSpec, "deviceTag")));
                        int logicalPinIndex = GetInt(Get(pinDesignation, "pinIndex"));
                        Pin logicalPin = GetFunctionPin(function, logicalPinIndex,
                            "Pin designation for " + GetString(Get(symbolSpec, "deviceTag")), false);
                        string designation = GetString(Get(pinDesignation, "designation"));
                        if (String.IsNullOrWhiteSpace(designation))
                            throw new InvalidDataException("Empty logical pin designation for symbol " + GetString(Get(symbolSpec, "deviceTag")));
                        // EPLAN's FUNC_CONNECTIONDESIGNATION property list is one-based,
                        // while the model's Function.Pins index is zero-based.
                        function.Properties.FUNC_CONNECTIONDESIGNATION[logicalPinIndex + 1] = designation;
                        pinDesignationsCreated++;
                    }
                    string visibleName = GetString(Get(symbolSpec, "visibleName"));
                    if (!String.IsNullOrWhiteSpace(visibleName)) function.VisibleName = visibleName;
                    function.Location = new PointD(GetDouble(Get(symbolSpec, "xMm")), GetDouble(Get(symbolSpec, "yMm")));

                    int rotationDeg = GetInt(Get(symbolSpec, "rotationDeg"));
                    if (rotationDeg != 0)
                    {
                        new Edit().Rotate(new Placement[] { function }, function.Location,
                            rotationDeg * Math.PI / 180.0);
                    }

                    string symbolId = GetString(Get(symbolSpec, "id"));
                    if (!String.IsNullOrWhiteSpace(symbolId))
                    {
                        if (pageFunctions.ContainsKey(symbolId))
                            throw new InvalidDataException("Duplicate symbol id on page " + GetInt(Get(pageSpec, "pageNumber")) + ": " + symbolId);
                        pageFunctions.Add(symbolId, function);
                    }
                    symbolsCreated++;
                }

                foreach (object textObj in AsList(Get(pageSpec, "texts")))
                {
                    Dictionary<string, object> textSpec = textObj as Dictionary<string, object>;
                    Text text = new Text();
                    text.Create(page, GetString(Get(textSpec, "text")), GetDouble(Get(textSpec, "heightMm")));
                    text.Location = new PointD(GetDouble(Get(textSpec, "xMm")), GetDouble(Get(textSpec, "yMm")));
                    textsCreated++;
                }

                foreach (object lineObj in AsList(Get(pageSpec, "graphicsLines")))
                {
                    Dictionary<string, object> lineSpec = lineObj as Dictionary<string, object>;
                    List<object> points = AsList(Get(lineSpec, "points"));
                    for (int i = 0; i < points.Count - 1; i++)
                    {
                        Dictionary<string, object> p1 = points[i] as Dictionary<string, object>;
                        Dictionary<string, object> p2 = points[i + 1] as Dictionary<string, object>;
                        Line line = new Line();
                        line.Create(page, new PointD(GetDouble(Get(p1, "xMm")), GetDouble(Get(p1, "yMm"))),
                            new PointD(GetDouble(Get(p2, "xMm")), GetDouble(Get(p2, "yMm"))));
                        graphicLinesCreated++;
                    }
                }

                foreach (object connectionObj in AsList(Get(pageSpec, "connections")))
                {
                    Dictionary<string, object> connectionSpec = connectionObj as Dictionary<string, object>;
                    string connectionId = GetString(Get(connectionSpec, "id"));
                    Dictionary<string, object> from = Get(connectionSpec, "from") as Dictionary<string, object>;
                    Dictionary<string, object> to = Get(connectionSpec, "to") as Dictionary<string, object>;
                    string fromId = GetString(Get(from, "symbolId"));
                    string toId = GetString(Get(to, "symbolId"));
                    int fromPinIndex = GetInt(Get(from, "pinIndex"));
                    int toPinIndex = GetInt(Get(to, "pinIndex"));

                    Function fromFunction;
                    Function toFunction;
                    if (!pageFunctions.TryGetValue(fromId, out fromFunction))
                        throw new InvalidDataException("Connection " + connectionId + " references missing source symbol id: " + fromId);
                    if (!pageFunctions.TryGetValue(toId, out toFunction))
                        throw new InvalidDataException("Connection " + connectionId + " references missing target symbol id: " + toId);

                    PointD fromPoint = GetAbsolutePinLocation(fromFunction, fromPinIndex, connectionId + " source");
                    PointD toPoint = GetAbsolutePinLocation(toFunction, toPinIndex, connectionId + " target");
                    List<PointD> route = new List<PointD>();
                    route.Add(fromPoint);
                    foreach (object waypointObj in AsList(Get(connectionSpec, "waypoints")))
                    {
                        Dictionary<string, object> waypoint = waypointObj as Dictionary<string, object>;
                        PointD waypointPoint = new PointD(GetDouble(Get(waypoint, "xMm")), GetDouble(Get(waypoint, "yMm")));
                        PointD previous = route[route.Count - 1];
                        if (Math.Abs(previous.X - waypointPoint.X) < 0.0001 && Math.Abs(previous.Y - waypointPoint.Y) < 0.0001)
                            throw new InvalidDataException("Connection " + connectionId + " contains a zero-length segment at a waypoint.");
                        route.Add(waypointPoint);
                    }
                    PointD last = route[route.Count - 1];
                    if (Math.Abs(last.X - toPoint.X) < 0.0001 && Math.Abs(last.Y - toPoint.Y) < 0.0001)
                        throw new InvalidDataException("Connection " + connectionId + " has identical consecutive end points.");
                    route.Add(toPoint);

                    for (int i = 0; i < route.Count - 1; i++)
                    {
                        DynamicConnectionLine connectionLine = new DynamicConnectionLine();
                        connectionLine.Create(page);
                        connectionLine.SetGraphics(route[i], route[i + 1]);
                        nativeConnectionLineSegmentsCreated++;
                    }
                    requestedNativeConnections++;
                    expectedConnectionEdges.Add(new Dictionary<string, object> {
                        { "id", connectionId }, { "fromFunction", fromFunction }, { "fromPinIndex", fromPinIndex },
                        { "toFunction", toFunction }, { "toPinIndex", toPinIndex }
                    });
                }
            }

            if (requestedNativeConnections > 0)
            {
                new Generate().Connections(createdProject);
                foreach (Dictionary<string, object> edge in expectedConnectionEdges)
                {
                    Function fromFunction = (Function)edge["fromFunction"];
                    Function toFunction = (Function)edge["toFunction"];
                    int fromPinIndex = (int)edge["fromPinIndex"];
                    int toPinIndex = (int)edge["toPinIndex"];
                    if (!HasNativeConnection(fromFunction, fromPinIndex, toFunction, toPinIndex))
                        throw new InvalidOperationException("EPLAN did not generate the expected native electrical connection on the reviewed graphical pins: " + GetString(edge["id"]));
                    nativeConnectionsVerified++;
                }
                if (nativeConnectionsVerified != requestedNativeConnections)
                    throw new InvalidOperationException("EPLAN native connection verification count does not match the reviewed model.");
            }

            bool saveOk = new CommandLineInterpreter().Execute("save");
            if (!saveOk) throw new InvalidOperationException("EPLAN Save action returned false after model objects were created. Inspect the newly created output project before retrying.");

            string databasePath = createdProject.ProjectDirectoryPath ?? Path.Combine(projectFolder, projectName + ".edb");
            DateTime artifactDeadline = DateTime.UtcNow.AddSeconds(20);
            while (DateTime.UtcNow < artifactDeadline &&
                   (!File.Exists(linkPath) || new FileInfo(linkPath).Length <= 0 || !Directory.Exists(databasePath)))
                System.Threading.Thread.Sleep(200);
            if (!File.Exists(linkPath) || new FileInfo(linkPath).Length <= 0)
                throw new IOException("EPLAN did not produce a non-empty .elk project link file at: " + linkPath);
            if (!Directory.Exists(databasePath))
                throw new IOException("EPLAN did not produce the .edb project database directory at: " + databasePath);

            Dictionary<string, object> success = new Dictionary<string, object> {
                { "ok", true }, { "stage", "build_complete" },
                { "projectName", createdProject.ProjectName ?? projectName },
                { "projectLinkPath", linkPath }, { "projectDatabasePath", databasePath },
                { "pagesCreated", pagesCreated }, { "sourcePageImagesCreated", sourceImagesCreated }, { "nativeSymbolsCreated", symbolsCreated },
                { "nativePinDesignationsCreated", pinDesignationsCreated },
                { "textObjectsCreated", textsCreated }, { "graphicalLineSegmentsCreated", graphicLinesCreated },
                { "nativeConnectionLineSegmentsCreated", nativeConnectionLineSegmentsCreated },
                { "electricalConnectionsRequested", requestedNativeConnections },
                { "electricalConnectionsCreated", nativeConnectionsVerified },
                { "electricalConnectionsNote", "Each requested pin-to-pin route was written as EPLAN DynamicConnectionLine segments, followed by Generate.Connections(Project), and verified against both endpoint functions." },
                { "saved", true }, { "message", "New EPLAN project created from the selected template and saved. Review the project in EPLAN before production use." }
            };
            WriteJson(outFile, success);
            return true;
        }
        catch (Exception ex)
        {
            Dictionary<string, object> fail = Failure("build_failed", ex);
            fail["partialProjectMayExist"] = createdProject != null;
            fail["pagesCreatedBeforeFailure"] = pagesCreated;
            fail["sourcePageImagesCreatedBeforeFailure"] = sourceImagesCreated;
            fail["nativeSymbolsCreatedBeforeFailure"] = symbolsCreated;
            fail["nativePinDesignationsCreatedBeforeFailure"] = pinDesignationsCreated;
            fail["projectMasterdataCompleted"] = projectMasterdataCompleted;
            fail["functionDefinitionPreflightCount"] = functionDefinitionPreflightCount;
            fail["textObjectsCreatedBeforeFailure"] = textsCreated;
            fail["graphicalLineSegmentsCreatedBeforeFailure"] = graphicLinesCreated;
            fail["nativeConnectionLineSegmentsCreatedBeforeFailure"] = nativeConnectionLineSegmentsCreated;
            fail["electricalConnectionsRequested"] = requestedNativeConnections;
            fail["electricalConnectionsCreatedBeforeFailure"] = nativeConnectionsVerified;
            fail["instruction"] = createdProject != null ? "A partial NEW output project may exist. Inspect or remove it in EPLAN before retrying. Source projects were not targeted." : "No output project was created.";
            WriteJsonSafe(outFile, fail);
            return false;
        }
        finally
        {
            // System-masterdata libraries opened by Initialize(String) are explicitly
            // closed after all Functions have been created and the project has been saved.
            for (int i = openedSymbolLibraries.Count - 1; i >= 0; i--)
            {
                try { openedSymbolLibraries[i].Dispose(); }
                catch { }
            }
        }
    }

    // Prefer a library embedded in the project. If a freshly-created project template
    // does not contain it, open the same named library from EPLAN's system master-data pool.
    // The returned lease owns the Close() responsibility only when Initialize(String) says so.
    private sealed class SymbolLibraryLease
    {
        private bool closeOnDispose;
        public SymbolLibrary Library { get; private set; }

        public SymbolLibraryLease(SymbolLibrary library, bool closeLibraryOnDispose)
        {
            Library = library;
            closeOnDispose = closeLibraryOnDispose;
        }

        public void Dispose()
        {
            SymbolLibrary library = Library;
            Library = null;
            if (library == null) return;
            if (closeOnDispose)
            {
                try { library.Close(); }
                catch { }
            }
            try { library.Dispose(); }
            catch { }
        }
    }

    private static SymbolLibraryLease OpenSymbolLibrary(Project project, string libraryName)
    {
        Exception projectLookupError = null;
        if (project != null)
        {
            try
            {
                return new SymbolLibraryLease(new SymbolLibrary(project, libraryName), false);
            }
            catch (Exception ex)
            {
                projectLookupError = ex;
            }
        }

        SymbolLibrary systemLibrary = new SymbolLibrary();
        try
        {
            bool closeOnDispose = systemLibrary.Initialize(libraryName);
            return new SymbolLibraryLease(systemLibrary, closeOnDispose);
        }
        catch (Exception systemLookupError)
        {
            try { systemLibrary.Dispose(); }
            catch { }
            string projectDetail = projectLookupError == null
                ? "No project-library lookup was attempted."
                : projectLookupError.Message;
            throw new InvalidOperationException(
                "Symbol library '" + libraryName + "' could not be opened from either the target project or EPLAN's system master-data pool. " +
                "Project lookup: " + projectDetail + " System master-data lookup: " + systemLookupError.Message,
                new AggregateException(
                    projectLookupError ?? new InvalidOperationException("Project-library lookup was not attempted."),
                    systemLookupError));
        }
    }

    // Build-time resolution is deliberately stricter than the read-only preflight:
    // persistent Functions must use a symbol library stored in the target project.
    // A library opened only from the system master-data pool is sufficient for
    // transient inspection, but was rejected by Function.Create on a new project.
    private static SymbolLibraryLease OpenProjectSymbolLibraryForBuild(Project project, string libraryName)
    {
        if (project == null) throw new ArgumentNullException("project");
        Exception projectLookupError;
        try
        {
            return new SymbolLibraryLease(new SymbolLibrary(project, libraryName), false);
        }
        catch (Exception ex)
        {
            projectLookupError = ex;
        }

        Masterdata masterData = new Masterdata();
        try
        {
            StringCollection systemEntries = masterData.SystemEntries;
            string libraryFileName = null;
            if (systemEntries != null)
            {
                foreach (string entry in systemEntries)
                {
                    string fileName = Path.GetFileName(entry);
                    if (String.Equals(Path.GetExtension(fileName), ".slk", StringComparison.OrdinalIgnoreCase) &&
                        String.Equals(Path.GetFileNameWithoutExtension(fileName), libraryName, StringComparison.OrdinalIgnoreCase))
                    {
                        libraryFileName = fileName;
                        break;
                    }
                }
            }

            if (String.IsNullOrEmpty(libraryFileName))
                throw new InvalidOperationException(
                    "The system master-data pool does not list the required symbol library file '" +
                    libraryName + ".slk'. Initial project lookup: " + projectLookupError.Message);

            StringCollection requestedFiles = new StringCollection();
            requestedFiles.Add(libraryFileName);
            Hashtable importErrors = masterData.AddToProjectEx(project, requestedFiles);
            if (importErrors != null && importErrors.Count > 0)
            {
                List<string> details = new List<string>();
                foreach (DictionaryEntry item in importErrors)
                {
                    details.Add(Convert.ToString(item.Key, CultureInfo.InvariantCulture) + ": " +
                        (item.Value == null ? "unknown import error" : item.Value.ToString()));
                }
                throw new InvalidOperationException(
                    "EPLAN could not add symbol library '" + libraryFileName +
                    "' to the new output project: " + String.Join(" | ", details.ToArray()));
            }
        }
        catch (Exception importError)
        {
            throw new InvalidOperationException(
                "Symbol library '" + libraryName +
                "' is not stored in the new output project, and copying it from EPLAN system master data failed. " +
                "Initial project lookup: " + projectLookupError.Message +
                " System-to-project import: " + importError.Message,
                importError);
        }
        finally
        {
            try { masterData.Dispose(); }
            catch { }
        }

        try
        {
            return new SymbolLibraryLease(new SymbolLibrary(project, libraryName), false);
        }
        catch (Exception reopenError)
        {
            throw new InvalidOperationException(
                "EPLAN reported that symbol library '" + libraryName +
                "' was copied to the output project, but the project library could not be reopened. " +
                "Initial project lookup: " + projectLookupError.Message +
                " Reopen detail: " + reopenError.Message,
                reopenError);
        }
    }

    private static List<Dictionary<string, object>> GetInstalledFunctionPinCatalog(Project project, Dictionary<string, object> symbolSpec)
    {
        string libraryName = GetString(Get(symbolSpec, "library"));
        string symbolName = GetString(Get(symbolSpec, "symbol"));
        int variantNumber = GetInt(Get(symbolSpec, "variant"));
        SymbolLibraryLease libraryLease = OpenSymbolLibrary(project, libraryName);
        try
        {
            SymbolLibrary library = libraryLease.Library;
            Symbol symbol = new Symbol(library, symbolName);
            SymbolVariant variant = new SymbolVariant();
            variant.Initialize(symbol, variantNumber);

            Function transientFunction = new Function();
            try
            {
                transientFunction.CreateTransient(project, variant);
                List<Dictionary<string, object>> result = new List<Dictionary<string, object>>();
                Pin[] pins = transientFunction.Pins;
                if (pins != null)
                {
                    foreach (Pin pin in pins)
                    {
                        PinBase mappedPoint = pin == null ? null : pin.SymbolConnPoint;
                        result.Add(new Dictionary<string, object> {
                            { "index", pin == null ? -1 : pin.Index },
                            { "name", pin == null ? "" : SafeString(pin.Name) },
                            { "designation", pin == null ? "" : SafeString(pin.Designation) },
                            { "mappedToSymbolConnPoint", mappedPoint != null },
                            { "symbolConnectionPointIndex", mappedPoint == null ? null : (object)mappedPoint.Index }
                        });
                    }
                }
                return result;
            }
            finally
            {
                transientFunction.Dispose();
            }
        }
        finally
        {
            libraryLease.Dispose();
        }
    }

    private static Pin GetFunctionPin(Function function, int pinIndex, string label, bool requireSymbolConnPoint = true)
    {
        if (function == null) throw new InvalidDataException(label + ": symbol function is missing.");
        Pin[] pins = function.Pins;
        if (pins == null || pinIndex < 0 || pinIndex >= pins.Length)
            throw new InvalidDataException(label + ": pinIndex " + pinIndex + " is outside the actual logical Function.Pins range.");
        Pin pin = pins[pinIndex];
        if (pin == null)
            throw new InvalidDataException(label + ": logical Function.Pins[" + pinIndex + "] is null.");
        if (requireSymbolConnPoint && pin.SymbolConnPoint == null)
            throw new InvalidDataException(label + ": logical Function.Pins[" + pinIndex + "] has no SymbolConnPoint mapping.");
        return pin;
    }

    private static PointD GetAbsolutePinLocation(Function function, int pinIndex, string label)
    {
        Pin pin = GetFunctionPin(function, pinIndex, label);
        // A logical Function pin must map to a physical graphical point on the selected symbol variant.
        PointD relative = pin.SymbolConnPoint.Location;
        PointD insertion = function.Location;
        return new PointD(insertion.X + relative.X, insertion.Y + relative.Y);
    }

    private static bool HasNativeConnection(Function source, int sourcePinIndex, Function target, int targetPinIndex)
    {
        if (source == null || target == null) return false;
        Connection[] connections = source.Connections;
        if (connections == null) return false;
        Pin expectedSourcePin = GetFunctionPin(source, sourcePinIndex, "Expected source");
        Pin expectedTargetPin = GetFunctionPin(target, targetPinIndex, "Expected target");
        foreach (Connection connection in connections)
        {
            if (connection == null) continue;
            SymbolReference start = connection.StartSymbolReference;
            SymbolReference end = connection.EndSymbolReference;
            Pin startPin = connection.StartPin;
            Pin endPin = connection.EndPin;
            PinBase startPoint = connection.StartSymbolConnPoint;
            PinBase endPoint = connection.EndSymbolConnPoint;
            if (start == null || end == null || startPin == null || endPin == null || startPoint == null || endPoint == null) continue;

            bool forward = start.Equals(source) && end.Equals(target) &&
                           startPin.Index == sourcePinIndex && endPin.Index == targetPinIndex &&
                           startPin.SymbolConnPoint != null && endPin.SymbolConnPoint != null &&
                           startPin.SymbolConnPoint.Equals(expectedSourcePin.SymbolConnPoint) &&
                           endPin.SymbolConnPoint.Equals(expectedTargetPin.SymbolConnPoint) &&
                           startPoint.Equals(expectedSourcePin.SymbolConnPoint) &&
                           endPoint.Equals(expectedTargetPin.SymbolConnPoint);
            bool reverse = start.Equals(target) && end.Equals(source) &&
                           startPin.Index == targetPinIndex && endPin.Index == sourcePinIndex &&
                           startPin.SymbolConnPoint != null && endPin.SymbolConnPoint != null &&
                           startPin.SymbolConnPoint.Equals(expectedTargetPin.SymbolConnPoint) &&
                           endPin.SymbolConnPoint.Equals(expectedSourcePin.SymbolConnPoint) &&
                           startPoint.Equals(expectedTargetPin.SymbolConnPoint) &&
                           endPoint.Equals(expectedSourcePin.SymbolConnPoint);
            if (forward || reverse) return true;
        }
        return false;
    }

    private static List<string> ValidateModel(Dictionary<string, object> model, string jobDir, bool verifyTemplate)
    {
        List<string> errors = new List<string>();
        if (model == null) { errors.Add("model must be a JSON object"); return errors; }
        if (GetString(Get(model, "schemaVersion")) != "1.0") errors.Add("schemaVersion must be 1.0");
        Dictionary<string, object> project = Get(model, "project") as Dictionary<string, object>;
        if (project == null) errors.Add("project object is required");
        else
        {
            string name = GetString(Get(project, "name"));
            if (String.IsNullOrWhiteSpace(name) || name != name.Trim() || !Regex.IsMatch(name, "^[A-Za-z0-9 _-]{1,64}$")) errors.Add("project.name must be 1-64 safe characters without leading or trailing spaces");
            string template = GetString(Get(project, "templatePath"));
            if (String.IsNullOrWhiteSpace(template) || !Path.IsPathRooted(template) || !File.Exists(template)) errors.Add("project.templatePath must point to an existing EPLAN template file");
            else if (!String.Equals(Path.GetExtension(template), ".ept", StringComparison.OrdinalIgnoreCase)) errors.Add("EPLAN 2022 template must be an .ept file in this initial writer");
        }
        List<object> pages = AsList(Get(model, "pages"));
        if (pages.Count == 0 || pages.Count > 200) errors.Add("pages must contain between 1 and 200 pages");
        HashSet<int> pageNumbers = new HashSet<int>();
        foreach (object pageObj in pages)
        {
            Dictionary<string, object> page = pageObj as Dictionary<string, object>;
            if (page == null) { errors.Add("Each page must be an object"); continue; }
            object rawPageNumber = Get(page, "pageNumber");
            int number = GetInt(rawPageNumber);
            if (!IsInteger(rawPageNumber) || number < 1 || number > 9999 || !pageNumbers.Add(number)) errors.Add("pageNumber must be an integer, unique and between 1 and 9999");
            if (GetString(Get(page, "documentType")) != "Circuit") errors.Add("Only Circuit page type is supported by this writer");
            foreach (string arrayName in new string[] { "symbols", "texts", "graphicsLines", "connections" })
            {
                object rawArray = Get(page, arrayName);
                if (rawArray != null && !IsJsonArray(rawArray)) errors.Add(arrayName + " must be an array on page " + number);
                if (AsList(rawArray).Count > 5000) errors.Add(arrayName + " exceeds 5000 entries on page " + number);
            }
            List<object> pageSymbols = AsList(Get(page, "symbols"));
            Dictionary<string, Dictionary<string, object>> symbolsById = new Dictionary<string, Dictionary<string, object>>(StringComparer.Ordinal);
            foreach (object symbolObj in pageSymbols)
            {
                Dictionary<string, object> symbol = symbolObj as Dictionary<string, object>;
                if (symbol == null) { errors.Add("Invalid symbol entry on page " + number); continue; }
                string symbolId = GetString(Get(symbol, "id"));
                if (!String.IsNullOrWhiteSpace(symbolId))
                {
                    if (!Regex.IsMatch(symbolId, "^[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}$"))
                        errors.Add("Symbol id must be a safe identifier of 1-128 characters on page " + number);
                    else if (symbolsById.ContainsKey(symbolId))
                        errors.Add("Duplicate symbol id " + symbolId + " on page " + number);
                    else symbolsById.Add(symbolId, symbol);
                }
                object rawRotation = Get(symbol, "rotationDeg");
                if (rawRotation != null && (!IsInteger(rawRotation) ||
                    (GetInt(rawRotation) != 0 && GetInt(rawRotation) != 90 && GetInt(rawRotation) != 180 && GetInt(rawRotation) != 270)))
                    errors.Add("Symbol rotationDeg must be 0, 90, 180 or 270 on page " + number);
                if (!IsTrue(Get(symbol, "verified"))) errors.Add("Symbol " + GetString(Get(symbol, "deviceTag")) + " is not verified");
                object rawConfidence = Get(symbol, "confidence");
                double confidence = GetDouble(rawConfidence);
                if (!IsNumber(rawConfidence) || Double.IsNaN(confidence) || Double.IsInfinity(confidence) || confidence < 0.90 || confidence > 1.0)
                    errors.Add("Symbol confidence must be a numeric value from 0.90 to 1.00: " + GetString(Get(symbol, "deviceTag")));
                string libraryName = GetString(Get(symbol, "library"));
                string symbolName = GetString(Get(symbol, "symbol"));
                string deviceTag = GetString(Get(symbol, "deviceTag"));
                string visibleName = GetString(Get(symbol, "visibleName"));
                if (String.IsNullOrWhiteSpace(libraryName) || libraryName.Length > 255 || String.IsNullOrWhiteSpace(symbolName) || symbolName.Length > 255 || String.IsNullOrWhiteSpace(deviceTag) || deviceTag.Length > 255) errors.Add("Symbol requires library, symbol and deviceTag as non-empty strings up to 255 characters");
                if (visibleName.Length > 255) errors.Add("Symbol visibleName exceeds 255 characters");
                object rawVariant = Get(symbol, "variant");
                if (rawVariant != null && (!IsInteger(rawVariant) || GetInt(rawVariant) < 0 || GetInt(rawVariant) > 999)) errors.Add("Symbol variant must be an integer from 0 to 999");
                if (!ValidCoordinate(Get(symbol, "xMm")) || !ValidCoordinate(Get(symbol, "yMm"))) errors.Add("Symbol coordinates must be numeric, finite and within +/- 10000 mm");

                object rawPinDesignations = Get(symbol, "pinDesignations");
                if (rawPinDesignations != null && !IsJsonArray(rawPinDesignations))
                    errors.Add("pinDesignations must be an array on page " + number + " for symbol " + deviceTag);
                List<object> pinDesignations = AsList(rawPinDesignations);
                if (pinDesignations.Count > 1024)
                    errors.Add("pinDesignations exceeds 1024 entries on page " + number + " for symbol " + deviceTag);
                HashSet<int> designationIndexes = new HashSet<int>();
                foreach (object pinDesignationObj in pinDesignations)
                {
                    Dictionary<string, object> pinDesignation = pinDesignationObj as Dictionary<string, object>;
                    if (pinDesignation == null)
                    {
                        errors.Add("Invalid pin designation entry on page " + number + " for symbol " + deviceTag);
                        continue;
                    }
                    object rawPinIndex = Get(pinDesignation, "pinIndex");
                    int designationIndex = GetInt(rawPinIndex);
                    if (!IsInteger(rawPinIndex) || designationIndex < 0 || designationIndex > 1024)
                        errors.Add("Pin designation index must be a zero-based Function.Pins index from 0 to 1024 on symbol " + deviceTag);
                    else if (!designationIndexes.Add(designationIndex))
                        errors.Add("Duplicate pin designation index " + designationIndex + " on symbol " + deviceTag);
                    string designation = GetString(Get(pinDesignation, "designation"));
                    if (String.IsNullOrWhiteSpace(designation) || designation.Length > 255)
                        errors.Add("Pin designation must contain 1-255 characters on symbol " + deviceTag);
                    if (!IsTrue(Get(pinDesignation, "verified")))
                        errors.Add("Pin designation is not verified on symbol " + deviceTag);
                    object rawPinConfidence = Get(pinDesignation, "confidence");
                    double pinConfidence = GetDouble(rawPinConfidence);
                    if (!IsNumber(rawPinConfidence) || Double.IsNaN(pinConfidence) || Double.IsInfinity(pinConfidence) ||
                        pinConfidence < 0.90 || pinConfidence > 1.0)
                        errors.Add("Pin designation confidence must be a numeric value from 0.90 to 1.00 on symbol " + deviceTag);
                }
            }
            foreach (object textObj in AsList(Get(page, "texts")))
            {
                Dictionary<string, object> text = textObj as Dictionary<string, object>;
                if (text == null) { errors.Add("Invalid text entry on page " + number); continue; }
                if (!IsTrue(Get(text, "verified"))) errors.Add("Text item is not verified on page " + number);
                string textValue = GetString(Get(text, "text"));
                if (String.IsNullOrWhiteSpace(textValue) || textValue.Length > 4096) errors.Add("Text item must contain 1-4096 characters on page " + number);
                object rawHeight = Get(text, "heightMm");
                double textHeight = GetDouble(rawHeight);
                if (!IsNumber(rawHeight) || Double.IsNaN(textHeight) || Double.IsInfinity(textHeight) || textHeight <= 0 || textHeight > 50) errors.Add("Text height must be numeric, > 0 and <= 50 mm");
                if (!ValidCoordinate(Get(text, "xMm")) || !ValidCoordinate(Get(text, "yMm"))) errors.Add("Text coordinates must be finite and within +/- 10000 mm");
            }
            List<object> pageConnections = AsList(Get(page, "connections"));
            HashSet<string> connectionIds = new HashSet<string>(StringComparer.Ordinal);
            int connectionIndex = 0;
            foreach (object connectionObj in pageConnections)
            {
                connectionIndex++;
                Dictionary<string, object> connection = connectionObj as Dictionary<string, object>;
                if (connection == null) { errors.Add("Invalid electrical connection entry on page " + number); continue; }
                string connectionId = GetString(Get(connection, "id"));
                if (String.IsNullOrWhiteSpace(connectionId) || !Regex.IsMatch(connectionId, "^[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}$"))
                    errors.Add("Electrical connection requires a safe id on page " + number);
                else if (!connectionIds.Add(connectionId))
                    errors.Add("Duplicate electrical connection id " + connectionId + " on page " + number);
                if (!IsTrue(Get(connection, "verified")))
                    errors.Add("Electrical connection " + connectionId + " is not verified on page " + number);
                object rawConfidence = Get(connection, "confidence");
                double confidence = GetDouble(rawConfidence);
                if (!IsNumber(rawConfidence) || Double.IsNaN(confidence) || Double.IsInfinity(confidence) || confidence < 0.90 || confidence > 1.0)
                    errors.Add("Electrical connection confidence must be a numeric value from 0.90 to 1.00: " + connectionId);

                Dictionary<string, object> from = Get(connection, "from") as Dictionary<string, object>;
                Dictionary<string, object> to = Get(connection, "to") as Dictionary<string, object>;
                string fromId = GetString(Get(from, "symbolId"));
                string toId = GetString(Get(to, "symbolId"));
                object fromPin = Get(from, "pinIndex");
                object toPin = Get(to, "pinIndex");
                if (from == null || !symbolsById.ContainsKey(fromId))
                    errors.Add("Electrical connection " + connectionId + " references a missing source symbol id on page " + number);
                if (to == null || !symbolsById.ContainsKey(toId))
                    errors.Add("Electrical connection " + connectionId + " references a missing target symbol id on page " + number);
                if (!IsInteger(fromPin) || GetInt(fromPin) < 0 || GetInt(fromPin) > 1024)
                    errors.Add("Electrical connection " + connectionId + " source pinIndex must be a zero-based integer from 0 to 1024");
                if (!IsInteger(toPin) || GetInt(toPin) < 0 || GetInt(toPin) > 1024)
                    errors.Add("Electrical connection " + connectionId + " target pinIndex must be a zero-based integer from 0 to 1024");
                if (fromId == toId && IsInteger(fromPin) && IsInteger(toPin) && GetInt(fromPin) == GetInt(toPin))
                    errors.Add("Electrical connection " + connectionId + " cannot connect a pin to itself");

                object rawWaypoints = Get(connection, "waypoints");
                if (rawWaypoints != null && !IsJsonArray(rawWaypoints))
                    errors.Add("Electrical connection " + connectionId + " waypoints must be an array");
                List<object> waypoints = AsList(rawWaypoints);
                if (waypoints.Count > 998) errors.Add("Electrical connection " + connectionId + " has more than 998 waypoints");
                PointD? previous = null;
                foreach (object waypointObj in waypoints)
                {
                    Dictionary<string, object> waypoint = waypointObj as Dictionary<string, object>;
                    if (waypoint == null || !ValidCoordinate(Get(waypoint, "xMm")) || !ValidCoordinate(Get(waypoint, "yMm")))
                    {
                        errors.Add("Electrical connection " + connectionId + " has an invalid waypoint on page " + number);
                        continue;
                    }
                    PointD current = new PointD(GetDouble(Get(waypoint, "xMm")), GetDouble(Get(waypoint, "yMm")));
                    if (previous.HasValue && Math.Abs(previous.Value.X - current.X) < 0.0001 && Math.Abs(previous.Value.Y - current.Y) < 0.0001)
                        errors.Add("Electrical connection " + connectionId + " has consecutive duplicate waypoints");
                    previous = current;
                }
            }
            bool hasPinDesignations = false;
            foreach (object pageSymbolObj in pageSymbols)
            {
                Dictionary<string, object> pageSymbol = pageSymbolObj as Dictionary<string, object>;
                if (pageSymbol != null && AsList(Get(pageSymbol, "pinDesignations")).Count > 0)
                {
                    hasPinDesignations = true;
                    break;
                }
            }
            if (pageConnections.Count > 0 || hasPinDesignations)
            {
                Project currentProject = new ProjectManager().CurrentProject;
                if (currentProject == null)
                {
                    errors.Add("Page " + number + ": open an EPLAN project before validating native pin-to-pin connections; installed symbol pin indexes cannot be preflighted without a current project.");
                }
                else
                {
                    Dictionary<string, List<Dictionary<string, object>>> pinCatalogs = new Dictionary<string, List<Dictionary<string, object>>>(StringComparer.OrdinalIgnoreCase);
                    foreach (object pageSymbolObj in pageSymbols)
                    {
                        Dictionary<string, object> symbolSpec = pageSymbolObj as Dictionary<string, object>;
                        if (symbolSpec == null) continue;
                        List<object> designations = AsList(Get(symbolSpec, "pinDesignations"));
                        if (designations.Count == 0) continue;
                        string symbolId = GetString(Get(symbolSpec, "id"));
                        string cacheKey = GetString(Get(symbolSpec, "library")) + "\\u001f" +
                                          GetString(Get(symbolSpec, "symbol")) + "\\u001f" +
                                          GetInt(Get(symbolSpec, "variant")).ToString(CultureInfo.InvariantCulture);
                        List<Dictionary<string, object>> functionPins;
                        if (!pinCatalogs.TryGetValue(cacheKey, out functionPins))
                        {
                            try
                            {
                                functionPins = GetInstalledFunctionPinCatalog(currentProject, symbolSpec);
                                pinCatalogs.Add(cacheKey, functionPins);
                            }
                            catch (Exception ex)
                            {
                                errors.Add("Page " + number + ": cannot resolve logical EPLAN Function.Pins for pin designations on " + symbolId + ": " + ex.Message);
                                pinCatalogs.Add(cacheKey, new List<Dictionary<string, object>>());
                                continue;
                            }
                        }
                        foreach (object designationObj in designations)
                        {
                            Dictionary<string, object> designation = designationObj as Dictionary<string, object>;
                            if (designation == null) continue;
                            int pinIndex = GetInt(Get(designation, "pinIndex"));
                            if (pinIndex < 0 || pinIndex >= functionPins.Count)
                                errors.Add("Page " + number + ": pin designation index " + pinIndex +
                                    " is outside the actual EPLAN logical Function.Pins range 0.." + (functionPins.Count - 1) + " for " + symbolId + ".");
                        }
                    }

                    foreach (object connectionObj in pageConnections)
                    {
                        Dictionary<string, object> connection = connectionObj as Dictionary<string, object>;
                        if (connection == null) continue;
                        foreach (string endpointName in new string[] { "from", "to" })
                        {
                            Dictionary<string, object> endpoint = Get(connection, endpointName) as Dictionary<string, object>;
                            if (endpoint == null) continue;
                            string symbolId = GetString(Get(endpoint, "symbolId"));
                            int pinIndex = GetInt(Get(endpoint, "pinIndex"));
                            Dictionary<string, object> symbolSpec;
                            if (!symbolsById.TryGetValue(symbolId, out symbolSpec)) continue;
                            string cacheKey = GetString(Get(symbolSpec, "library")) + "\\u001f" +
                                              GetString(Get(symbolSpec, "symbol")) + "\\u001f" +
                                              GetInt(Get(symbolSpec, "variant")).ToString(CultureInfo.InvariantCulture);
                            List<Dictionary<string, object>> functionPins;
                            if (!pinCatalogs.TryGetValue(cacheKey, out functionPins))
                            {
                                try
                                {
                                    functionPins = GetInstalledFunctionPinCatalog(currentProject, symbolSpec);
                                    pinCatalogs.Add(cacheKey, functionPins);
                                }
                                catch (Exception ex)
                                {
                                    errors.Add("Page " + number + ": cannot resolve logical EPLAN Function.Pins for " + symbolId + ": " + ex.Message);
                                    pinCatalogs.Add(cacheKey, new List<Dictionary<string, object>>());
                                    continue;
                                }
                            }
                            if (pinIndex < 0 || pinIndex >= functionPins.Count)
                                errors.Add("Page " + number + ": connection " + GetString(Get(connection, "id")) +
                                    " pinIndex " + pinIndex + " is outside the actual EPLAN logical Function.Pins range 0.." +
                                    (functionPins.Count - 1) + " for " + symbolId + ".");
                            else if (!Convert.ToBoolean(functionPins[pinIndex]["mappedToSymbolConnPoint"], CultureInfo.InvariantCulture))
                                errors.Add("Page " + number + ": logical Function.Pins[" + pinIndex + "] of " + symbolId +
                                    " has no SymbolConnPoint mapping; it cannot be wired by a graphical route.");
                        }
                    }
                }
            }

            List<object> pageTexts = AsList(Get(page, "texts"));
            List<object> pageLines = AsList(Get(page, "graphicsLines"));
            foreach (object lineObj in pageLines)
            {
                Dictionary<string, object> line = lineObj as Dictionary<string, object>;
                if (line == null) { errors.Add("Invalid graphics line on page " + number); continue; }
                if (!IsTrue(Get(line, "verified"))) errors.Add("Graphical line item is not verified on page " + number);
                List<object> points = AsList(Get(line, "points"));
                if (points.Count < 2) errors.Add("Graphic line needs at least two points on page " + number);
                if (points.Count > 1000) errors.Add("Graphic line cannot contain more than 1000 points on page " + number);
                foreach (object point in points)
                {
                    Dictionary<string, object> p = point as Dictionary<string, object>;
                    if (p == null || !ValidCoordinate(Get(p, "xMm")) || !ValidCoordinate(Get(p, "yMm"))) errors.Add("Invalid graphic line point on page " + number);
                }
            }
            bool sourceImageOnly = IsTrue(Get(page, "sourceImageOnly"));
            if (sourceImageOnly)
            {
                string sourceName = GetString(Get(page, "sourceFile"));
                if (String.IsNullOrWhiteSpace(sourceName) || !String.Equals(sourceName, Path.GetFileName(sourceName), StringComparison.Ordinal))
                    errors.Add("Page " + number + ": sourceImageOnly requires a safe sourceFile filename.");
                else
                {
                    string sourceRoot = Path.GetFullPath(Path.Combine(jobDir, "source")) + Path.DirectorySeparatorChar;
                    string sourcePath = Path.GetFullPath(Path.Combine(jobDir, "source", sourceName));
                    if (!sourcePath.StartsWith(sourceRoot, StringComparison.OrdinalIgnoreCase) || !File.Exists(sourcePath))
                        errors.Add("Page " + number + ": source image file was not found inside this Job.");
                }
                if (GetInt(Get(page, "sourceWidthPx")) <= 0 || GetInt(Get(page, "sourceHeightPx")) <= 0)
                    errors.Add("Page " + number + ": source image pixel dimensions are required.");
                if (pageSymbols.Count + pageTexts.Count + pageLines.Count + pageConnections.Count != 0)
                    errors.Add("Page " + number + ": sourceImageOnly cannot be mixed with vector objects or electrical connections.");
            }
            else if (pageSymbols.Count + pageTexts.Count + pageLines.Count + pageConnections.Count == 0)
                errors.Add("Page " + number + " has no analyzed drawing objects; an empty draft cannot be built as a schematic.");
        }
        return errors;
    }

    private static Dictionary<string, object> ReadModel(string jobDir)
    {
        string file = Path.Combine(jobDir, "model.json");
        if (!File.Exists(file)) throw new FileNotFoundException("model.json not found for this job", file);
        Dictionary<string, object> model = Json.Deserialize<Dictionary<string, object>>(File.ReadAllText(file, Encoding.UTF8));
        if (model == null) throw new InvalidDataException("model.json is not a JSON object");
        return model;
    }

    private static string GetCurrentJobDirectory()
    {
        if (!File.Exists(CurrentJobFile)) throw new FileNotFoundException("current-job.txt was not set by the local Bridge");
        string id = File.ReadAllText(CurrentJobFile, Encoding.UTF8).Trim();
        Guid guid;
        if (!Guid.TryParse(id, out guid)) throw new InvalidDataException("current-job.txt does not contain a valid GUID");
        string jobsRoot = Path.GetFullPath(Path.Combine(Root, "jobs"));
        string jobDir = Path.GetFullPath(Path.Combine(jobsRoot, guid.ToString("D")));
        if (!jobDir.StartsWith(jobsRoot + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException("Invalid job path");
        if (!Directory.Exists(jobDir)) throw new DirectoryNotFoundException("Job directory not found: " + jobDir);
        return jobDir;
    }

    private static Dictionary<string, object> Failure(string stage, Exception ex)
    {
        return new Dictionary<string, object> { { "ok", false }, { "stage", stage }, { "error", ex.GetType().FullName + ": " + ex.Message }, { "detail", ex.ToString() } };
    }
    private static void WriteJson(string path, object value)
    {
        string directory = Path.GetDirectoryName(path);
        Directory.CreateDirectory(directory);
        string temporary = path + ".tmp-" + Guid.NewGuid().ToString("N");
        try
        {
            File.WriteAllText(temporary, Json.Serialize(value), new UTF8Encoding(false));
            if (File.Exists(path))
            {
                try { File.Replace(temporary, path, null); }
                catch
                {
                    File.Delete(path);
                    File.Move(temporary, path);
                }
            }
            else File.Move(temporary, path);
        }
        finally
        {
            try { if (File.Exists(temporary)) File.Delete(temporary); } catch { }
        }
    }
    private static void WriteJsonSafe(string path, object value) { try { WriteJson(path, value); } catch { } }
    private static object Get(object obj, string key)
    {
        Dictionary<string, object> d = obj as Dictionary<string, object>;
        object v;
        return d != null && d.TryGetValue(key, out v) ? v : null;
    }
    private static string GetString(object value) { return value == null ? "" : Convert.ToString(value, CultureInfo.InvariantCulture); }
    private static int GetInt(object value) { int n; return Int32.TryParse(GetString(value), NumberStyles.Integer, CultureInfo.InvariantCulture, out n) ? n : 0; }
    private static double GetDouble(object value) { double n; return Double.TryParse(GetString(value), NumberStyles.Float, CultureInfo.InvariantCulture, out n) ? n : 0.0; }
    private static bool IsTrue(object value) { bool b; return Boolean.TryParse(GetString(value), out b) && b; }
    private static bool IsInteger(object value)
    {
        return value is sbyte || value is byte || value is short || value is ushort ||
               value is int || value is uint || value is long || value is ulong;
    }
    private static bool IsNumber(object value)
    {
        return IsInteger(value) || value is float || value is double || value is decimal;
    }
    private static bool IsJsonArray(object value)
    {
        return value is ArrayList || value is object[];
    }
    private static bool ValidCoordinate(object value)
    {
        if (!IsNumber(value)) return false;
        double n = GetDouble(value);
        return !Double.IsNaN(n) && !Double.IsInfinity(n) && Math.Abs(n) <= 10000.0;
    }
    private static List<object> AsList(object value)
    {
        List<object> list = new List<object>();
        IEnumerable enumerable = value as IEnumerable;
        if (enumerable == null || value is string) return list;
        foreach (object item in enumerable) list.Add(item);
        return list;
    }
    private static string SafeProjectName(string value)
    {
        string safe = Regex.Replace(value ?? "", "[^A-Za-z0-9 _-]", "_").Trim();
        if (safe.Length == 0) throw new InvalidOperationException("Project name becomes empty after sanitization.");
        if (safe.Length > 64) safe = safe.Substring(0, 64).Trim();
        return safe;
    }
}
