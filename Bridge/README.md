# EPLAN P8 2022 Bridge (integrated component)

This Bridge is a local component of the `imageToEplan` application. For normal use, do not configure or start it manually. Run the root `RUN.bat`; it creates `Bridge\bin\bridge.config.json`, compiles the Bridge and Add-in, connects to EPLAN, registers the Add-in, verifies capabilities, and starts the FastAPI service.

- Bridge source: `src/Program.cs`
- Build helper: `Build.bat`
- Runtime files and private config: `bin\` (ignored by Git)
- Local listener: `127.0.0.1:8765`

The Bridge exposes only fixed allow-listed Image-to-Project actions. Generic arbitrary EPLAN Action execution remains disabled. See the root `README_FA.md` for the integrated workflow.
