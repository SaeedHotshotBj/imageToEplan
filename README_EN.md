# imageToEplan — EPLAN P8 2022

A local Windows application foundation that receives drawing images, maintains engineering jobs, validates a reviewed JSON model, and invokes an EPLAN Electric P8 2022 Add-in to create a new `.elk` project and `.edb` database.

## Current limitations

Automatic semantic interpretation of electrical schematics from image pixels is **not implemented**. Native electrical Pin-to-Pin connection creation is also **not implemented**. The first writer supports Circuit pages, symbol-backed functions, text and graphic lines. Empty or unverified models are rejected. Do not treat graphic lines as electrical connections.

## Quick start

1. Install EPLAN Electric P8 2022, Python 3.11+ with `py.exe`, Git, and the .NET Framework 4.x C# compiler.
2. Clone this repository; the verified `imageToEplan_source_bundle.zip` is included at the repository root. Run `RESTORE_SOURCE.bat` once to verify its SHA-256 and extract the API, Bridge, Add-in, tests, and UI.
3. Run `SEND_TO_GIT.bat` once to commit and push the expanded source files. Keep the tracked bootstrap ZIP unchanged.
4. Double-click `RUN.bat`. If EPLAN is not running, the launcher starts the selected installation through the official `EplanRemoteClient.StartEplan(...)` API. If EPLAN is already open without its Remote Client listener, save your work, close every EPLAN window, and run again. Sign-in/activation/workspace prompts may need manual interaction.
5. On first run choose the EPLAN `Bin` directory containing `Eplan.EplApi.RemoteClientu.dll` if prompted.
6. The launcher builds the Bridge and Add-in, connects to EPLAN, verifies Add-in capabilities, starts FastAPI and opens `http://127.0.0.1:8787/`.
7. Enter the local API token from `API_ACCESS.txt`, connect to EPLAN, select a Windows folder of drawing photos (or files/ZIP), and create a Job.
8. Complete/review the engineering JSON model, upload it, validate it, and build the new project.

See `README_FA.md` for detailed Persian instructions.

## Scripts

- `RUN.bat` — start/build the local application.
- `GET_FROM_GIT.bat` — safe fast-forward-only pull.
- `SEND_TO_GIT.bat` — commit and push, while runtime secrets are ignored.

The local API binds only to `127.0.0.1:8787`, and the Bridge binds only to `127.0.0.1:8765`. Never expose the Bridge or EPLAN Remote Client ports publicly.
