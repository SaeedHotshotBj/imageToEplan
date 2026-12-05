using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Reflection;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;

namespace Eplan2022Bridge
{
    internal static class Program
    {
        private static readonly JavaScriptSerializer Json = CreateJsonSerializer();
        private static JavaScriptSerializer CreateJsonSerializer()
        {
            JavaScriptSerializer serializer = new JavaScriptSerializer();
            serializer.MaxJsonLength = 50 * 1024 * 1024;
            serializer.RecursionLimit = 256;
            return serializer;
        }
        private static readonly object EplanGate = new object();
        private static readonly object LogGate = new object();
        private static string _baseDir;
        private static string _binDir;
        private static string _imageProjectAddinPath;
        private static string _token;
        private static int _listenPort = 8765;
        private static int _eplanPort = 49152;
        private static object _eplanClient;
        private static Type _eplanClientType;
        private static bool _connected;
        private static TcpListener _listener;
        private static readonly object ImageProjectGate = new object();

        private static int Main(string[] args)
        {
            _baseDir = AppDomain.CurrentDomain.BaseDirectory;
            try
            {
                LoadConfig();
                if (String.IsNullOrWhiteSpace(_token) || _token.Length < 32)
                    throw new InvalidOperationException("API token is missing or too short. Run Configure.bat again.");
                if (String.IsNullOrWhiteSpace(_binDir) || !Directory.Exists(_binDir))
                    throw new DirectoryNotFoundException("EPLAN Bin folder is not configured or does not exist.");

                AppDomain.CurrentDomain.AssemblyResolve += ResolveEplanAssembly;
                string remoteClientDll = Path.Combine(_binDir, "Eplan.EplApi.RemoteClientu.dll");
                if (!File.Exists(remoteClientDll))
                    throw new FileNotFoundException("EPLAN 2022 Remote Client DLL was not found in the configured Bin folder.", remoteClientDll);

                Log("Bridge startup. Listen=127.0.0.1:" + _listenPort + ", EPLAN port=" + _eplanPort + ".");
                _listener = new TcpListener(IPAddress.Loopback, _listenPort);
                _listener.Start(20);
                Console.WriteLine("EPLAN 2022 Bridge is listening at http://127.0.0.1:" + _listenPort + "/");
                Console.WriteLine("EPLAN Bin: " + _binDir);
                Console.WriteLine("Generic EPLAN action execution: permanently disabled.");
                Console.WriteLine("Press Ctrl+C to stop.");

                while (true)
                {
                    TcpClient tcp = _listener.AcceptTcpClient();
                    ThreadPool.QueueUserWorkItem(HandleClient, tcp);
                }
            }
            catch (Exception ex)
            {
                Log("FATAL: " + ex);
                Console.Error.WriteLine("ERROR: " + ex.Message);
                Console.Error.WriteLine("See bridge.log for details.");
                return 1;
            }
        }

        private static void LoadConfig()
        {
            string path = Path.Combine(_baseDir, "bridge.config.json");
            if (!File.Exists(path))
                throw new FileNotFoundException("bridge.config.json was not found. Run Configure.bat first.", path);
            Dictionary<string, object> cfg = Json.Deserialize<Dictionary<string, object>>(File.ReadAllText(path, Encoding.UTF8));
            _binDir = ReadString(cfg, "eplanBin", "");
            _imageProjectAddinPath = ReadString(cfg, "imageProjectAddinPath", "");
            _token = ReadString(cfg, "token", "");
            _listenPort = ReadInt(cfg, "listenPort", 8765);
            _eplanPort = ReadInt(cfg, "eplanPort", 49152);
            object legacyActionToggle;
            bool legacyEnabled;
            if (cfg.TryGetValue("executeActions", out legacyActionToggle) &&
                Boolean.TryParse(Convert.ToString(legacyActionToggle), out legacyEnabled) && legacyEnabled)
                throw new InvalidOperationException("Unsafe legacy setting executeActions=true is not supported. Remove it; arbitrary EPLAN actions are permanently disabled.");
            if (_listenPort < 1024 || _listenPort > 65535) throw new InvalidOperationException("listenPort must be between 1024 and 65535.");
            if (_eplanPort < 1 || _eplanPort > 65535) throw new InvalidOperationException("eplanPort is invalid.");
        }

