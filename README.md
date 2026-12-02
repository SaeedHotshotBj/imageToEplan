# imageToEPLAN — EPLAN P8 2022

This repository provides a Windows-local application for receiving electrical drawing photos, validating a reviewed engineering model, and creating a new native EPLAN P8 project (`.elk` plus `.edb`).

## Important scope statement

The current release implements local image intake, FastAPI job management, a fixed/allow-listed Bridge, and an EPLAN 2022 Add-in that creates Circuit pages, symbol-backed functions, text and verified graphical lines. It does **not** yet perform reliable automatic electrical-schematic recognition from pixels, and it does **not** create native pin-to-pin electrical connections. Therefore, selecting a folder of photos does not yet convert it unattended into a complete, electrically connected schematic. Empty/unreviewed drafts are intentionally blocked from Build.

## Windows startup

1. Install EPLAN Electric P8 2022, Python 3.11+ (including `py.exe`), Git, and the .NET Framework 4.x C# compiler.
2. Double-click `RUN.bat`. If EPLAN is not running, the launcher attempts to start `W3u.exe` or `Eplan.exe`; sign-in, activation or workspace prompts may need manual interaction.
3. On first startup, choose the EPLAN `Bin` folder when requested. It must contain `Eplan.EplApi.RemoteClientu.dll`.
4. The launcher builds the local Bridge and Add-in, connects to EPLAN, verifies the Add-in capabilities action, prepares FastAPI and opens `http://127.0.0.1:8787/`.
5. In Edge/Chrome choose the Windows folder containing the drawing photos, or choose individual files / a ZIP archive. Up to 150 source images are uploaded into a local Job.
6. Complete and review the engineering JSON model, upload it, validate it, and request Build. The resulting `.elk` and `.edb` are written under `Documents\\EPLAN_ImageToProject\\Output\\<ProjectName>`.

See [README_FA.md](README_FA.md) for the full Persian workflow.

## Repository scripts

- `RUN.bat` — build/start the local Bridge, compile/register the Add-in, start the API and open the UI.
- `GET_FROM_GIT.bat` — safe fast-forward pull; refuses to overwrite a dirty working tree.
- `SEND_TO_GIT.bat` — stage, commit and push changes; local secrets and image/project files are blocked.
- `Run-All.ps1` — detailed setup with `RUN-ALL.log` diagnostics.

## Local endpoints

- UI: `http://127.0.0.1:8787/`
- FastAPI Swagger: `http://127.0.0.1:8787/docs`
- Bridge: `http://127.0.0.1:8765` (loopback only; do not expose publicly)

## Security

Generic arbitrary EPLAN Action execution remains disabled (`executeActions=false`). Keep `API_ACCESS.txt`, `api/api-token.txt`, `api/api_config.json`, and `Bridge/bin/bridge.config.json` private. Both API and Bridge bind to loopback.

## Validation

Python tests run with `python -m pytest -q`; GitHub Actions runs them on pushes and pull requests. The Add-in must be compiled and tested on the actual Windows/EPLAN 2022 installation. This repository cannot certify that EPLAN runtime test from a non-Windows environment.
