# imageToEplan — EPLAN P8 2022

This repository provides a **Windows-local, one-button EPLAN integration** for receiving electrical drawing photos and creating a new native EPLAN P8 project (`.elk` plus `.edb`) from a reviewed engineering model.

## Important scope statement

The project currently implements the local image intake, FastAPI service, fixed/allow-listed Bridge routes, and an EPLAN 2022 Add-in that creates Circuit pages, symbol-backed functions, text, and verified graphic lines. It does **not** yet perform reliable automatic electrical-schematic recognition from pixels, and it does **not** write native pin-to-pin electrical connections. Therefore, a folder of photos is not yet converted unattended into a complete, electrically connected schematic. Empty/unreviewed drafts are intentionally blocked from Build.

## Windows startup

1. Install EPLAN Electric P8 2022, Python 3.11+ (including `py.exe`), Git, and the .NET Framework 4.x C# compiler.
2. Clone this repository. The verified `imageToEplan_source_bundle.zip` bootstrap archive is included in the repository root. Run `RESTORE_SOURCE.bat` once; its SHA-256 is checked before extraction. It restores the API, Bridge, Add-in, tests, and UI sources.
3. Run `SEND_TO_GIT.bat` once after restoration to commit and push the expanded source tree. The bootstrap ZIP is already tracked and should remain unchanged.
4. Double-click `RUN.bat`. If EPLAN is not already running, the launcher attempts to start `W3u.exe` or `Eplan.exe` from its selected `Bin` folder. EPLAN sign-in, activation or workspace prompts may need manual interaction.
5. On first startup, choose the EPLAN `Bin` folder when requested. It must contain `Eplan.EplApi.RemoteClientu.dll`.
6. The launcher builds the Bridge and stages the Add-in against the installed EPLAN DLLs, connects to EPLAN, registers the Add-in, verifies its capabilities action, prepares the local FastAPI environment and opens `http://127.0.0.1:8787/`.
7. In Edge/Chrome choose the Windows folder containing the drawing photos, or choose individual files / a ZIP archive. The browser uploads up to 150 source images into a local Job.
8. Complete and review the engineering JSON model, upload it, validate it, and request Build. The resulting `.elk` and `.edb` are written under `Documents\EPLAN_ImageToProject\Output\<ProjectName>`.

See [README_FA.md](README_FA.md) for the full Persian workflow and [docs/RELEASE_NOTES_FA.md](docs/RELEASE_NOTES_FA.md) for the latest validation scope and known limitations.

## Repository scripts

- `RESTORE_SOURCE.bat` — verify and extract the complete source-bundle bootstrap archive.
- `RUN.bat` — build/start local Bridge, compile/register Add-in, start API and open the UI.
- `GET_FROM_GIT.bat` — safe fast-forward pull; refuses to overwrite a dirty working tree.
- `SEND_TO_GIT.bat` — stage, commit and push changes; local secrets/runtime files are ignored.
- `Run-All.ps1` — detailed setup with `RUN-ALL.log` diagnostics.

## Local endpoints

- UI: `http://127.0.0.1:8787/`
- FastAPI Swagger: `http://127.0.0.1:8787/docs`
- Bridge: `http://127.0.0.1:8765` (loopback only; do not expose publicly)

## Security

The generic arbitrary EPLAN action route does not exist in this Bridge; only fixed allow-listed Image-to-Project endpoints are exposed. Keep `API_ACCESS.txt`, `api/api-token.txt`, `api/api_config.json`, and `Bridge/bin/bridge.config.json` private. Both API and Bridge bind to loopback.

## Validation

Python tests run with `python -m pytest -q`. The CI workflow runs them on pushes and pull requests. The Add-in must be compiled and tested on the actual Windows/EPLAN 2022 installation; this repository cannot certify that EPLAN runtime test from a non-Windows environment.