        private static string ReadString(Dictionary<string, object> d, string key, string fallback)
        {
            object value;
            return d.TryGetValue(key, out value) && value != null ? Convert.ToString(value) : fallback;
        }

        private static int ReadInt(Dictionary<string, object> d, string key, int fallback)
        {
            object value;
            int result;
            return d.TryGetValue(key, out value) && Int32.TryParse(Convert.ToString(value), out result) ? result : fallback;
        }

        private static Assembly ResolveEplanAssembly(object sender, ResolveEventArgs args)
        {
            try
            {
                string simpleName = new AssemblyName(args.Name).Name + ".dll";
                string candidate = Path.Combine(_binDir, simpleName);
                if (File.Exists(candidate)) return Assembly.LoadFrom(candidate);
            }
            catch { }
            return null;
        }

        private sealed class HttpRequestData
        {
            public string Method;
            public string Path;
            public Dictionary<string, string> Headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            public string Body;
        }

        private static void HandleClient(object state)
        {
            TcpClient tcp = (TcpClient)state;
            try
            {
                using (tcp)
                using (NetworkStream stream = tcp.GetStream())
                {
                    tcp.ReceiveTimeout = 15000;
                    tcp.SendTimeout = 15000;
                    try
                    {
                        HttpRequestData request = ReadRequest(stream);
                        if (request == null) return;
                        string suppliedToken = "";
                        string auth;
                        if (request.Headers.TryGetValue("Authorization", out auth) && auth.StartsWith("Bearer ", StringComparison.OrdinalIgnoreCase))
                            suppliedToken = auth.Substring(7).Trim();
                        if (!FixedEquals(_token, suppliedToken))
                        {
                            WriteResponse(stream, 401, new Dictionary<string, object> { { "ok", false }, { "error", "Unauthorized. Supply Authorization: Bearer <token>." } });
                            return;
                        }

                        object result = Route(request);
                        WriteResponse(stream, 200, result);
                    }
                    catch (HttpInputException ex)
                    {
                        try { WriteResponse(stream, ex.StatusCode, new Dictionary<string, object> { { "ok", false }, { "error", ex.Message } }); } catch { }
                    }
                    catch (Exception ex)
                    {
                        Log("HTTP handler error: " + ex);
                        try { WriteResponse(stream, 500, new Dictionary<string, object> { { "ok", false }, { "error", "Internal bridge error. See bridge.log." } }); } catch { }
                    }
                }
            }
            catch (Exception ex)
            {
                Log("Client socket error: " + ex.Message);
                try { tcp.Close(); } catch { }
            }
        }

        private sealed class HttpInputException : Exception
        {
            public int StatusCode;
            public HttpInputException(int code, string message) : base(message) { StatusCode = code; }
        }

        private static HttpRequestData ReadRequest(NetworkStream stream)
        {
            const int MaxHeaderBytes = 16384;
            const int MaxBodyBytes = 1024 * 1024;
            byte[] delimiter = new byte[] { 13, 10, 13, 10 };
            MemoryStream headerBuffer = new MemoryStream();
            int matched = 0;
            DateTime requestDeadline = DateTime.UtcNow.AddSeconds(20);
            try
            {
                while (headerBuffer.Length < MaxHeaderBytes)
                {
                    if (DateTime.UtcNow > requestDeadline) throw new HttpInputException(408, "HTTP headers exceeded the 20 second total receive limit.");
                    int b = stream.ReadByte();
                    if (b < 0) return null;
                    headerBuffer.WriteByte((byte)b);
                    if (b == delimiter[matched]) matched++;
                    else matched = (b == delimiter[0]) ? 1 : 0;
                    if (matched == delimiter.Length) break;
                }
            }
            catch (IOException ex)
            {
                throw new HttpInputException(408, "Timed out while receiving HTTP headers: " + ex.Message);
            }
            if (matched != delimiter.Length)
                throw new HttpInputException(431, "HTTP headers are missing their terminator or exceed 16 KB.");

            string headerText = Encoding.ASCII.GetString(headerBuffer.ToArray(), 0, (int)headerBuffer.Length - 4);
            string[] lines = headerText.Split(new string[] { "\r\n" }, StringSplitOptions.None);
            if (lines.Length == 0) throw new HttpInputException(400, "Invalid HTTP request.");
            string[] first = lines[0].Split(new char[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
            if (first.Length != 3 || (!String.Equals(first[2], "HTTP/1.1", StringComparison.OrdinalIgnoreCase) && !String.Equals(first[2], "HTTP/1.0", StringComparison.OrdinalIgnoreCase)))
                throw new HttpInputException(400, "Invalid HTTP request line.");

            HttpRequestData req = new HttpRequestData();
            req.Method = first[0].ToUpperInvariant();
            if (req.Method != "GET" && req.Method != "POST")
                throw new HttpInputException(405, "Only GET and POST are supported.");
            if (String.IsNullOrEmpty(first[1]) || first[1][0] != '/' || first[1].IndexOf('\r') >= 0 || first[1].IndexOf('\n') >= 0)
                throw new HttpInputException(400, "Only origin-form request paths are supported.");
            req.Path = first[1].Split('?')[0];

            for (int i = 1; i < lines.Length; i++)
            {
                if (String.IsNullOrEmpty(lines[i])) continue;
                int colon = lines[i].IndexOf(':');
                if (colon <= 0) throw new HttpInputException(400, "Malformed HTTP header.");
                string name = lines[i].Substring(0, colon).Trim();
                string value = lines[i].Substring(colon + 1).Trim();
                if (name.Length == 0 || name.IndexOfAny(new char[] { ' ', '\t', '\r', '\n' }) >= 0)
                    throw new HttpInputException(400, "Invalid HTTP header name.");
                if (req.Headers.ContainsKey(name))
                    throw new HttpInputException(400, "Duplicate HTTP header: " + name);
                req.Headers.Add(name, value);
            }

            if (req.Headers.ContainsKey("Transfer-Encoding"))
                throw new HttpInputException(400, "Transfer-Encoding is not supported; use Content-Length.");
            int contentLength = 0;
            string lengthText;
            if (req.Headers.TryGetValue("Content-Length", out lengthText))
            {
                if (!Int32.TryParse(lengthText, System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out contentLength))
                    throw new HttpInputException(400, "Invalid Content-Length header.");
            }
            if (contentLength < 0 || contentLength > MaxBodyBytes)
                throw new HttpInputException(413, "Request body exceeds 1 MB.");

            byte[] body = new byte[contentLength];
            int offset = 0;
            try
            {
                while (offset < contentLength)
                {
                    if (DateTime.UtcNow > requestDeadline) throw new HttpInputException(408, "HTTP body exceeded the 20 second total receive limit.");
                    int read = stream.Read(body, offset, contentLength - offset);
                    if (read <= 0) throw new HttpInputException(400, "Incomplete request body.");
                    offset += read;
                }
            }
            catch (IOException ex)
            {
                throw new HttpInputException(408, "Timed out while receiving HTTP body: " + ex.Message);
            }
            try { req.Body = new UTF8Encoding(false, true).GetString(body); }
            catch (DecoderFallbackException) { throw new HttpInputException(400, "Request body must be valid UTF-8."); }
            return req;
        }

        private static object Route(HttpRequestData req)
        {
            if (req.Method == "GET" && req.Path == "/health")
            {
                return new Dictionary<string, object> {
                    { "ok", true }, { "service", "EPLAN 2022 Bridge" }, { "bind", "127.0.0.1" },
                    { "listenPort", _listenPort }, { "eplanPort", _eplanPort },
                    { "eplanBinConfigured", Directory.Exists(_binDir) },
                    { "remoteClientDllFound", File.Exists(Path.Combine(_binDir, "Eplan.EplApi.RemoteClientu.dll")) },
                    { "packageRoot", Path.GetFullPath(Path.Combine(_baseDir, "..", "..")) },
                    { "executeActionsEnabled", false }
                };
            }
            if (req.Method == "GET" && req.Path == "/eplan/status") return GetEplanStatus();
            if (req.Method == "POST" && req.Path == "/eplan/connect") return ConnectEplan();
            if (req.Method == "POST" && req.Path == "/eplan/disconnect") return DisconnectEplan();
            // This bridge exposes only the narrow, allow-listed Image-to-Project workflow.
            if (req.Method == "POST" && req.Path == "/image-project/register-addon")
                return RegisterImageProjectAddin(req.Body);
            if (req.Method == "GET" && req.Path == "/image-project/capabilities")
                return RunImageProjectAction("", "EplanImageProjectCapabilities", "capabilities.json", false, 30);
            if (req.Method == "GET" && req.Path == "/image-project/symbol-pins")
                return RunImageProjectAction("", "EplanImageProjectCapabilities", "capabilities.json", false, 45);
            if (req.Method == "POST" && req.Path == "/image-project/validate")
                return RunImageProjectAction(req.Body, "EplanImageProjectValidate", "validation.json", true, 60);
            if (req.Method == "POST" && req.Path == "/image-project/build")
                return RunImageProjectAction(req.Body, "EplanImageProjectBuild", "result.json", true, 600);
            throw new HttpInputException(404, "Route not found.");
        }

        private static object GetEplanStatus()
        {
            bool portOpen = IsPortOpen("127.0.0.1", _eplanPort, 500);
            int eplanProcessCount = CountProcesses("eplan") + CountProcesses("w3u");
            lock (EplanGate)
            {
                return new Dictionary<string, object> {
                    { "ok", true }, { "connectedByBridge", _connected }, { "eplanPort", _eplanPort },
                    { "eplanPortListening", portOpen }, { "eplanProcessCount", eplanProcessCount },
                    { "executeActionsEnabled", false },
                    { "hint", portOpen ? "EPLAN remoting port is listening." : "No EPLAN remoting listener detected on the configured port. Start EPLAN normally (not with /NoRemoting) and verify the port." }
                };
            }
        }

        private static int CountProcesses(string name)
        {
            try { return Process.GetProcessesByName(name).Length; } catch { return 0; }
        }

        private static bool IsPortOpen(string host, int port, int timeoutMs)
        {
            try
            {
                using (TcpClient tcp = new TcpClient())
                {
                    IAsyncResult ar = tcp.BeginConnect(host, port, null, null);
                    using (WaitHandle wh = ar.AsyncWaitHandle)
                    {
                        if (!wh.WaitOne(timeoutMs, false)) return false;
                    }
                    tcp.EndConnect(ar);
                    return true;
                }
            }
            catch { return false; }
        }

        private static object ConnectEplan()
        {
            lock (EplanGate)
            {
                if (_connected) return new Dictionary<string, object> { { "ok", true }, { "connected", true }, { "message", "Bridge is already connected to EPLAN." } };
                if (!IsPortOpen("127.0.0.1", _eplanPort, 800))
                    return new Dictionary<string, object> { { "ok", false }, { "connected", false }, { "error", "EPLAN remoting port is not listening. Start EPLAN 2022 normally and check the configured port." } };
                try
                {
                    string dll = Path.Combine(_binDir, "Eplan.EplApi.RemoteClientu.dll");
                    Assembly asm = Assembly.LoadFrom(dll);
                    _eplanClientType = asm.GetType("Eplan.EplApi.RemoteClient.EplanRemoteClient", true);
                    _eplanClient = Activator.CreateInstance(_eplanClientType);
                    MethodInfo connect = _eplanClientType.GetMethod("Connect", new Type[] { typeof(string), typeof(string) });
                    if (connect == null) throw new MissingMethodException("EplanRemoteClient.Connect(string,string) was not found.");
                    connect.Invoke(_eplanClient, new object[] { "localhost", _eplanPort.ToString() });
                    PropertyInfo sync = _eplanClientType.GetProperty("SynchronousMode");
                    if (sync != null && sync.CanWrite) sync.SetValue(_eplanClient, true, null);
                    _connected = true;
                    Log("Connected to EPLAN Remote Client on port " + _eplanPort + ".");
                    return new Dictionary<string, object> { { "ok", true }, { "connected", true }, { "message", "EPLAN Remote Client connection established." } };
                }
                catch (Exception ex)
                {
                    _connected = false;
                    _eplanClient = null;
                    Exception root = Unwrap(ex);
                    Log("Connect failed: " + root);
                    return new Dictionary<string, object> { { "ok", false }, { "connected", false }, { "error", root.Message }, { "type", root.GetType().FullName } };
                }
            }
        }

        private static object DisconnectEplan()
        {
            lock (EplanGate)
            {
                try
                {
                    if (_eplanClient != null)
                    {
                        MethodInfo disconnect = _eplanClientType.GetMethod("Disconnect", Type.EmptyTypes);
                        if (disconnect != null) disconnect.Invoke(_eplanClient, null);
                        MethodInfo dispose = _eplanClientType.GetMethod("Dispose", Type.EmptyTypes);
                        if (dispose != null) dispose.Invoke(_eplanClient, null);
                    }
                    _eplanClient = null;
                    _eplanClientType = null;
                    _connected = false;
                    Log("Disconnected from EPLAN.");
                    return new Dictionary<string, object> { { "ok", true }, { "connected", false } };
                }
                catch (Exception ex)
                {
                    Exception root = Unwrap(ex);
                    Log("Disconnect warning: " + root);
                    _eplanClient = null;
                    _eplanClientType = null;
                    _connected = false;
                    return new Dictionary<string, object> { { "ok", false }, { "error", root.Message } };
                }
            }
        }

        // Registers only this known Image-to-Project add-in from the fixed package folder.
        private static object RegisterImageProjectAddin(string body)
        {
            Dictionary<string, object> payload;
            try { payload = Json.Deserialize<Dictionary<string, object>>(body); }
            catch { return new Dictionary<string, object> { { "ok", false }, { "error", "Body must be valid JSON containing dllPath." } }; }
            object raw;
            string dllPath = payload != null && payload.TryGetValue("dllPath", out raw) && raw != null ? Convert.ToString(raw) : "";
            string packageRoot = Path.GetFullPath(Path.Combine(_baseDir, "..", ".."));
            string expected = Path.GetFullPath(Path.Combine(packageRoot, "AddIn", "bin", "Eplan.ImageProject.Addin.dll"));
            string configured;
            string supplied;
            try { configured = Path.GetFullPath(_imageProjectAddinPath); } catch { configured = ""; }
            try { supplied = Path.GetFullPath(dllPath); } catch { supplied = ""; }
            if (String.IsNullOrWhiteSpace(configured) || !String.Equals(configured, expected, StringComparison.OrdinalIgnoreCase) ||
                !String.Equals(supplied, expected, StringComparison.OrdinalIgnoreCase))
                return new Dictionary<string, object> { { "ok", false }, { "error", "Only the Add-in DLL in this cloned imageToEplan package can be registered." }, { "expectedDllPath", expected } };
            string pendingDll = Path.Combine(Path.GetDirectoryName(expected), "pending", Path.GetFileName(expected));
            if (!File.Exists(expected) && !File.Exists(pendingDll))
                return new Dictionary<string, object> { { "ok", false }, { "error", "Image-to-Project Add-in DLL was not found in either the registered or staging location." }, { "dllPath", expected }, { "pendingDllPath", pendingDll } };
            lock (EplanGate)
            {
                if (!_connected || _eplanClient == null)
                    return new Dictionary<string, object> { { "ok", false }, { "error", "Bridge is not connected to EPLAN." } };
                try
                {
                    MethodInfo execute = _eplanClientType.GetMethod("ExecuteAction", new Type[] { typeof(string) });
                    if (execute == null) throw new MissingMethodException("EplanRemoteClient.ExecuteAction(string) was not found.");
                    const string assemblyTitle = "Eplan.ImageProject.Addin";
                    try { execute.Invoke(_eplanClient, new object[] { "EplApiModuleAction /unregister:\"" + assemblyTitle + "\"" }); }
                    catch (Exception ex) { Log("Previous Image-to-Project add-in unregister skipped: " + Unwrap(ex).Message); }

                    // Compile to a separate directory so a loaded EPLAN add-in DLL is never overwritten
                    // while csc.exe is running. Swap the staged binary only after the unregister action.
                    string pending = Path.Combine(Path.GetDirectoryName(expected), "pending", Path.GetFileName(expected));
                    if (File.Exists(pending))
                    {
                        try
                        {
                            File.Copy(pending, expected, true);
                            File.Delete(pending);
                            Log("Staged Image-to-Project add-in binary promoted to the registered path.");
                        }
                        catch (Exception swapError)
                        {
                            throw new IOException("Could not replace the registered add-in DLL. EPLAN may still hold the previous module in memory. Save work, close EPLAN, and run RUN.bat again. Details: " + swapError.Message, swapError);
                        }
                    }
                    object callResult = execute.Invoke(_eplanClient, new object[] { "EplApiModuleAction /register:\"" + expected + "\"" });
                    bool accepted = !(callResult is bool) || (bool)callResult;
                    Log("Image-to-Project add-in registration accepted=" + accepted + "; path=" + expected);
                    return new Dictionary<string, object> {
                        { "ok", accepted }, { "registered", accepted }, { "dllPath", expected },
                        { "assemblyTitle", assemblyTitle }, { "executeActionsEnabled", false },
                        { "message", "Registration request submitted. The capabilities action must be called next to verify that the add-in actually loaded." }
                    };
                }
                catch (Exception ex)
                {
                    Exception root = Unwrap(ex);
                    Log("Image-to-Project add-in registration failed: " + root);
                    return new Dictionary<string, object> { { "ok", false }, { "error", root.Message }, { "type", root.GetType().FullName } };
                }
            }
        }

        // The caller cannot select arbitrary EPLAN actions. Each route maps to one compiled-in action name.
        private static object RunImageProjectAction(string body, string actionName, string resultFileName, bool needsJob, int timeoutSeconds)
        {
            string root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "EPLAN_ImageToProject");
            string jobDirectory = "";
            string resultPath;
            string jobId = "";
            if (needsJob)
            {
                Dictionary<string, object> payload;
                try { payload = Json.Deserialize<Dictionary<string, object>>(body); }
                catch { return new Dictionary<string, object> { { "ok", false }, { "error", "Body must be valid JSON containing jobId." } }; }
                object raw;
                jobId = payload != null && payload.TryGetValue("jobId", out raw) && raw != null ? Convert.ToString(raw) : "";
                Guid parsed;
                if (!Guid.TryParse(jobId, out parsed))
                    return new Dictionary<string, object> { { "ok", false }, { "error", "jobId must be a GUID." } };
                jobId = parsed.ToString("D");
                jobDirectory = Path.GetFullPath(Path.Combine(root, "jobs", jobId));
                string jobsRoot = Path.GetFullPath(Path.Combine(root, "jobs")) + Path.DirectorySeparatorChar;
                if (!jobDirectory.StartsWith(jobsRoot, StringComparison.OrdinalIgnoreCase))
                    return new Dictionary<string, object> { { "ok", false }, { "error", "Invalid job directory." } };
                if (!File.Exists(Path.Combine(jobDirectory, "model.json")))
                    return new Dictionary<string, object> { { "ok", false }, { "error", "The engineering model (model.json) was not found." }, { "jobId", jobId } };
                resultPath = Path.Combine(jobDirectory, resultFileName);
            }
            else resultPath = Path.Combine(root, resultFileName);

            lock (ImageProjectGate)
            lock (EplanGate)
            {
                if (!_connected || _eplanClient == null)
                    return new Dictionary<string, object> { { "ok", false }, { "error", "Bridge is not connected to EPLAN." } };
                try
                {
                    Directory.CreateDirectory(root);
                    if (needsJob)
                        File.WriteAllText(Path.Combine(root, "current-job.txt"), jobId, new UTF8Encoding(false));
                    if (File.Exists(resultPath)) File.Delete(resultPath);
                    MethodInfo execute = _eplanClientType.GetMethod("ExecuteAction", new Type[] { typeof(string) });
                    if (execute == null) throw new MissingMethodException("EplanRemoteClient.ExecuteAction(string) was not found.");
                    object callResult = execute.Invoke(_eplanClient, new object[] { actionName });
                    bool accepted = !(callResult is bool) || (bool)callResult;

                    // An EPLAN IEplAction may return false after successfully writing a
                    // validation/build report (for example, when the model is invalid).
                    // Do not confuse the action's business result with dispatch failure:
                    // always read the fixed result file first, and only report dispatch
                    // failure when EPLAN produced no result at all.
                    if (!accepted)
                        Log("EPLAN ExecuteAction returned false for " + actionName + "; checking its result report before classifying the call.");

                    DateTime deadline = DateTime.UtcNow.AddSeconds(timeoutSeconds);
                    while (DateTime.UtcNow < deadline && !File.Exists(resultPath)) Thread.Sleep(150);
                    if (!File.Exists(resultPath))
                        return new Dictionary<string, object> {
                            { "ok", false }, { "action", actionName }, { "actionAccepted", accepted },
                            { "error", accepted
                                ? "EPLAN did not produce the expected result file. Confirm the Image-to-Project add-in is loaded; inspect EPLAN system messages and bridge.log."
                                : "EPLAN ExecuteAction returned false and no result report was produced. Confirm the Image-to-Project add-in is loaded; inspect EPLAN system messages and bridge.log." },
                            { "jobId", jobId }, { "executeActionsEnabled", false }
                        };
                    object dataObject = Json.DeserializeObject(File.ReadAllText(resultPath, Encoding.UTF8));
                    Dictionary<string, object> data = dataObject as Dictionary<string, object>;
                    if (data == null) return new Dictionary<string, object> { { "ok", false }, { "error", "EPLAN result file is not a JSON object." }, { "action", actionName } };
                    data["bridgeAction"] = actionName;
                    data["bridgeActionAccepted"] = accepted;
                    data["executeActionsEnabled"] = false;
                    if (needsJob) data["jobId"] = jobId;
                    Log("Image-to-Project action executed: " + actionName + "; accepted=" + accepted + "; job=" + jobId);
                    return data;
                }
                catch (Exception ex)
                {
                    Exception rootEx = Unwrap(ex);
                    Log("Image-to-Project action failed: " + actionName + ": " + rootEx);
                    return new Dictionary<string, object> { { "ok", false }, { "error", rootEx.Message }, { "type", rootEx.GetType().FullName }, { "action", actionName } };
                }
            }
        }

        private static Exception Unwrap(Exception ex)
        {
            while (ex is TargetInvocationException && ex.InnerException != null) ex = ex.InnerException;
            return ex;
        }

        private static bool FixedEquals(string a, string b)
        {
            if (a == null || b == null) return false;
            int diff = a.Length ^ b.Length;
            int max = Math.Max(a.Length, b.Length);
            for (int i = 0; i < max; i++)
            {
                char ca = i < a.Length ? a[i] : (char)0;
                char cb = i < b.Length ? b[i] : (char)0;
                diff |= ca ^ cb;
            }
            return diff == 0;
        }

        private static void WriteResponse(NetworkStream stream, int status, object value)
        {
            string json = Json.Serialize(value);
            byte[] bytes = Encoding.UTF8.GetBytes(json);
            string label = status == 200 ? "OK" : status == 400 ? "Bad Request" : status == 401 ? "Unauthorized" : status == 404 ? "Not Found" : status == 405 ? "Method Not Allowed" : status == 408 ? "Request Timeout" : status == 413 ? "Payload Too Large" : status == 431 ? "Request Header Fields Too Large" : "Internal Server Error";
            string headers = "HTTP/1.1 " + status + " " + label + "\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: " + bytes.Length + "\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n";
            byte[] head = Encoding.ASCII.GetBytes(headers);
            stream.Write(head, 0, head.Length);
            stream.Write(bytes, 0, bytes.Length);
            stream.Flush();
        }

        private static void Log(string message)
        {
            try
            {
                lock (LogGate)
                {
                    string path = Path.Combine(_baseDir ?? AppDomain.CurrentDomain.BaseDirectory, "bridge.log");
                    File.AppendAllText(path, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff") + " " + message + Environment.NewLine, Encoding.UTF8);
                }
            }
            catch { }
        }
    }
}
